import SwiftUI
import AppKit

/// Horizontal level meter, -60 dB to 0 dB.
struct LevelMeter: View {
    var db: Float

    var body: some View {
        Canvas { ctx, size in
            func x(_ d: Float) -> CGFloat { CGFloat(max(0, min(1, (d + 60) / 60))) * size.width }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.gray.opacity(0.18)))
            let w = x(db), x12 = x(-12), x3 = x(-3)
            ctx.fill(Path(CGRect(x: 0, y: 0, width: min(w, x12), height: size.height)),
                     with: .color(Color(red: 0.18, green: 0.63, blue: 0.26)))
            if w > x12 {
                ctx.fill(Path(CGRect(x: x12, y: 0, width: min(w, x3) - x12, height: size.height)),
                         with: .color(Color(red: 0.83, green: 0.65, blue: 0.17)))
            }
            if w > x3 {
                ctx.fill(Path(CGRect(x: x3, y: 0, width: w - x3, height: size.height)),
                         with: .color(Color(red: 0.81, green: 0.13, blue: 0.18)))
            }
            for d in stride(from: -50, to: 0, by: 10) {
                let px = x(Float(d))
                ctx.fill(Path(CGRect(x: px, y: size.height - 4, width: 1, height: 4)), with: .color(Color.black.opacity(0.3)))
            }
            ctx.stroke(Path(CGRect(origin: .zero, size: size)), with: .color(Color.gray.opacity(0.5)), lineWidth: 1)
        }
    }
}

struct StatusText: View {
    var line: StatusLine
    var body: some View {
        Text(line.text)
            .foregroundColor(line.color)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(line.text)
    }
}

struct ContentView: View {
    @ObservedObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            microphone
            outputs
            audio
            listen
            startup
            controls
            logView
        }
        .padding(14)
        .frame(width: 780)
    }

    private var microphone: some View {
        GroupBox(label: Text("Microphone (send)").bold()) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Picker("", selection: $m.micId) {
                        ForEach(m.mics) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden()
                    Button("Refresh") { m.refreshDevices() }
                        .help("Reload the lists of microphones, speakers and network adapters")
                }
                .disabled(m.streaming)
                HStack {
                    LevelMeter(db: m.micLevel).frame(height: 14)
                    Text(m.micLevelText).monospacedDigit().frame(width: 60, alignment: .leading)
                }
                StatusText(line: m.micStatus)
            }
            .padding(6)
        }
    }

    private var outputs: some View {
        GroupBox(label: Text("Outputs (send)").bold()) {
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("On"); Text(""); Text("Host or IP (multicast OK)"); Text("Port"); Text("Status")
                    }
                    .foregroundColor(.secondary)
                    ForEach(0..<min(4, m.outputs.count), id: \.self) { i in
                        GridRow {
                            Toggle("", isOn: $m.outputs[i].enabled).labelsHidden().disabled(m.streaming)
                            Text(Settings.outputNames[i])
                            TextField("", text: $m.outputs[i].host).frame(width: 210).disabled(m.streaming)
                            TextField("", text: $m.outputs[i].port).frame(width: 64).disabled(m.streaming)
                            StatusText(line: m.outStatus[i]).frame(width: 300, alignment: .leading)
                        }
                    }
                }
                HStack {
                    Text("Multicast network:")
                    Picker("", selection: $m.adapterIp) {
                        ForEach(m.adapters) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(width: 360)
                    .help("Network adapter used for multicast, for sending and for listening")
                    Text("TTL")
                    TextField("", text: $m.ttl).frame(width: 44)
                }
                .disabled(m.streaming)
            }
            .padding(6)
        }
    }

    private var audio: some View {
        GroupBox(label: Text("Audio (send)").bold()) {
            HStack(spacing: 16) {
                Picker("Bitrate", selection: $m.bitrate) {
                    ForEach(AppModel.bitrates, id: \.self) { Text("\($0) kbit/s").tag($0) }
                }
                .frame(width: 190)
                Stepper(value: $m.gainDb, in: -20...20, step: 1) {
                    Text("Gain " + String(format: "%+.0f", m.gainDb) + " dB").monospacedDigit()
                }
                Toggle("Limiter (loud, even speech, like the Pi)", isOn: $m.limiter)
                Spacer()
            }
            .disabled(m.streaming)
            .padding(6)
        }
    }

    private var listen: some View {
        GroupBox(label: Text("Listen on this Mac").bold()) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Address")
                    TextField("", text: $m.listenAddress).frame(width: 120)
                        .help("Multicast address to listen to, e.g. 239.100.0.1. Leave empty for audio sent straight to this Mac.")
                    Text("Port")
                    TextField("", text: $m.listenPort).frame(width: 64)
                    Text("Play on")
                    Picker("", selection: $m.speakerId) {
                        ForEach(m.speakers) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(width: 250)
                }
                .disabled(m.listening)
                HStack {
                    Text("Volume")
                    Slider(value: $m.volume, in: 0...100).frame(width: 140)
                    LevelMeter(db: m.listenLevel).frame(width: 150, height: 12)
                    StatusText(line: m.listenStatus)
                    Spacer()
                    Button(m.listening ? "Stop listening" : "Start listening") { m.listenStartStop() }
                        .help("Use headphones if this Mac's microphone is streaming, to avoid echo")
                }
            }
            .padding(6)
        }
    }

    private var startup: some View {
        GroupBox(label: Text("Startup and background").bold()) {
            Grid(alignment: .leading, horizontalSpacing: 30, verticalSpacing: 4) {
                GridRow {
                    Toggle("Start at login (in the menu bar)",
                           isOn: Binding(get: { m.startAtLogin }, set: { m.setStartAtLogin($0) }))
                    Toggle("Keep running in the menu bar when the window is closed", isOn: $m.keepInMenuBar)
                }
                GridRow {
                    Toggle("Start streaming when the app opens", isOn: $m.autoStream)
                    Toggle("Start listening when the app opens", isOn: $m.autoListen)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button(action: { m.startStop() }) {
                Text(m.streaming ? "Stop streaming" : "Start streaming")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 170, height: 30)
            }
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            VStack(alignment: .leading, spacing: 3) {
                Text(m.state.text).font(.system(size: 15, weight: .bold)).foregroundColor(m.state.color).monospacedDigit()
                Text("Don't stream from this Mac and the Pi to the same receivers at the same time.")
                    .foregroundColor(.secondary)
                    .font(.callout)
            }
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(m.log) { line in
                        Text(line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(4)
            }
            .frame(height: 110)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(Rectangle().stroke(Color.gray.opacity(0.4), lineWidth: 1))
            .onChange(of: m.log.count) { _ in
                if let last = m.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }
}
