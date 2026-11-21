import Foundation
import AVFoundation
import CoreAudio
import CoreMedia
import AudioToolbox

struct AudioError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

struct AudioDeviceInfo {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

/// Lists and finds Core Audio devices.
enum CoreAudioDevices {
    private static func address(_ sel: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        return AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func all() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func string(_ id: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> String {
        var addr = address(sel)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return "" }
        return v.takeRetainedValue() as String
    }

    static func name(_ id: AudioDeviceID) -> String { string(id, kAudioObjectPropertyName) }
    static func uid(_ id: AudioDeviceID) -> String { string(id, kAudioDevicePropertyDeviceUID) }

    static func channelCount(_ id: AudioDeviceID, input: Bool) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration,
                           input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func isAlive(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyDeviceIsAlive)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &alive) == noErr else { return false }
        return alive != 0
    }

    static func defaultDevice(input: Bool) -> AudioDeviceID? {
        var addr = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    static func list(input: Bool) -> [AudioDeviceInfo] {
        return all().filter { channelCount($0, input: input) > 0 }
            .map { AudioDeviceInfo(id: $0, uid: uid($0), name: name($0)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func resolve(uid: String, input: Bool) throws -> AudioDeviceID {
        let what = input ? "microphone" : "speakers"
        if uid.isEmpty {
            guard let d = defaultDevice(input: input) else { throw AudioError("no \(what) is connected to this Mac") }
            return d
        }
        guard let d = all().first(where: { self.uid($0) == uid }), channelCount(d, input: input) > 0 else {
            throw AudioError("the selected \(what) was not found (unplugged?)")
        }
        return d
    }
}

enum Permission {
    /// Throws if the app may not use the microphone. Asks the user the first time.
    static func checkMicrophone() throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            throw AudioError("waiting for permission to use the microphone (click Allow on the Mac)")
        default:
            throw AudioError("microphone access is not allowed: System Settings > Privacy & Security > Microphone > turn on bktranslation")
        }
    }
}

/// Microphone capture with AVCaptureSession. macOS converts the device's format to
/// 48 kHz mono 32-bit float for us.
final class MicCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private var session: AVCaptureSession?
    private let queue = DispatchQueue(label: "bktranslation.capture")
    private var sink: ((UnsafePointer<Float>, Int) -> Void)?
    private let stateLock = NSLock()
    private var failed = false
    private var formatChecked = false
    private var lastBuffer = Date()
    private(set) var deviceID: AudioDeviceID = 0
    private(set) var problem: String?
    private var observers: [NSObjectProtocol] = []

    var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        // no audio for 3 s also counts as stopped (device unplugged or stalled)
        return (session?.isRunning ?? false) && !failed && Date().timeIntervalSince(lastBuffer) < 3
    }

    func start(uid: String, sink: @escaping (UnsafePointer<Float>, Int) -> Void) throws -> String {
        let dev = try CoreAudioDevices.resolve(uid: uid, input: true)
        let devUID = CoreAudioDevices.uid(dev)
        guard let cap = AVCaptureDevice(uniqueID: devUID) else {
            throw AudioError("the microphone \"\(CoreAudioDevices.name(dev))\" cannot be opened for recording")
        }
        let s = AVCaptureSession()
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: cap) } catch {
            throw AudioError("could not open the microphone: \(error.localizedDescription)")
        }
        guard s.canAddInput(input) else { throw AudioError("could not open the microphone") }
        s.addInput(input)
        let out = AVCaptureAudioDataOutput()
        out.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        out.setSampleBufferDelegate(self, queue: queue)
        guard s.canAddOutput(out) else { throw AudioError("could not set up recording from the microphone") }
        s.addOutput(out)
        self.sink = sink
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: s, queue: nil) { [weak self] _ in
            self?.markFailed("the microphone stopped with an error")
        })
        observers.append(nc.addObserver(forName: .AVCaptureDeviceWasDisconnected, object: cap, queue: nil) { [weak self] _ in
            self?.markFailed("the microphone was disconnected")
        })
        stateLock.lock(); failed = false; lastBuffer = Date(); stateLock.unlock()
        s.startRunning()
        session = s
        deviceID = dev
        return CoreAudioDevices.name(dev)
    }

    private func markFailed(_ why: String) {
        stateLock.lock(); failed = true; problem = why; stateLock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if !formatChecked, let fd = CMSampleBufferGetFormatDescription(sampleBuffer),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
            formatChecked = true
            let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            if !(isFloat && asbd.mBitsPerChannel == 32 && asbd.mChannelsPerFrame == 1 && asbd.mSampleRate == 48000) {
                markFailed("unexpected microphone format (\(asbd.mSampleRate) Hz, \(asbd.mChannelsPerFrame) ch, \(asbd.mBitsPerChannel) bit)")
                return
            }
        }
        var abl = AudioBufferList()
        var block: CMBlockBuffer?
        let st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: &abl,
            bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &block)
        guard st == noErr, let data = abl.mBuffers.mData else { return }
        stateLock.lock(); lastBuffer = Date(); stateLock.unlock()
        let n = Int(abl.mBuffers.mDataByteSize) / MemoryLayout<Float>.size
        if n > 0 { sink?(UnsafePointer(data.assumingMemoryBound(to: Float.self)), n) }
    }

    func stop() {
        session?.stopRunning()
        session = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        sink = nil
    }
}

/// Speaker playback. Asks `pull` for 48 kHz mono float samples.
final class SpeakerPlayback {
    private var engine: AVAudioEngine?
    private(set) var deviceID: AudioDeviceID = 0

    var isRunning: Bool { engine?.isRunning ?? false }

    func start(uid: String, pull: @escaping (UnsafeMutablePointer<Float>, Int) -> Void) throws -> String {
        let dev = try CoreAudioDevices.resolve(uid: uid, input: false)
        let e = AVAudioEngine()
        guard let au = e.outputNode.audioUnit else { throw AudioError("could not open the speakers") }
        var id = dev
        let st = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                      &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        if st != noErr { throw AudioError("could not select the speakers (error \(st))") }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let src = AVAudioSourceNode(format: fmt) { _, _, frames, abl -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            if let p = list[0].mData?.assumingMemoryBound(to: Float.self) { pull(p, Int(frames)) }
            return noErr
        }
        e.attach(src)
        e.connect(src, to: e.mainMixerNode, format: fmt)
        e.prepare()
        do { try e.start() } catch {
            throw AudioError("could not start the speakers: \(error.localizedDescription)")
        }
        engine = e
        deviceID = dev
        return CoreAudioDevices.name(dev)
    }

    func stop() {
        engine?.stop()
        engine = nil
    }
}
