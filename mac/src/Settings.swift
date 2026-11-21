import Foundation

struct OutputSettings {
    var enabled: Bool
    var host: String
    var port: Int
}

/// All user settings. Same "key = value" file format as the Windows app.
struct Settings {
    static let outputNames = ["Multicast", "Server 1", "Server 2", "Server 3"]

    var micId = ""              // "" = system default microphone, "tone" = test tone, else CoreAudio device UID
    var micName = ""
    var outputs: [OutputSettings] = [
        OutputSettings(enabled: true, host: "239.100.0.1", port: 20203),
        OutputSettings(enabled: true, host: "172.16.0.99", port: 20203),
        OutputSettings(enabled: true, host: "tl.brahmakumaris.com", port: 20203),
        OutputSettings(enabled: true, host: "tl2.brahmakumaris.com", port: 20203),
    ]
    var multicastAdapter = ""   // "" = automatic, otherwise a local IPv4 address
    var ttl = 16
    var bitrateKbps = 96
    var gainDb = 3.0
    var limiter = true
    var autoStart = false       // start streaming when the app opens
    var autoListen = false      // start listening when the app opens
    var keepInMenuBar = true    // closing the window keeps the app running in the menu bar

    var listenAddress = "239.100.0.1"
    var listenPort = 20203
    var listenDeviceId = ""     // "" = system default output
    var listenDeviceName = ""
    var listenVolume = 80       // percent

    static var defaultPath: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("bktranslation/settings.ini").path
    }

    static func load(_ path: String) -> Settings {
        var s = Settings()
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return s }
        var d: [String: String] = [:]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            d[k] = v
        }
        func str(_ k: String, _ def: String) -> String { d[k] ?? def }
        func bool(_ k: String, _ def: Bool) -> Bool {
            guard let v = d[k]?.lowercased() else { return def }
            if ["true", "1", "yes", "on"].contains(v) { return true }
            if ["false", "0", "no", "off"].contains(v) { return false }
            return def
        }
        func int(_ k: String, _ def: Int, _ lo: Int, _ hi: Int) -> Int {
            guard let v = d[k], let n = Int(v) else { return def }
            return max(lo, min(hi, n))
        }
        s.micId = str("mic.id", s.micId)
        s.micName = str("mic.name", s.micName)
        for i in 0..<4 {
            let k = "out\(i + 1)."
            s.outputs[i].enabled = bool(k + "enabled", s.outputs[i].enabled)
            s.outputs[i].host = str(k + "host", s.outputs[i].host)
            s.outputs[i].port = int(k + "port", s.outputs[i].port, 1, 65534)
        }
        s.multicastAdapter = str("multicast.adapter", s.multicastAdapter)
        s.ttl = int("multicast.ttl", s.ttl, 1, 255)
        s.bitrateKbps = int("audio.bitrate_kbps", s.bitrateKbps, 16, 256)
        if let g = d["audio.gain_db"], let gv = Double(g) { s.gainDb = max(-20, min(20, gv)) }
        s.limiter = bool("audio.limiter", s.limiter)
        s.autoStart = bool("app.autostart", s.autoStart)
        s.autoListen = bool("app.autolisten", s.autoListen)
        s.keepInMenuBar = bool("app.keep_in_tray", s.keepInMenuBar)
        s.listenAddress = str("listen.address", s.listenAddress)
        s.listenPort = int("listen.port", s.listenPort, 1, 65535)
        s.listenDeviceId = str("listen.device.id", s.listenDeviceId)
        s.listenDeviceName = str("listen.device.name", s.listenDeviceName)
        s.listenVolume = int("listen.volume", s.listenVolume, 0, 100)
        return s
    }

    func save(_ path: String) {
        var t = "# bktranslation settings. Edit in the app, or here while the app is closed.\n"
        t += "mic.id = \(micId)\nmic.name = \(micName)\n"
        for i in 0..<4 {
            let k = "out\(i + 1)."
            t += "# \(Settings.outputNames[i])\n"
            t += "\(k)enabled = \(outputs[i].enabled)\n\(k)host = \(outputs[i].host)\n\(k)port = \(outputs[i].port)\n"
        }
        t += "multicast.adapter = \(multicastAdapter)\nmulticast.ttl = \(ttl)\n"
        t += "audio.bitrate_kbps = \(bitrateKbps)\naudio.gain_db = \(gainDb)\naudio.limiter = \(limiter)\n"
        t += "app.autostart = \(autoStart)\napp.autolisten = \(autoListen)\napp.keep_in_tray = \(keepInMenuBar)\n"
        t += "# Listen on this Mac\n"
        t += "listen.address = \(listenAddress)\nlisten.port = \(listenPort)\n"
        t += "listen.device.id = \(listenDeviceId)\nlisten.device.name = \(listenDeviceName)\nlisten.volume = \(listenVolume)\n"
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? t.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
