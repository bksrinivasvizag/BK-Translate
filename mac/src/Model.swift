import Foundation
import SwiftUI
import AppKit

/// Command-line options (all optional; mainly for testing).
struct Options {
    var config: String?          // --config <file>
    var background = false       // --background        start hidden in the menu bar (used by Start at login)
    var autoStart = false        // --autostart         start streaming when the app opens
    var autoListen = false       // --listen            start listening when the app opens
    var exitAfter = 0.0          // --exit-after <sec>
    var screenshot: String?      // --screenshot <png>
    var logPath: String?         // --log <file>
    var agentDir: String?        // --agent-dir <dir>   (testing) folder used instead of ~/Library/LaunchAgents
    var setLogin: String?        // --set-login on|off  (testing)

    static func parse(_ args: [String]) -> Options {
        var o = Options()
        var i = 1
        while i < args.count {
            let a = args[i].lowercased()
            let next: String? = i + 1 < args.count ? args[i + 1] : nil
            switch a {
            case "--config": o.config = next; i += 1
            case "--background": o.background = true
            case "--autostart": o.autoStart = true
            case "--listen": o.autoListen = true
            case "--exit-after": o.exitAfter = Double(next ?? "") ?? 0; i += 1
            case "--screenshot": o.screenshot = next; i += 1
            case "--log": o.logPath = next; i += 1
            case "--agent-dir": o.agentDir = next; i += 1
            case "--set-login": o.setLogin = next; i += 1
            default: break
            }
            i += 1
        }
        return o
    }
}

/// "Start at login": a LaunchAgent that opens the app hidden in the menu bar.
enum LoginItem {
    static let label = "app.bktranslation"

    static func path(_ dir: String?) -> String {
        let d = dir ?? (NSHomeDirectory() as NSString).appendingPathComponent("Library/LaunchAgents")
        return (d as NSString).appendingPathComponent(label + ".plist")
    }

    static func program(_ dir: String?) -> [String]? {
        guard let data = FileManager.default.contents(atPath: path(dir)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["ProgramArguments"] as? [String]
    }

    static func isOn(_ dir: String?) -> Bool { FileManager.default.fileExists(atPath: path(dir)) }

    static func set(_ on: Bool, _ dir: String?) throws {
        let p = path(dir)
        if !on {
            if FileManager.default.fileExists(atPath: p) { try FileManager.default.removeItem(atPath: p) }
            return
        }
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe, "--background"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: p))
    }
}

struct DeviceItem: Identifiable, Hashable {
    let id: String
    let name: String
    var missing = false
    var label: String { missing ? name + "   (not connected - waiting for it)" : name }
}

struct AdapterItem: Identifiable, Hashable {
    let id: String      // IPv4 address, "" = automatic
    let label: String
}

struct OutputRow {
    var enabled: Bool
    var host: String
    var port: String
}

struct StatusLine: Equatable {
    var text: String
    var color: Color
}

struct LogLine: Identifiable {
    let id: Int
    let text: String
}

enum Palette {
    static let good = Color(red: 0.10, green: 0.50, blue: 0.22)
    static let warn = Color(red: 0.62, green: 0.42, blue: 0.0)
    static let bad = Color(red: 0.81, green: 0.13, blue: 0.18)
    static let muted = Color.secondary
}

final class AppModel: ObservableObject {
    static let bitrates = [32, 48, 64, 96, 128, 160]

    // editable settings
    @Published var mics: [DeviceItem] = []
    @Published var micId = ""
    @Published var outputs: [OutputRow] = []
    @Published var adapters: [AdapterItem] = []
    @Published var adapterIp = ""
    @Published var ttl = "16"
    @Published var bitrate = 96
    @Published var gainDb = 3.0
    @Published var limiter = true
    @Published var listenAddress = "239.100.0.1"
    @Published var listenPort = "20203"
    @Published var speakers: [DeviceItem] = []
    @Published var speakerId = ""
    @Published var volume = 80.0 { didSet { listener.volume = Float(volume / 100) } }
    @Published var startAtLogin = false
    @Published var keepInMenuBar = true { didSet { if !loading { settings.keepInMenuBar = keepInMenuBar; save() } } }
    @Published var autoStream = false { didSet { if !loading { settings.autoStart = autoStream; save() } } }
    @Published var autoListen = false { didSet { if !loading { settings.autoListen = autoListen; save() } } }

    // status
    @Published var streaming = false
    @Published var listening = false
    @Published var micLevel: Float = -100
    @Published var micLevelText = ""
    @Published var micStatus = StatusLine(text: "Not streaming", color: Palette.muted)
    @Published var outStatus = [StatusLine](repeating: StatusLine(text: "", color: Palette.muted), count: 4)
    @Published var state = StatusLine(text: "Stopped", color: Palette.muted)
    @Published var listenLevel: Float = -100
    @Published var listenStatus = StatusLine(text: "Not listening", color: Palette.muted)
    @Published var log: [LogLine] = []

    let engine = StreamEngine()
    let listener = StreamListener()
    let options: Options
    let settingsPath: String
    var settings: Settings
    var onReport: ((String) -> Void)?

    private var loading = false
    private var timer: Timer?
    private var listenRetry: Timer?
    private var shownMic: Float = -100
    private var shownListen: Float = -100
    private var logCounter = 0
    private let logFileLock = NSLock()

    init(options: Options) {
        self.options = options
        settingsPath = options.config.map { ($0 as NSString).expandingTildeInPath } ?? Settings.defaultPath
        settings = Settings.load(settingsPath)
        engine.verboseStats = options.logPath != nil
        listener.verboseStats = options.logPath != nil
        engine.onLog = { [weak self] in self?.logFromBackground($0) }
        listener.onLog = { [weak self] in self?.logFromBackground($0) }
        applySettings()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    // ------------------------------------------------------------ settings <-> UI

    func applySettings() {
        loading = true
        defer { loading = false }
        loadMics()
        loadSpeakers()
        loadAdapters()
        outputs = settings.outputs.map { OutputRow(enabled: $0.enabled, host: $0.host, port: String($0.port)) }
        ttl = String(settings.ttl)
        bitrate = AppModel.bitrates.contains(settings.bitrateKbps) ? settings.bitrateKbps : 96
        gainDb = settings.gainDb
        limiter = settings.limiter
        listenAddress = settings.listenAddress
        listenPort = String(settings.listenPort)
        volume = Double(settings.listenVolume)
        keepInMenuBar = settings.keepInMenuBar
        autoStream = settings.autoStart
        autoListen = settings.autoListen
        startAtLogin = LoginItem.isOn(options.agentDir)
    }

    func readUi() -> Settings {
        var s = settings
        s.micId = micId
        let mic = mics.first { $0.id == micId }
        s.micName = (micId.isEmpty || micId == "tone") ? "" : (mic?.name ?? settings.micName)
        for i in 0..<4 {
            s.outputs[i] = OutputSettings(enabled: outputs[i].enabled,
                                          host: outputs[i].host.trimmingCharacters(in: .whitespaces),
                                          port: max(1, min(65534, Int(outputs[i].port.trimmingCharacters(in: .whitespaces)) ?? 20203)))
        }
        s.multicastAdapter = adapterIp
        s.ttl = max(1, min(255, Int(ttl) ?? 16))
        s.bitrateKbps = bitrate
        s.gainDb = gainDb
        s.limiter = limiter
        s.listenAddress = listenAddress.trimmingCharacters(in: .whitespaces)
        s.listenPort = max(1, min(65535, Int(listenPort.trimmingCharacters(in: .whitespaces)) ?? 20203))
        s.listenDeviceId = speakerId
        let spk = speakers.first { $0.id == speakerId }
        s.listenDeviceName = (speakerId.isEmpty || speakerId == "null") ? "" : (spk?.name ?? settings.listenDeviceName)
        s.listenVolume = Int(volume.rounded())
        s.autoStart = autoStream
        s.autoListen = autoListen
        s.keepInMenuBar = keepInMenuBar
        return s
    }

    func save() { settings.save(settingsPath) }

    func refreshDevices() {
        settings = readUi()
        loading = true
        loadMics()
        loadSpeakers()
        loadAdapters()
        loading = false
    }

    private func deviceItems(input: Bool, savedId: String, savedName: String) -> ([DeviceItem], String) {
        let kind = input ? "microphone" : "speakers"
        let list = CoreAudioDevices.list(input: input)
        let defName = CoreAudioDevices.defaultDevice(input: input).map { CoreAudioDevices.name($0) }
        var items = [DeviceItem(id: "", name: "System default \(kind)" + (defName.map { "  (now: \($0))" } ?? ""))]
        items += list.map { DeviceItem(id: $0.uid, name: $0.name) }
        if input { items.append(DeviceItem(id: "tone", name: "Test tone (beeps, for testing receivers)")) }
        if !input && savedId == "null" { items.append(DeviceItem(id: "null", name: "No sound (statistics only)")) }
        var sel = savedId
        if !items.contains(where: { $0.id == sel }) {
            if let byName = items.first(where: { $0.name == savedName && !$0.id.isEmpty && $0.id != "tone" && $0.id != "null" }) {
                sel = byName.id
            } else if !sel.isEmpty {
                let name = savedName.isEmpty ? "Saved \(kind)" : savedName
                items.insert(DeviceItem(id: sel, name: name, missing: true), at: 1)
                appendLog("The saved \(kind) \"\(name)\" is not connected. Plug it in (it is used as soon as it appears), or choose another.")
            } else {
                sel = ""
            }
        }
        return (items, sel)
    }

    private func loadMics() {
        let (items, sel) = deviceItems(input: true, savedId: settings.micId, savedName: settings.micName)
        mics = items
        micId = sel
    }

    private func loadSpeakers() {
        let (items, sel) = deviceItems(input: false, savedId: settings.listenDeviceId, savedName: settings.listenDeviceName)
        speakers = items
        speakerId = sel
    }

    private func loadAdapters() {
        var items = [AdapterItem(id: "", label: "Automatic (macOS chooses)")]
        items += Net.interfaces().map { AdapterItem(id: $0.ip, label: $0.label) }
        adapters = items
        if items.contains(where: { $0.id == settings.multicastAdapter }) {
            adapterIp = settings.multicastAdapter
        } else {
            if !settings.multicastAdapter.isEmpty {
                appendLog("The saved multicast network \(settings.multicastAdapter) is not on this Mac (yet). Using automatic.")
            }
            adapterIp = ""
        }
    }

    private var selectedAdapter: in_addr? { adapterIp.isEmpty ? nil : Net.ipv4(adapterIp) }

    // ------------------------------------------------------------ streaming

    func startStop() {
        if engine.running {
            engine.stop()
            streaming = false
            refresh()
            return
        }
        settings = readUi()
        guard settings.outputs.contains(where: { $0.enabled && !$0.host.isEmpty }) else {
            onReport?("Turn on at least one output and enter its address.")
            return
        }
        save()
        do {
            try engine.start(settings, multicastIf: selectedAdapter)
            streaming = true
            shownMic = -100
        } catch {
            appendLog("Could not start streaming: \(error)")
            onReport?("Could not start streaming:\n\n\(error)")
        }
    }

    // ------------------------------------------------------------ listening

    func listenStartStop() {
        listenRetry?.invalidate()
        listenRetry = nil
        if listener.running {
            listener.stop()
            listening = false
            refresh()
            return
        }
        startListening(automatic: false)
    }

    func startListening(automatic: Bool) {
        settings = readUi()
        save()
        do {
            try listener.start(address: settings.listenAddress, port: settings.listenPort, multicastIf: selectedAdapter,
                               speakerUID: settings.listenDeviceId, volume: Float(settings.listenVolume) / 100)
            listening = true
            shownListen = -100
        } catch {
            appendLog("Could not start listening: \(error)" + (automatic ? ". Trying again in 5 seconds." : ""))
            if automatic {
                listenRetry = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                    guard let self = self else { return }
                    self.listenRetry = nil
                    if !self.listener.running { self.startListening(automatic: true) }
                }
            } else {
                onReport?("Could not start listening:\n\n\(error)")
            }
        }
    }

    // ------------------------------------------------------------ start at login

    func setStartAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on, options.agentDir)
            startAtLogin = on
            if on {
                appendLog("Start at login: on. bktranslation will start in the menu bar when you log in.")
                if !autoStream && !autoListen {
                    autoStream = true
                    appendLog("Also turned on \"Start streaming when the app opens\" (untick it if you only want the app to start).")
                }
            } else {
                appendLog("Start at login: off.")
            }
        } catch {
            appendLog("Could not change Start at login: \(error.localizedDescription)")
            startAtLogin = LoginItem.isOn(options.agentDir)
        }
    }

    func startupActions() {
        appendLog("bktranslation started" + (options.background ? " in the background" : "") + ". Settings: \(settingsPath)")
        if let prog = LoginItem.program(options.agentDir), let exe = Bundle.main.executablePath, prog.first != exe {
            try? LoginItem.set(true, options.agentDir)
            appendLog("Updated \"Start at login\" to this app's location.")
        }
        if let s = options.setLogin { setStartAtLogin(s.lowercased() == "on") }
        if options.autoStart || settings.autoStart { startStop() }
        if options.autoListen || settings.autoListen { startListening(automatic: true) }
    }

    func shutdown() {
        timer?.invalidate()
        listenRetry?.invalidate()
        if engine.running { engine.stop() }
        if listener.running { listener.stop() }
        settings = readUi()
        save()
    }

    // ------------------------------------------------------------ status refresh

    private func upd<T: Equatable>(_ kp: ReferenceWritableKeyPath<AppModel, T>, _ v: T) {
        if self[keyPath: kp] != v { self[keyPath: kp] = v }
    }

    func refresh() {
        if engine.running {
            let (inPk, _) = engine.takeUiPeaks()
            let db: Float = inPk > 0 ? 20 * log10(inPk) : -100
            shownMic = max(db, shownMic - 2)
            upd(\.micLevel, shownMic)
            upd(\.micLevelText, shownMic > -90 ? String(format: "%.0f dB", shownMic) : "silent")
            let t = Int(Date().timeIntervalSince(engine.startedAt))
            let clock = String(format: "%02d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60)
            let ms = engine.micStatus
            if ms.hasPrefix("Problem") {
                upd(\.state, StatusLine(text: "Waiting for microphone   " + clock, color: Palette.warn))
            } else {
                upd(\.state, StatusLine(text: "Streaming   " + clock, color: Palette.good))
            }
            upd(\.micStatus, StatusLine(text: ms.isEmpty ? "Starting..." : ms, color: ms.hasPrefix("Problem") ? Palette.bad : Palette.muted))
            var lines = outStatus
            for i in 0..<4 {
                if let d = engine.destinations.first(where: { $0.name == Settings.outputNames[i] }) {
                    let (text, ok) = d.status()
                    let color = ok ? Palette.good : (text.hasPrefix("Looking") || text.hasPrefix("Waiting") ? Palette.warn : Palette.bad)
                    lines[i] = StatusLine(text: text, color: color)
                } else {
                    lines[i] = StatusLine(text: "Off", color: Palette.muted)
                }
            }
            upd(\.outStatus, lines)
        } else {
            upd(\.micLevel, -100)
            upd(\.micLevelText, "")
            upd(\.state, StatusLine(text: "Stopped", color: Palette.muted))
            upd(\.micStatus, StatusLine(text: "Not streaming", color: Palette.muted))
            var lines = outStatus
            for i in 0..<4 where i < outputs.count {
                let ready = outputs[i].enabled && !outputs[i].host.trimmingCharacters(in: .whitespaces).isEmpty
                lines[i] = StatusLine(text: ready ? "Ready" : "Off", color: Palette.muted)
            }
            upd(\.outStatus, lines)
        }
        if streaming != engine.running { streaming = engine.running }

        if listener.running {
            let pk = listener.takePeak()
            let db: Float = pk > 0 ? 20 * log10(pk) : -100
            shownListen = max(db, shownListen - 2)
            upd(\.listenLevel, shownListen)
            let (text, sev) = listener.status()
            upd(\.listenStatus, StatusLine(text: text, color: sev == 0 ? Palette.good : sev == 1 ? Palette.warn : Palette.bad))
        } else {
            upd(\.listenLevel, -100)
            upd(\.listenStatus, StatusLine(text: listenRetry != nil ? "Retrying..." : "Not listening", color: Palette.muted))
        }
        if listening != listener.running { listening = listener.running }
    }

    // ------------------------------------------------------------ log

    private func timeStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }

    private func writeLogFile(_ line: String) {
        guard let p = options.logPath else { return }
        logFileLock.lock(); defer { logFileLock.unlock() }
        let data = Data((line + "\n").utf8)
        if let h = FileHandle(forWritingAtPath: p) {
            h.seekToEndOfFile(); h.write(data); h.closeFile()
        } else {
            FileManager.default.createFile(atPath: p, contents: data)
        }
    }

    private func logFromBackground(_ msg: String) {
        let line = timeStamp() + "  " + msg
        writeLogFile(line)
        if msg.hasPrefix("stats:") || msg.hasPrefix("listen stats:") { return }
        DispatchQueue.main.async { [weak self] in self?.addLogLine(line) }
    }

    func appendLog(_ msg: String) {
        let line = timeStamp() + "  " + msg
        writeLogFile(line)
        addLogLine(line)
    }

    private func addLogLine(_ line: String) {
        logCounter += 1
        log.append(LogLine(id: logCounter, text: line))
        if log.count > 500 { log.removeFirst(log.count - 400) }
    }
}
