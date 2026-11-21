import Foundation
import AudioToolbox

private func pcm16Mono48k() -> AudioStreamBasicDescription {
    return AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
}

private func opusMono48k() -> AudioStreamBasicDescription {
    return AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
        mBytesPerPacket: 0, mFramesPerPacket: 960, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
}

/// Opus encoder using macOS's built-in codec. One 960-sample (20 ms) frame in, one packet out.
final class OpusEncoderAT {
    private var conv: AudioConverterRef?
    private var maxPacket: UInt32 = 1500
    private let out: UnsafeMutableRawPointer
    fileprivate let frame = UnsafeMutablePointer<Int16>.allocate(capacity: 960)
    fileprivate var hasFrame = false
    private(set) var lastError: OSStatus = noErr

    init(bitrate: Int) throws {
        var pcm = pcm16Mono48k()
        var opus = opusMono48k()
        var c: AudioConverterRef?
        let st = AudioConverterNew(&pcm, &opus, &c)
        out = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
        guard st == noErr, let cc = c else { throw AudioError("the macOS Opus encoder is not available (error \(st))") }
        conv = cc
        var br = UInt32(bitrate)
        AudioConverterSetProperty(cc, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &br)
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioConverterGetProperty(cc, kAudioConverterPropertyMaximumOutputPacketSize, &size, &maxPacket)
        if maxPacket == 0 || maxPacket > 4096 { maxPacket = 4096 }
    }

    deinit {
        if let c = conv { AudioConverterDispose(c) }
        out.deallocate()
        frame.deallocate()
    }

    /// Returns the Opus packet (valid until the next call), or nil if none was produced.
    func encode(_ samples: UnsafePointer<Int16>) -> (UnsafeRawPointer, Int)? {
        guard let c = conv else { return nil }
        frame.update(from: samples, count: 960)
        hasFrame = true
        var abl = AudioBufferList(mNumberBuffers: 1,
                                  mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: maxPacket, mData: out))
        var n: UInt32 = 1
        var desc = AudioStreamPacketDescription()
        let st = AudioConverterFillComplexBuffer(c, encoderInput, Unmanaged.passUnretained(self).toOpaque(), &n, &abl, &desc)
        if st != noErr && st != 1 { lastError = st; return nil }
        if n == 0 || desc.mDataByteSize == 0 { return nil }
        return (UnsafeRawPointer(out + Int(desc.mStartOffset)), Int(desc.mDataByteSize))
    }
}

private let encoderInput: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, _, user in
    let enc = Unmanaged<OpusEncoderAT>.fromOpaque(user!).takeUnretainedValue()
    if !enc.hasFrame { ioPackets.pointee = 0; return 1 }   // 1 = "no more input right now"
    enc.hasFrame = false
    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(enc.frame)
    ioData.pointee.mBuffers.mDataByteSize = 960 * 2
    ioData.pointee.mBuffers.mNumberChannels = 1
    ioPackets.pointee = 960
    return noErr
}

/// Opus decoder using macOS's built-in codec. One packet in, PCM out (mono, 48 kHz).
final class OpusDecoderAT {
    private var conv: AudioConverterRef?
    fileprivate let packet = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
    fileprivate var packetLen = 0
    fileprivate var hasPacket = false
    fileprivate let desc = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
    let pcm = UnsafeMutablePointer<Int16>.allocate(capacity: 5760)

    init() throws {
        var opus = opusMono48k()
        var pcmFmt = pcm16Mono48k()
        var c: AudioConverterRef?
        let st = AudioConverterNew(&opus, &pcmFmt, &c)
        guard st == noErr, let cc = c else { throw AudioError("the macOS Opus decoder is not available (error \(st))") }
        conv = cc
    }

    deinit {
        if let c = conv { AudioConverterDispose(c) }
        packet.deallocate()
        desc.deallocate()
        pcm.deallocate()
    }

    func reset() {
        if let c = conv { AudioConverterReset(c) }
    }

    /// Decodes one packet into `pcm`; returns the number of samples (0 on error).
    func decode(_ data: UnsafeRawPointer, _ len: Int) -> Int {
        guard let c = conv, len > 0, len <= 4096 else { return 0 }
        packet.copyMemory(from: data, byteCount: len)
        packetLen = len
        hasPacket = true
        var n: UInt32 = 5760
        var abl = AudioBufferList(mNumberBuffers: 1,
                                  mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 5760 * 2, mData: UnsafeMutableRawPointer(pcm)))
        let st = AudioConverterFillComplexBuffer(c, decoderInput, Unmanaged.passUnretained(self).toOpaque(), &n, &abl, nil)
        if st != noErr && st != 1 { return 0 }
        return Int(n)
    }
}

private let decoderInput: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, outDesc, user in
    let dec = Unmanaged<OpusDecoderAT>.fromOpaque(user!).takeUnretainedValue()
    if !dec.hasPacket { ioPackets.pointee = 0; return 1 }
    dec.hasPacket = false
    ioData.pointee.mBuffers.mData = dec.packet
    ioData.pointee.mBuffers.mDataByteSize = UInt32(dec.packetLen)
    ioData.pointee.mBuffers.mNumberChannels = 1
    dec.desc.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(dec.packetLen))
    if let od = outDesc { od.pointee = dec.desc }
    ioPackets.pointee = 1
    return noErr
}

/// Gain plus a look-ahead peak limiter tuned like the Pi's FFmpeg filter
/// "volume=3dB,alimiter=level_out=0.8:limit=0.1:release=8000" (same as the Windows app).
final class AudioProcessor {
    private let limit: Float = 0.1
    private let levelOut: Float = 0.8
    private static let lookahead = 240            // 5 ms at 48 kHz
    private static let size = lookahead + 1
    private let releaseSeconds = 8.0
    private let attackCoef: Float = 0.0206        // about 1 ms
    private let preGain: Float
    private let limiterOn: Bool
    private var delay = [Float](repeating: 0, count: AudioProcessor.size)
    private var absRing = [Float](repeating: 0, count: AudioProcessor.size)
    private var dq = [Int](repeating: 0, count: AudioProcessor.size)
    private var dqHead = 0, dqCount = 0
    private var index = 0
    private var gain: Float = 1, releaseStep: Float = 0

    init(gainDb: Double, limiter: Bool) {
        preGain = Float(pow(10.0, gainDb / 20.0))
        limiterOn = limiter
    }

    func process(_ input: Float) -> Float {
        let x = input * preGain
        if !limiterOn { return max(-1, min(1, x)) }
        let size = AudioProcessor.size
        while dqCount > 0 && dq[dqHead] <= index - size { dqHead = (dqHead + 1) % size; dqCount -= 1 }
        let slot = index % size
        let ax = abs(x)
        delay[slot] = x
        absRing[slot] = ax
        while dqCount > 0 {
            let back = (dqHead + dqCount - 1) % size
            if absRing[dq[back] % size] > ax { break }
            dqCount -= 1
        }
        dq[(dqHead + dqCount) % size] = index
        dqCount += 1
        let peak = absRing[dq[dqHead] % size]
        let delayed = delay[(index + 1) % size]
        index += 1

        let target: Float = peak > limit ? limit / peak : 1
        if target < gain {
            gain += (target - gain) * attackCoef
            releaseStep = Float((1.0 - Double(target)) / (48000.0 * releaseSeconds))
        } else {
            gain = min(target, gain + releaseStep)
        }
        var y = delayed * gain
        if y > limit { y = limit } else if y < -limit { y = -limit }
        return y * (levelOut / limit)
    }
}
