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
    private var scheduledReminderIDs: Set<String> = []
    let webViewModel = WebViewModel()
    let prefs = PreferencesManager()
    let tasksAPI = GoogleTasksAPI.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupPanel()
        setupKeyboardShortcuts()
        setupBadgeHandlers()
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

    private func setupBadgeHandlers() {
        // DOM scanner fallback (runs when API is not signed in)
        webViewModel.onBadgeUpdate = { [weak self] overdueCount, _ in
            guard let self = self, !self.tasksAPI.isSignedIn else { return }
            DispatchQueue.main.async { self.updateBadge(count: overdueCount) }
        }

        // API handler (takes over when signed in, stops DOM scanner)
        tasksAPI.onBadgeUpdate = { [weak self] badgeCount, _, _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.webViewModel.stopPeriodicScan()
                self.updateBadge(count: badgeCount)
            }
        }

        // Reminder time handler (always active — DOM is the only source for exact times)
        webViewModel.onRemindersFound = { [weak self] reminders in
            self?.scheduleReminderNotifications(reminders: reminders)
        }
    }

    private func scheduleReminderNotifications(reminders: [ReminderInfo]) {
        let center = UNUserNotificationCenter.current()
        let now = Date()

        // Remove previously scheduled reminder notifications
        if !scheduledReminderIDs.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: Array(scheduledReminderIDs))
            scheduledReminderIDs.removeAll()
        }

        var scheduledCount = 0
        for reminder in reminders {
            let timeUntilFire = reminder.fireDate.timeIntervalSince(now)

            // Only schedule if the reminder is in the future (within next 24h)
            guard timeUntilFire > 0 && timeUntilFire < 86400 else { continue }

            let content = UNMutableNotificationContent()
            content.title = "Task Reminder"
            content.body = reminder.taskName
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: timeUntilFire,
                repeats: false
            )

            let id = "reminder-\(reminder.taskName.hashValue)"
            scheduledReminderIDs.insert(id)

            let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
            center.add(request)
            scheduledCount += 1

            let formatter = DateFormatter()
            formatter.dateFormat = "h:mm a"
            print("[GTasks Reminders] Scheduled: \"\(reminder.taskName)\" at \(formatter.string(from: reminder.fireDate)) (in \(Int(timeUntilFire))s)")
        }

        if scheduledCount > 0 {
            print("[GTasks Reminders] Total scheduled: \(scheduledCount) notifications")
        }
    }

    private func updateBadge(count: Int) {
        guard let button = statusItem.button else { return }
        button.image = NSImage(named: "TasksIcon")

        if count > 0 {
            let text = count > 99 ? "99+" : "\(count)"
            button.attributedTitle = NSAttributedString(
                string: "\(text)",
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .bold),
                    .foregroundColor: NSColor.systemRed,
                ]
            )
        } else {
            button.attributedTitle = NSAttributedString(string: "")
        }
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

        // Google Tasks API sign-in
        if tasksAPI.isSignedIn {
            let statusItem = NSMenuItem(title: "Notifications: Active", action: nil, keyEquivalent: "")
            statusItem.isEnabled = false
            menu.addItem(statusItem)

            let signOutItem = NSMenuItem(title: "Sign Out (Notifications)", action: #selector(signOutAPI), keyEquivalent: "")
            signOutItem.target = self
            menu.addItem(signOutItem)
        } else {
            let signInItem = NSMenuItem(title: "Sign In for Notifications", action: #selector(signInAPI), keyEquivalent: "")
            signInItem.target = self
            menu.addItem(signInItem)
        }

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

    @objc private func signInAPI() { tasksAPI.signIn() }
    @objc private func signOutAPI() {
        tasksAPI.signOut(clearCreds: true)
        // Restart DOM scanner as fallback
        webViewModel.startPeriodicScan()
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
