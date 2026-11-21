import Foundation
import Darwin

/// One output with its own socket and its own address lookup (repeated every 60 s),
/// so a failing server never stops the other outputs.
final class Destination {
    let name: String
    let host: String
    let port: Int
    private let fd: Int32
    private let log: (String) -> Void
    private let stop: StopSignal
    private let lock = NSLock()
    private var target: in_addr?
    private var targetText = ""
    private var resolveError: String?
    private var sendError: String?
    private var packets = 0
    private var lastSendLog = Date.distantPast

    init(name: String, host: String, port: Int, multicastIf: in_addr?, ttl: Int,
         stop: StopSignal, log: @escaping (String) -> Void) throws {
        self.name = name; self.host = host; self.port = port; self.log = log; self.stop = stop
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        if s < 0 { throw NetError("cannot create a network socket: \(Net.errText(errno))") }
        fd = s
        var ttl8 = UInt8(max(1, min(255, ttl)))
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl8, socklen_t(1))
        if var ifa = multicastIf {
            if setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &ifa, socklen_t(MemoryLayout<in_addr>.size)) != 0 {
                log("\(name): cannot use network adapter \(Net.text(ifa)) (\(Net.errText(errno))), using automatic")
            }
        }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let t = Thread { [weak self] in self?.resolveLoop() }
        t.name = "resolve \(name)"
        t.start()
    }

    var packetCount: Int { lock.lock(); defer { lock.unlock() }; return packets }

    private func resolveLoop() {
        var lastLogged: String?
        var lastLogTime = Date.distantPast
        let literal = Net.ipv4(host)
        while true {
            var wait: Double = 5
            do {
                let addr = try literal ?? Net.resolve(host)
                lock.lock()
                let changed = target == nil || target!.s_addr != addr.s_addr
                if changed { target = addr; targetText = Net.text(addr) }
                resolveError = nil
                lock.unlock()
                if changed {
                    log(literal != nil ? "\(name): sending to \(Net.text(addr)):\(port)"
                                       : "\(name): \(host) -> \(Net.text(addr)):\(port)")
                }
                lastLogged = nil
                if literal != nil { _ = stop.wait(1e7); return }
                wait = 60
            } catch {
                let msg = "\(error)"
                lock.lock(); resolveError = msg; let cur = target; lock.unlock()
                if msg != lastLogged || Date().timeIntervalSince(lastLogTime) > 60 {
                    log("\(name): cannot find \(host) (\(msg)). Retrying every 5 s" +
                        (cur != nil ? "; still sending to \(Net.text(cur!))" : "") + ".")
                    lastLogged = msg
                    lastLogTime = Date()
                }
                wait = 5
            }
            if stop.wait(wait) { return }
        }
    }

    func send(_ data: UnsafeRawPointer, _ len: Int, rtcp: Bool) {
        lock.lock(); let t = target; lock.unlock()
        guard let addr = t else { return }
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = sa_family_t(AF_INET)
        sa.sin_port = in_port_t(UInt16(truncatingIfNeeded: port + (rtcp ? 1 : 0)).bigEndian)
        sa.sin_addr = addr
        let r = withUnsafePointer(to: &sa) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, data, len, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if r < 0 {
            let msg = Net.errText(errno)
            lock.lock()
            sendError = msg
            let shouldLog = Date().timeIntervalSince(lastSendLog) > 5
            if shouldLog { lastSendLog = Date() }
            lock.unlock()
            if shouldLog { log("\(name) (\(host)): \(msg)") }
        } else if !rtcp {
            lock.lock(); packets += 1; sendError = nil; lock.unlock()
        }
    }

    /// Text for the status column, and whether it is "OK".
    func status() -> (String, Bool) {
        lock.lock(); defer { lock.unlock() }
        guard target != nil else {
            return (resolveError != nil ? "Can't find address: \(resolveError!)" : "Looking up address...", false)
        }
        if let se = sendError { return ("Send error: \(se)", false) }
        if packets == 0 { return ("Waiting for audio (\(targetText))", false) }
        return ("OK: \(targetText), \(formatCount(packets)) sent", true)
    }

    func close() {
        Darwin.close(fd)
    }
}

/// Microphone -> gain/limiter -> Opus (48 kHz, mono, 20 ms) -> RTP payload type 96 -> every output.
/// RTCP sender reports go to port + 1 every 5 seconds. Same stream as the Pi and the Windows app.
final class StreamEngine {
    var onLog: ((String) -> Void)?
    var verboseStats = false
    private(set) var running = false
    private(set) var startedAt = Date()
    private(set) var destinations: [Destination] = []

    private let lock = NSLock()
    private var micStatusText = ""
    private var settings = Settings()
    private var encoder: OpusEncoderAT?
    private var proc = AudioProcessor(gainDb: 3, limiter: true)
    private let frame = UnsafeMutablePointer<Int16>.allocate(capacity: 960)
    private var framePos = 0
    private let packet = UnsafeMutablePointer<UInt8>.allocate(capacity: 4200)
    private var seq: UInt16 = 0
    private var timestamp: UInt32 = 0
    private var ssrc: UInt32 = 0
    private var marker = true
    private var packetCount = 0
    private var octetCount = 0
    private var lastPacket: Date?
    private var uiIn: Float = 0, uiOut: Float = 0, statIn: Float = 0, statOut: Float = 0
    private var encodeMs = 0.0
    private var encodeCount = 0
    private var encodeErrors = 0
    private var stopSignal = StopSignal()
    private var supervisorDone = DispatchSemaphore(value: 0)
    private var capture: MicCapture?
    private var sourceActive = false

    var micStatus: String { lock.lock(); defer { lock.unlock() }; return micStatusText }
    private func setMic(_ s: String) { lock.lock(); micStatusText = s; lock.unlock() }

    func start(_ s: Settings, multicastIf: in_addr?) throws {
        if running { return }
        settings = s
        encoder = try OpusEncoderAT(bitrate: s.bitrateKbps * 1000)
        proc = AudioProcessor(gainDb: s.gainDb, limiter: s.limiter)
        ssrc = UInt32.random(in: 0...UInt32.max)
        seq = UInt16.random(in: 0...UInt16.max)
        timestamp = UInt32.random(in: 0...UInt32.max)
        marker = true
        packetCount = 0; octetCount = 0; lastPacket = nil; framePos = 0; encodeErrors = 0
        stopSignal = StopSignal()
        supervisorDone = DispatchSemaphore(value: 0)
        write("Starting: Opus \(s.bitrateKbps) kbit/s, 48000 Hz mono, RTP payload 96, gain " +
              String(format: "%+.1f", s.gainDb) + " dB, limiter " + (s.limiter ? "on" : "off"))
        var list: [Destination] = []
        do {
            for i in 0..<4 {
                let o = s.outputs[i]
                let h = o.host.trimmingCharacters(in: .whitespaces)
                if !o.enabled || h.isEmpty { write("\(Settings.outputNames[i]): off"); continue }
                list.append(try Destination(name: Settings.outputNames[i], host: h, port: o.port,
                                            multicastIf: multicastIf, ttl: s.ttl, stop: stopSignal,
                                            log: { [weak self] in self?.write($0) }))
            }
        } catch {
            stopSignal.stop()
            list.forEach { $0.close() }
            throw error
        }
        destinations = list
        startedAt = Date()
        running = true
        let sup = Thread { [weak self] in self?.superviseLoop() }
        sup.name = "audio supervisor"
        sup.start()
        let rt = Thread { [weak self] in self?.rtcpLoop() }
        rt.name = "rtcp"
        rt.start()
    }

    func stop() {
        guard running else { return }
        stopSignal.stop()
        _ = supervisorDone.wait(timeout: .now() + 3)
        destinations.forEach { $0.close() }
        running = false
        setMic("")
        lock.lock(); let n = packetCount; lock.unlock()
        write("Stopped streaming after \(formatCount(n)) audio packets.")
    }

    func takeUiPeaks() -> (Float, Float) {
        lock.lock(); defer { lock.unlock() }
        let r = (uiIn, uiOut)
        uiIn = 0; uiOut = 0
        return r
    }

    private func write(_ msg: String) { onLog?(msg) }

    // ------------------------------------------------------------ audio source (with retries)

    private func superviseLoop() {
        var lastErr: String?
        var lastErrTime = Date.distantPast
        while !stopSignal.isStopped {
            if !sourceActive {
                do {
                    try startSource()
                    lastErr = nil
                } catch {
                    let msg = "\(error)"
                    setMic("Problem: " + msg)
                    if msg != lastErr || Date().timeIntervalSince(lastErrTime) > 60 {
                        write("Microphone problem: \(msg). Trying again every 3 seconds.")
                        lastErr = msg
                        lastErrTime = Date()
                    }
                    if stopSignal.wait(3) { break }
                    continue
                }
            } else if let c = capture, !(c.isRunning && CoreAudioDevices.isAlive(c.deviceID)) {
                write("The microphone stopped (\(c.problem ?? "no audio for 3 seconds")). Restarting it...")
                stopSource()
                setMic("Problem: the microphone stopped")
                if stopSignal.wait(1) { break }
                continue
            }
            if stopSignal.wait(1) { break }
        }
        stopSource()
        supervisorDone.signal()
    }

    private func startSource() throws {
        framePos = 0
        if settings.micId == "tone" {
            let t = Thread { [weak self] in self?.toneLoop() }
            t.name = "tone"
            t.start()
            setMic("Test tone (1 kHz beeps)")
            write("Input: test tone (1 kHz beeps)")
        } else {
            try Permission.checkMicrophone()
            let c = MicCapture()
            let name = try c.start(uid: settings.micId) { [weak self] p, n in self?.onSamples(p, n) }
            capture = c
            setMic(name)
            write("Microphone: \(name)")
        }
        sourceActive = true
    }

    private func stopSource() {
        capture?.stop()
        capture = nil
        sourceActive = false
    }

    /// 1 kHz beeps (0.5 s on, 0.5 s off) in real time.
    private func toneLoop() {
        let block = 480
        var buf = [Float](repeating: 0, count: block)
        let start = DispatchTime.now().uptimeNanoseconds
        var produced = 0
        var phase = 0.0
        let step = 2 * Double.pi * 1000 / 48000
        while !stopSignal.isStopped {
            let due = Int(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 * 48000)
            if due - produced > 48000 { produced = due - block }
            while produced + block <= due {
                for i in 0..<block {
                    let t = (produced + i) % 48000
                    let env = t < 24000 ? min(1.0, Double(min(t, 24000 - t)) / 240.0) : 0
                    buf[i] = Float(0.03 * env * sin(phase))
                    phase += step
                    if phase > 2 * Double.pi { phase -= 2 * Double.pi }
                }
                buf.withUnsafeBufferPointer { onSamples($0.baseAddress!, block) }
                produced += block
            }
            _ = stopSignal.wait(0.005)
        }
    }

    // ------------------------------------------------------------ processing and sending

    private func onSamples(_ buf: UnsafePointer<Float>, _ n: Int) {
        var inPk: Float = 0, outPk: Float = 0
        for i in 0..<n {
            let x = buf[i]
            inPk = max(inPk, abs(x))
            let y = proc.process(x)
            outPk = max(outPk, abs(y))
            frame[framePos] = Int16(max(-32768, min(32767, (y * 32767).rounded())))
            framePos += 1
            if framePos == 960 { framePos = 0; encodeAndSend() }
        }
        lock.lock()
        uiIn = max(uiIn, inPk); uiOut = max(uiOut, outPk)
        statIn = max(statIn, inPk); statOut = max(statOut, outPk)
        lock.unlock()
    }

    private func encodeAndSend() {
        guard let enc = encoder else { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let result = enc.encode(frame) else {
            if enc.lastError != noErr {
                encodeErrors += 1
                if encodeErrors == 1 || encodeErrors % 500 == 0 { write("Opus encoder error \(enc.lastError)") }
            }
            return
        }
        let (ptr, len) = result
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        lock.lock()
        if let lp = lastPacket {
            let gap = Date().timeIntervalSince(lp)
            if gap > 0.2 {          // audio paused (microphone restarted): move the timestamp on
                let frames = UInt32(gap / 0.02)
                timestamp &+= (frames &- 1) &* 960
                marker = true
            }
        }
        let ts = timestamp, sq = seq, m = marker
        seq &+= 1
        timestamp &+= 960
        marker = false
        packetCount += 1
        octetCount += len
        encodeMs += ms
        encodeCount += 1
        lastPacket = Date()
        lock.unlock()

        packet[0] = 0x80
        packet[1] = UInt8((m ? 0x80 : 0) | 96)
        packet[2] = UInt8(sq >> 8); packet[3] = UInt8(sq & 0xFF)
        packet[4] = UInt8(ts >> 24); packet[5] = UInt8((ts >> 16) & 0xFF); packet[6] = UInt8((ts >> 8) & 0xFF); packet[7] = UInt8(ts & 0xFF)
        packet[8] = UInt8(ssrc >> 24); packet[9] = UInt8((ssrc >> 16) & 0xFF); packet[10] = UInt8((ssrc >> 8) & 0xFF); packet[11] = UInt8(ssrc & 0xFF)
        memcpy(packet + 12, ptr, len)
        for d in destinations { d.send(UnsafeRawPointer(packet), 12 + len, rtcp: false) }
    }

    private func rtcpLoop() {
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 128)
        defer { buf.deallocate() }
        while !stopSignal.wait(5) {
            lock.lock()
            let ts = timestamp
            let pc = UInt32(truncatingIfNeeded: packetCount)
            let oc = UInt32(truncatingIfNeeded: octetCount)
            lock.unlock()
            if pc > 0 {
                let n = buildSenderReport(buf, ts, pc, oc)
                for d in destinations { d.send(UnsafeRawPointer(buf), n, rtcp: true) }
            }
            if verboseStats { writeStats() }
        }
    }

    private func buildSenderReport(_ b: UnsafeMutablePointer<UInt8>, _ rtpTs: UInt32, _ packets: UInt32, _ octets: UInt32) -> Int {
        let ntp = Date().timeIntervalSince1970 + 2208988800.0
        let sec = UInt32(truncatingIfNeeded: Int64(ntp))
        let frac = UInt32(truncatingIfNeeded: Int64((ntp - floor(ntp)) * 4294967296.0))
        var p = 0
        func put8(_ v: UInt8) { b[p] = v; p += 1 }
        func put16(_ v: UInt16) { put8(UInt8(v >> 8)); put8(UInt8(v & 0xFF)) }
        func put32(_ v: UInt32) { put16(UInt16(v >> 16)); put16(UInt16(v & 0xFFFF)) }
        put8(0x80); put8(200); put16(6)                    // Sender Report, 7 words
        put32(ssrc); put32(sec); put32(frac); put32(rtpTs); put32(packets); put32(octets)
        let cname = Array("bktranslation".utf8)
        let start = p
        put8(0x81); put8(202); put16(0)                    // SDES with one CNAME item
        put32(ssrc)
        put8(1); put8(UInt8(cname.count))
        for c in cname { put8(c) }
        put8(0)
        while (p - start) % 4 != 0 { put8(0) }
        let words = (p - start) / 4 - 1
        b[start + 2] = UInt8(words >> 8); b[start + 3] = UInt8(words & 0xFF)
        return p
    }

    private func writeStats() {
        lock.lock()
        let i = statIn, o = statOut
        statIn = 0; statOut = 0
        let enc = encodeCount > 0 ? encodeMs / Double(encodeCount) : 0
        encodeMs = 0; encodeCount = 0
        lock.unlock()
        write("stats: mic peak \(dbText(i)) dB, sent peak \(dbText(o)) dB, encode " + String(format: "%.2f", enc) +
              " ms/frame, " + destinations.map { "\($0.name) \($0.packetCount)" }.joined(separator: ", "))
    }
}
