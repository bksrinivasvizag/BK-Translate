import Foundation
import Darwin
import os

/// Receives an RTP/Opus stream (multicast or sent to this Mac), decodes it and plays it.
/// Keeps about 100 ms buffered (like the old Pi receiver), and slowly corrects clock drift.
final class StreamListener {
    var onLog: ((String) -> Void)?
    var verboseStats = false
    private(set) var running = false

    private static let target = 4800        // 100 ms
    private static let tolerance = 1440     // +-30 ms before drift correction
    private static let maxSamples = 48000   // never queue more than 1 s
    private static let ringSize = 54000

    // ring buffer (shared with the real-time audio thread)
    private let ulock: UnsafeMutablePointer<os_unfair_lock> = {
        let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        p.initialize(to: os_unfair_lock())
        return p
    }()
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: StreamListener.ringSize)
    private var ringRead = 0, ringCount = 0, driftCounter = 0
    private var playing = false
    private var vol: Float = 0.8
    private var peakUi: Float = 0, peakStat: Float = 0
    private var underruns = 0

    private var fd: Int32 = -1
    private var stopSignal = StopSignal()
    private var playDone = DispatchSemaphore(value: 0)
    private var recvDone = DispatchSemaphore(value: 0)
    private var decoder: OpusDecoderAT?
    private var label = ""
    private var speakerUID = ""
    private var startTime = Date()

    // receive thread state
    private var haveSsrc = false, haveSeq = false
    private var ssrc: UInt32 = 0
    private var expectedSeq: UInt16 = 0
    private var lastLocked = Date.distantPast
    private var lastBadLog = Date.distantPast

    // stats (guarded by statLock)
    private let statLock = NSLock()
    private var packets = 0, lost = 0, late = 0
    private var lastPacket: Date?
    private var otherSender: Date?
    private var senderIp = "", otherSenderIp = ""
    private var deviceStatusText = ""

    var volume: Float {
        get { os_unfair_lock_lock(ulock); defer { os_unfair_lock_unlock(ulock) }; return vol }
        set { os_unfair_lock_lock(ulock); vol = newValue; os_unfair_lock_unlock(ulock) }
    }

    var deviceStatus: String { statLock.lock(); defer { statLock.unlock() }; return deviceStatusText }
    private func setDevice(_ s: String) { statLock.lock(); deviceStatusText = s; statLock.unlock() }

    func start(address: String, port: Int, multicastIf: in_addr?, speakerUID: String, volume: Float) throws {
        if running { return }
        let addr = address.trimmingCharacters(in: .whitespaces)
        var group: in_addr?
        if !addr.isEmpty {
            guard let g = Net.ipv4(addr) else {
                throw NetError("the listen address must be an IP address such as 239.100.0.1, or empty for audio sent to this Mac")
            }
            group = g
        }
        let multicast = group.map(Net.isMulticast) ?? false

        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        if s < 0 { throw NetError("cannot create a network socket: \(Net.errText(errno))") }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
        var rcv: Int32 = 1 << 20
        setsockopt(s, SOL_SOCKET, SO_RCVBUF, &rcv, socklen_t(MemoryLayout<Int32>.size))
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = sa_family_t(AF_INET)
        sa.sin_port = in_port_t(UInt16(truncatingIfNeeded: port).bigEndian)
        sa.sin_addr = in_addr(s_addr: INADDR_ANY)
        let b = withUnsafePointer(to: &sa) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if b != 0 { let e = errno; Darwin.close(s); throw NetError("cannot listen on port \(port): \(Net.errText(e))") }
        if multicast, let g = group {
            var mreq = ip_mreq(imr_multiaddr: g, imr_interface: multicastIf ?? in_addr(s_addr: INADDR_ANY))
            if setsockopt(s, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size)) != 0 {
                let e = errno; Darwin.close(s)
                throw NetError("cannot join multicast \(Net.text(g)): \(Net.errText(e))")
            }
        }
        var tv = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        decoder = try OpusDecoderAT()
        fd = s
        self.speakerUID = speakerUID
        label = (multicast ? Net.text(group!) : "this Mac") + ":\(port)"
        os_unfair_lock_lock(ulock)
        ringRead = 0; ringCount = 0; playing = false; vol = volume; peakUi = 0; peakStat = 0; underruns = 0
        os_unfair_lock_unlock(ulock)
        haveSsrc = false; haveSeq = false
        statLock.lock()
        packets = 0; lost = 0; late = 0; lastPacket = nil; otherSender = nil; senderIp = ""; otherSenderIp = ""
        statLock.unlock()
        startTime = Date()
        stopSignal = StopSignal()
        playDone = DispatchSemaphore(value: 0)
        recvDone = DispatchSemaphore(value: 0)
        running = true
        write("Listening on \(label)" + (multicast && multicastIf != nil ? " (network \(Net.text(multicastIf!)))" : ""))
        let r = Thread { [weak self] in self?.receiveLoop() }
        r.name = "listen receive"
        r.start()
        let p = Thread { [weak self] in self?.playLoop() }
        p.name = "listen play"
        p.start()
    }

    func stop() {
        guard running else { return }
        stopSignal.stop()
        _ = recvDone.wait(timeout: .now() + 2)
        _ = playDone.wait(timeout: .now() + 3)
        Darwin.close(fd)
        fd = -1
        running = false
        setDevice("")
        statLock.lock(); let p = packets, l = lost; statLock.unlock()
        write("Stopped listening. Received \(formatCount(p)) packets, \(formatCount(l)) lost.")
    }

    func takePeak() -> Float {
        os_unfair_lock_lock(ulock); defer { os_unfair_lock_unlock(ulock) }
        let p = peakUi
        peakUi = 0
        return p
    }

    /// Status text and severity: 0 = fine, 1 = waiting, 2 = problem.
    func status() -> (String, Int) {
        guard running else { return ("", 0) }
        let dev = deviceStatus
        if dev.hasPrefix("Problem") { return ("Speakers: " + dev, 2) }
        statLock.lock(); defer { statLock.unlock() }
        guard let lp = lastPacket else {
            return Date().timeIntervalSince(startTime) < 5
                ? ("Waiting for audio on \(label)...", 1)
                : ("No audio on \(label) yet. Check the sender, the Multicast network and Local Network permission.", 1)
        }
        let ago = Date().timeIntervalSince(lp)
        if ago > 2 { return ("No audio for \(Int(ago)) s (last from \(senderIp))", 1) }
        if let o = otherSender, Date().timeIntervalSince(o) < 3 {
            return ("Two senders on this address: \(senderIp) and \(otherSenderIp). Stop one of them!", 2)
        }
        return ("Playing from \(senderIp): \(formatCount(packets)) packets, \(formatCount(lost)) lost", 0)
    }

    private func write(_ msg: String) { onLog?(msg) }

    // ------------------------------------------------------------ receive + decode

    private func receiveLoop() {
        let buf = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
        defer { buf.deallocate(); recvDone.signal() }
        var nextStats = Date().addingTimeInterval(5)
        while !stopSignal.isStopped {
            if verboseStats && Date() >= nextStats {
                nextStats = nextStats.addingTimeInterval(5)
                writeStats()
            }
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, buf, 4096, 0, $0, &fromLen) }
            }
            if n < 0 {
                let e = errno
                if e == EAGAIN || e == EWOULDBLOCK || e == EINTR { continue }
                if stopSignal.isStopped { break }
                write("Listen: \(Net.errText(e))")
                _ = stopSignal.wait(1)
                continue
            }
            handlePacket(buf.assumingMemoryBound(to: UInt8.self), n, Net.text(from.sin_addr))
        }
    }

    private func handlePacket(_ b: UnsafePointer<UInt8>, _ n: Int, _ from: String) {
        guard n >= 12, (b[0] >> 6) == 2 else { return }          // RTP version 2
        let pt = b[1] & 0x7F
        if pt >= 72 && pt <= 76 { return }                         // RTCP on the same port
        var off = 12 + 4 * Int(b[0] & 0x0F)
        if (b[0] & 0x10) != 0 {                                    // header extension
            guard n >= off + 4 else { return }
            off += 4 + 4 * (Int(b[off + 2]) << 8 | Int(b[off + 3]))
        }
        var end = n
        if (b[0] & 0x20) != 0 { end -= Int(b[n - 1]) }             // padding
        guard end > off else { return }
        let seq = UInt16(b[2]) << 8 | UInt16(b[3])
        let id = UInt32(b[8]) << 24 | UInt32(b[9]) << 16 | UInt32(b[10]) << 8 | UInt32(b[11])
        let now = Date()

        // follow one sender; switch only when the current one has been silent for 1 s
        if !haveSsrc || (id != ssrc && now.timeIntervalSince(lastLocked) > 1) {
            write(haveSsrc ? "Listen: new sender \(from)" : "Listen: receiving audio from \(from)")
            haveSsrc = true
            ssrc = id
            haveSeq = false
            decoder?.reset()
            statLock.lock(); senderIp = from; statLock.unlock()
        }
        if id != ssrc {
            statLock.lock(); otherSenderIp = from; otherSender = now; statLock.unlock()
            return
        }
        lastLocked = now

        if haveSeq {
            let diff = Int(Int16(bitPattern: seq &- expectedSeq))
            if diff < 0 { statLock.lock(); late += 1; statLock.unlock(); return }
            if diff > 0 {
                statLock.lock(); lost += diff; statLock.unlock()
                let silence = [Int16](repeating: 0, count: 960)
                for _ in 0..<min(diff, 5) { silence.withUnsafeBufferPointer { push($0.baseAddress!, 960) } }
            }
        }
        expectedSeq = seq &+ 1
        haveSeq = true

        guard let dec = decoder else { return }
        let samples = dec.decode(UnsafeRawPointer(b + off), end - off)
        if samples > 0 {
            push(UnsafePointer(dec.pcm), samples)
        } else if now.timeIntervalSince(lastBadLog) > 10 {
            lastBadLog = now
            write("Listen: could not decode a packet from \(from). Is it Opus audio?")
        }
        statLock.lock(); packets += 1; lastPacket = now; senderIp = from; statLock.unlock()
    }

    private func push(_ src: UnsafePointer<Int16>, _ count: Int) {
        let size = StreamListener.ringSize
        os_unfair_lock_lock(ulock)
        for i in 0..<count {
            let v = Float(src[i]) / 32768
            let a = abs(v)
            if a > peakUi { peakUi = a }
            if a > peakStat { peakStat = a }
            if ringCount == size { ringRead = (ringRead + 1) % size; ringCount -= 1 }
            ring[(ringRead + ringCount) % size] = v
            ringCount += 1
        }
        if ringCount > StreamListener.maxSamples {       // far behind: skip ahead
            let drop = ringCount - StreamListener.target
            ringRead = (ringRead + drop) % size
            ringCount -= drop
        }
        os_unfair_lock_unlock(ulock)
    }

    // ------------------------------------------------------------ playback

    /// Called from the real-time audio thread.
    private func pull(_ dst: UnsafeMutablePointer<Float>, _ count: Int) {
        statLock.lock(); let lp = lastPacket; statLock.unlock()
        let recent = lp.map { Date().timeIntervalSince($0) < 0.5 } ?? false
        let size = StreamListener.ringSize
        os_unfair_lock_lock(ulock)
        for i in 0..<count {
            if !playing {
                if ringCount >= StreamListener.target { playing = true } else { dst[i] = 0; continue }
            }
            if ringCount == 0 {
                playing = false
                if recent { underruns += 1 }
                dst[i] = 0
                continue
            }
            var v = ring[ringRead]
            var advance = true
            driftCounter += 1
            if driftCounter >= 500 {                   // gentle clock-drift correction (0.2 %)
                driftCounter = 0
                if ringCount > StreamListener.target + StreamListener.tolerance && ringCount > 1 {
                    ringRead = (ringRead + 1) % size
                    ringCount -= 1
                    v = ring[ringRead]
                } else if ringCount < StreamListener.target - StreamListener.tolerance {
                    advance = false
                }
            }
            if advance { ringRead = (ringRead + 1) % size; ringCount -= 1 }
            dst[i] = v * vol
        }
        os_unfair_lock_unlock(ulock)
    }

    private func playLoop() {
        defer { playDone.signal() }
        var lastErr: String?
        var lastErrTime = Date.distantPast
        if speakerUID == "null" {               // statistics only (tests): consume in real time
            setDevice("No sound (statistics only)")
            let buf = UnsafeMutablePointer<Float>.allocate(capacity: 480)
            defer { buf.deallocate() }
            let start = DispatchTime.now().uptimeNanoseconds
            var done = 0
            while !stopSignal.wait(0.005) {
                let due = Int(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 * 48000)
                while done + 480 <= due { pull(buf, 480); done += 480 }
            }
            return
        }
        var player: SpeakerPlayback?
        while !stopSignal.isStopped {
            if player == nil {
                do {
                    let p = SpeakerPlayback()
                    let name = try p.start(uid: speakerUID) { [weak self] dst, n in self?.pull(dst, n) }
                    player = p
                    setDevice(name)
                    write("Listen: playing on \(name)")
                    lastErr = nil
                } catch {
                    let msg = "\(error)"
                    setDevice("Problem: " + msg)
                    if msg != lastErr || Date().timeIntervalSince(lastErrTime) > 60 {
                        write("Listen: speaker problem: \(msg). Trying again every 3 seconds.")
                        lastErr = msg
                        lastErrTime = Date()
                    }
                    if stopSignal.wait(3) { break }
                    continue
                }
            } else if let p = player, !(p.isRunning && CoreAudioDevices.isAlive(p.deviceID)) {
                write("Listen: the speakers stopped (unplugged or changed). Restarting...")
                p.stop()
                player = nil
                if stopSignal.wait(1) { break }
                continue
            }
            if stopSignal.wait(1) { break }
        }
        player?.stop()
    }

    private func writeStats() {
        os_unfair_lock_lock(ulock)
        let peak = peakStat; peakStat = 0
        let buffered = ringCount, u = underruns
        os_unfair_lock_unlock(ulock)
        statLock.lock()
        let line = "listen stats: packets \(packets), lost \(lost), late \(late), underruns \(u), buffer \(buffered / 48) ms, peak \(dbText(peak)) dB, from \(senderIp)"
        statLock.unlock()
        write(line)
    }
}
