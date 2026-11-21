import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    static let showNotification = Notification.Name("app.bktranslation.show")

    let options = Options.parse(CommandLine.arguments)
    var model: AppModel!
    var window: NSWindow!
    var statusItem: NSStatusItem!
    var streamItem: NSMenuItem!
    var listenItem: NSMenuItem!
    var closeWithoutAsking = false
    var iconTimer: Timer?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(options.background ? .accessory : .regular)
        if options.screenshot != nil { NSApp.appearance = NSAppearance(named: .aqua) }   // light mode for test pictures
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Only one copy: if another is running, ask it to show its window and quit.
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid).contains(where: { $0 != NSRunningApplication.current }) {
            DistributedNotificationCenter.default().postNotificationName(AppDelegate.showNotification, object: nil,
                                                                         userInfo: nil, deliverImmediately: true)
            exit(0)
        }
        DistributedNotificationCenter.default().addObserver(forName: AppDelegate.showNotification, object: nil, queue: .main) { [weak self] _ in
            self?.showWindow()
        }

        model = AppModel(options: options)
        model.onReport = { [weak self] msg in self?.report(msg) }
        buildMenu()
        buildWindow()
        buildStatusItem()
        if !options.background { showWindow() }
        model.startupActions()

        if options.exitAfter > 0 {
            Timer.scheduledTimer(withTimeInterval: options.exitAfter, repeats: false) { [weak self] _ in
                self?.closeWithoutAsking = true
                NSApp.terminate(nil)
            }
        }
        if let shot = options.screenshot {
            Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in self?.saveScreenshot(shot) }
        }
    }

    // ------------------------------------------------------------ window

    private func buildWindow() {
        let host = NSHostingView(rootView: ContentView(m: model))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "bktranslation"
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("bktranslation.main")
    }

    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.keepInMenuBar {
            window.orderOut(nil)
            NSApp.setActivationPolicy(.accessory)   // no Dock icon; keeps running in the menu bar
            return false
        }
        NSApp.terminate(nil)
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // No question when macOS logs out, restarts or shuts down.
        let systemQuit = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(0x7768793F /* 'why?' */)) != nil
        if model.engine.running && !closeWithoutAsking && !systemQuit {
            let alert = NSAlert()
            alert.messageText = "Streaming is on."
            alert.informativeText = "Stop streaming and quit bktranslation?"
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() != .alertFirstButtonReturn { return .terminateCancel }
        }
        model.shutdown()
        if let s = statusItem { NSStatusBar.system.removeStatusItem(s) }
        return .terminateNow
    }

    private func report(_ msg: String) {
        guard window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = "bktranslation"
        alert.informativeText = msg
        alert.beginSheetModal(for: window)
    }

    private func saveScreenshot(_ path: String) {
        guard let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        // draw the window background first (the cached view itself is transparent)
        let img = NSImage(size: v.bounds.size)
        img.lockFocus()
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: v.bounds.size).fill()
        }
        rep.draw(in: NSRect(origin: .zero, size: v.bounds.size))
        img.unlockFocus()
        if let tiff = img.tiffRepresentation, let out = NSBitmapImageRep(data: tiff) {
            try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    // ------------------------------------------------------------ menu bar icon

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateIcon()
        let menu = NSMenu()
        menu.delegate = self
        let open = NSMenuItem(title: "Open bktranslation", action: #selector(openWindow), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        streamItem = NSMenuItem(title: "Start streaming", action: #selector(toggleStreaming), keyEquivalent: "")
        streamItem.target = self
        menu.addItem(streamItem)
        listenItem = NSMenuItem(title: "Start listening", action: #selector(toggleListening), keyEquivalent: "")
        listenItem.target = self
        menu.addItem(listenItem)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit bktranslation", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quit)
        statusItem.menu = menu
        iconTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateIcon() }
    }

    private func updateIcon() {
        let on = model.engine.running || model.listener.running
        let img = NSImage(systemSymbolName: on ? "waveform.circle.fill" : "waveform", accessibilityDescription: "bktranslation")
        img?.isTemplate = true
        if statusItem.button?.image?.name() != (on ? "on" : "off") {
            img?.setName(on ? "on" : "off")
            statusItem.button?.image = img
        }
        var tip = "bktranslation: " + (model.engine.running ? "streaming" : "not streaming")
        if model.listener.running { tip += ", listening" }
        statusItem.button?.toolTip = tip
    }

    func menuWillOpen(_ menu: NSMenu) {
        streamItem.title = model.engine.running ? "Stop streaming" : "Start streaming"
        listenItem.title = model.listener.running ? "Stop listening" : "Start listening"
    }

    @objc private func openWindow() { showWindow() }
    @objc private func toggleStreaming() { model.startStop() }
    @objc private func toggleListening() { model.listenStartStop() }

    // ------------------------------------------------------------ main menu (Quit, Copy/Paste in text fields)

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide bktranslation", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit bktranslation", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let winItem = NSMenuItem()
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = win
        main.addItem(winItem)
        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
