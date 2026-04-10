import SwiftUI
import WebKit
import UserNotifications

@main
struct GTasksApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

// MARK: - AppDelegate

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var panel: FloatingPanel!
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var appearanceObservation: NSKeyValueObservation?
    private var notifiedTasks: Set<String> = []
    private var isFirstScan = true
    let webViewModel = WebViewModel()
    let prefs = PreferencesManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupPanel()
        setupKeyboardShortcuts()
        setupBadgeHandler()
        observeAppearanceChanges()
        requestNotificationPermission()
    }

    // MARK: Status Item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.image = NSImage(named: "TasksIcon")
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    // MARK: Panel

    private func setupPanel() {
        let storedWidth = UserDefaults.standard.double(forKey: "panelWidth")
        let storedHeight = UserDefaults.standard.double(forKey: "panelHeight")
        let width = storedWidth > 0 ? storedWidth : 400.0
        let height = storedHeight > 0 ? storedHeight : 600.0

        panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = true
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 280, height: 400)
        panel.maxSize = NSSize(width: 800, height: 1200)
        panel.delegate = self
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let contentView = ContentView(viewModel: webViewModel)
        panel.contentView = NSHostingView(rootView: contentView)
    }

    private func togglePanel() {
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        guard let button = statusItem.button,
              let buttonWindow = button.window else { return }

        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let panelSize = panel.frame.size
        let x = buttonRect.midX - panelSize.width / 2
        let y = buttonRect.minY - panelSize.height - 4

        panel.setFrameOrigin(NSPoint(x: x, y: y))
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hidePanel()
        }
    }

    private func hidePanel() {
        panel.orderOut(nil)
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
    }

    // MARK: Keyboard Shortcuts

    private func setupKeyboardShortcuts() {
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            guard event.modifierFlags.contains(.command) else { return event }

            switch event.charactersIgnoringModifiers {
            case "=", "+":
                self.webViewModel.zoomIn()
                return nil
            case "-":
                self.webViewModel.zoomOut()
                return nil
            case "0":
                self.webViewModel.resetZoom()
                return nil
            case "r":
                self.webViewModel.reload()
                return nil
            default:
                return event
            }
        }
    }

    // MARK: Badge & Notifications

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func setupBadgeHandler() {
        webViewModel.onBadgeUpdate = { [weak self] overdue, today, names in
            DispatchQueue.main.async {
                self?.updateBadge(count: overdue)
                self?.handleOverdueTasks(names: names)
            }
        }
    }

    private func updateBadge(count: Int) {
        guard let button = statusItem.button else { return }
        button.image = NSImage(named: "TasksIcon")

        if count > 0 {
            let text = count > 99 ? "99+" : "\(count)"
            button.attributedTitle = NSAttributedString(
                string: " \(text)",
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .bold),
                    .foregroundColor: NSColor.systemRed,
                ]
            )
        } else {
            button.attributedTitle = NSAttributedString(string: "")
        }
    }

    private func handleOverdueTasks(names: [String]) {
        // First scan: record existing overdue tasks without notifying
        if isFirstScan {
            notifiedTasks = Set(names)
            isFirstScan = false
            return
        }

        // Clean up completed tasks from tracked set
        notifiedTasks = notifiedTasks.intersection(Set(names))

        // Find tasks that are newly overdue
        let newTasks = names.filter { !notifiedTasks.contains($0) }
        guard !newTasks.isEmpty else { return }

        // Track them
        for name in newTasks {
            notifiedTasks.insert(name)
        }

        // Send notification
        let content = UNMutableNotificationContent()
        content.sound = .default

        if newTasks.count == 1 {
            content.title = "Task Overdue"
            content.body = newTasks[0]
        } else {
            content.title = "\(newTasks.count) Tasks Overdue"
            content.body = newTasks.prefix(5).joined(separator: "\n")
        }

        let request = UNNotificationRequest(
            identifier: "overdue-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: Context Menu (Right-Click)

    private func showContextMenu() {
        let menu = NSMenu()

        let aboutItem = NSMenuItem(title: "About GTasks", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = prefs.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let zoomLabel = NSMenuItem(title: "Zoom: \(Int(webViewModel.zoomLevel * 100))%", action: nil, keyEquivalent: "")
        zoomLabel.isEnabled = false
        menu.addItem(zoomLabel)

        let zoomInItem = NSMenuItem(title: "Zoom In", action: #selector(zoomIn), keyEquivalent: "+")
        zoomInItem.target = self
        menu.addItem(zoomInItem)

        let zoomOutItem = NSMenuItem(title: "Zoom Out", action: #selector(zoomOut), keyEquivalent: "-")
        zoomOutItem.target = self
        menu.addItem(zoomOutItem)

        let resetZoomItem = NSMenuItem(title: "Reset Zoom", action: #selector(resetZoom), keyEquivalent: "0")
        resetZoomItem.target = self
        menu.addItem(resetZoomItem)

        menu.addItem(.separator())

        let reloadItem = NSMenuItem(title: "Reload", action: #selector(reloadPage), keyEquivalent: "r")
        reloadItem.target = self
        menu.addItem(reloadItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit GTasks", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "GTasks",
            .applicationVersion: "0.0.1",
            .version: "1",
            .credits: NSAttributedString(
                string: "Copyright \u{00A9} 2026 Naci Simsek",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            ),
        ])
    }

    @objc private func toggleLaunchAtLogin() {
        prefs.launchAtLogin.toggle()
    }

    @objc private func zoomIn() { webViewModel.zoomIn() }
    @objc private func zoomOut() { webViewModel.zoomOut() }
    @objc private func resetZoom() { webViewModel.resetZoom() }
    @objc private func reloadPage() { webViewModel.reload() }

    // MARK: Dark Mode

    private func observeAppearanceChanges() {
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            self?.webViewModel.applyDarkMode()
        }
    }

    // MARK: NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        UserDefaults.standard.set(Double(window.frame.width), forKey: "panelWidth")
        UserDefaults.standard.set(Double(window.frame.height), forKey: "panelHeight")
    }
}

// MARK: - Floating Panel

class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
