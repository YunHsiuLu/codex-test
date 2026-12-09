import AppKit
import SwiftUI

final class DesktopPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var store: DeskStore!
    private var panel: DesktopPanel!
    private var preferencesWindow: NSWindow?
    private var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Finder usually reuses the running instance; also handle direct launches.
        if !CommandLine.arguments.contains("--preview"), let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        store = DeskStore()
        panel = DesktopPanel(contentRect: NSRect(x: 0, y: 0, width: 390, height: 530),
                             styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Finance Desk"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 360, height: 250)
        panel.maxSize = NSSize(width: 600, height: 1100)
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: DeskView(store: store, settings: { [weak self] in self?.showSettings() },
                                                           hide: { [weak self] in self?.panel.orderOut(nil) }))
        if !panel.setFrameUsingName("FinanceDeskWindow") {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
            panel.setFrameOrigin(NSPoint(x: screen.maxX - panel.frame.width - 30, y: screen.maxY - panel.frame.height - 30))
        }
        keepOnScreen()
        panel.setFrameAutosaveName("FinanceDeskWindow")
        store.onWindowModeChanged = { [weak self] in self?.applyMode() }
        applyMode()
        makeMenu()
        panel.orderFrontRegardless()
        store.start()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wokeUp), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private func applyMode() {
        panel.level = store.preferences.pinned ? .floating : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.orderFrontRegardless()
    }

    private func makeMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "chart.xyaxis.line", accessibilityDescription: "Finance Desk")
        statusItem.button?.toolTip = "Finance Desk 桌面看盤"
        let menu = NSMenu()
        for (title, action, key) in [("顯示桌面看盤", #selector(showDesk), ""), ("自選與設定…", #selector(showSettings), ","),
                                     ("更新行情", #selector(refresh), "r"), ("切換桌面／置頂", #selector(togglePin), "")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "結束 Finance Desk", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "結束 Finance Desk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let edit = NSMenu(title: "編輯")
        for (title, selector, key) in [("復原", Selector(("undo:")), "z"), ("剪下", #selector(NSText.cut(_:)), "x"),
                                       ("複製", #selector(NSText.copy(_:)), "c"), ("貼上", #selector(NSText.paste(_:)), "v"),
                                       ("全選", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: title, action: selector, keyEquivalent: key)
        }
        editItem.submenu = edit
        NSApp.mainMenu = mainMenu
    }

    @objc func showDesk() { keepOnScreen(); panel.orderFrontRegardless() }
    @objc func refresh() { store.refresh() }
    @objc func togglePin() { store.setPinned(!store.preferences.pinned) }
    @objc func quitApp() { NSApp.terminate(nil) }
    @objc func wokeUp() { store.refresh() }
    @objc func screenChanged() { keepOnScreen() }

    @objc func showSettings() {
        if let window = preferencesWindow { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 508, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Finance Desk 設定"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: PreferencesView(store: store, done: { [weak self] in self?.preferencesWindow?.close() }, draft: PreferencesDraft()))
        window.center()
        preferencesWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === preferencesWindow { preferencesWindow = nil }
    }

    private func keepOnScreen() {
        guard let panel, let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(panel.frame) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        var frame = panel.frame
        frame.size.height = min(frame.height, area.height)
        frame.size.width = min(frame.width, area.width)
        frame.origin.x = min(max(frame.minX, area.minX), area.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        panel.setFrame(frame, display: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showDesk(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { store.stop() }
}

@main struct FinanceDeskMain {
    static func main() {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
        withExtendedLifetime(delegate) {}
    }
}
