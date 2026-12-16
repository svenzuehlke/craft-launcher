import AppKit
import SwiftUI
import ServiceManagement

/// Starts the KI-Bar with the user's login (it then waits in the menu bar until PhotoCraft is used).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("KI-Bar login item: \(error)")
        }
    }
}

/// A floating panel that can take typing (the prompt field) without stealing PhotoCraft's place.
final class BarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: BarPanel!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private let model = BarModel()
    private var watcher: DocumentWatcher?
    /// Set when the user hid the bar with the menu; it then stays hidden until shown again.
    private var userHidden = false

    func applicationDidFinishLaunching(_ note: Notification) {
        WorkFolder.sweep()
        watcher = DocumentWatcher(isBusy: { [weak self] in self?.model.busy ?? false })
        buildPanel()
        buildMenu()
        installEditMenu()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if let front = NSWorkspace.shared.frontmostApplication, Self.isPhotoCraft(front) { showBar() }
        if !LoginItem.isEnabled && !UserDefaults.standard.bool(forKey: "askedLogin") {
            UserDefaults.standard.set(true, forKey: "askedLogin")
            LoginItem.set(true)
        }
    }

    static func isPhotoCraft(_ app: NSRunningApplication) -> Bool {
        let name = (app.localizedName ?? "").lowercased()
        let id = (app.bundleIdentifier ?? "").lowercased()
        return name.contains("photocraft") || id.contains("photocraft")
    }

    /// Like Photoshop's task bar: visible while PhotoCraft is in front, hidden in other apps.
    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if Self.isPhotoCraft(app) {
            if !userHidden { showBar() }
        } else if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            panel.orderOut(nil)
        }
    }

    private func buildPanel() {
        // Borderless and transparent: the bar draws its own rounded PhotoCraft-style panel.
        panel = BarPanel(contentRect: NSRect(origin: .zero, size: BarView.size),
                         styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: BarView(model: model, openSettings: { [weak self] in self?.openSettings() }))
        panel.contentView = host
        panel.setFrameAutosaveName("HeyJobsKIBar.v2")
        let restored = panel.setFrameUsingName("HeyJobsKIBar.v2")
        // Fixed size: whatever was saved, the bar keeps its own size.
        panel.setContentSize(BarView.size)
        if !restored, let screen = NSScreen.main {
            // First start: bottom centre of the screen, like Photoshop's bar under the image.
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.minY + 80))
        }
    }

    private func showBar() {
        model.refresh()
        panel.orderFrontRegardless()
    }

    /// An accessory app has no menu bar of its own, so text fields lose Cmd+X/C/V/A/Z unless the
    /// standard Edit items exist in the main menu (it stays invisible for an accessory app).
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "✦"
        statusItem.button?.toolTip = "HeyJobs KI-Bar"
        let menu = NSMenu()
        menu.addItem(withTitle: "KI-Bar zeigen", action: #selector(menuShow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "KI-Bar ausblenden", action: #selector(menuHide), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Einstellungen …", action: #selector(menuSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "KI-Bar beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func menuShow() { userHidden = false; showBar() }
    @objc private func menuHide() { userHidden = true; panel.orderOut(nil) }
    @objc private func menuSettings() { openSettings() }

    private func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "HeyJobs KI-Bar – Einstellungen"
            w.contentView = NSHostingView(rootView: SettingsView())
            w.setContentSize(w.contentView!.fittingSize)
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

@main
struct KIBarMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
