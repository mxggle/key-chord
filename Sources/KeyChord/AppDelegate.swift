import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let configurationStore: ConfigurationStore
    private let usageStatistics: UsageStatisticsStore
    private let hotKeyManager: HotKeyManager
    private var configuration: SwitcherConfiguration?
    private var registrations: [HotKeyRegistration] = []
    private var loadError: Error?
    private var statusItem: NSStatusItem?
    private var todayMenuItem: NSMenuItem?
    private var settingsWindowController: SettingsWindowController?

    override init() {
        let store: ConfigurationStore
        var startupError: Error?
        do {
            store = try ConfigurationStore()
        } catch {
            let fallbackURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("KeyChord-config.json")
            store = ConfigurationStore(fileURL: fallbackURL)
            startupError = error
        }
        configurationStore = store
        loadError = startupError
        // Counters live beside the configuration but in their own file: the
        // config is hand-editable and validated fails-closed, and runtime
        // counters have no business making it unreadable.
        usageStatistics = UsageStatisticsStore(
            fileURL: store.fileURL
                .deletingLastPathComponent()
                .appendingPathComponent("usage.json", isDirectory: false)
        )
        hotKeyManager = HotKeyManager(statistics: usageStatistics)
        super.init()
    }

    func applicationWillTerminate(_ notification: Notification) {
        usageStatistics.flush()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Registers the "Send Selection to KeyChord" entry declared in
        // Info.plist. This is how a selection reaches KeyChord without
        // Accessibility: the frontmost app hands it over, macOS passes the
        // pasteboard in, and no permission is involved. Only a real .app
        // bundle known to Launch Services gets the menu item — it will never
        // appear when running through `swift run`.
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        configureStatusItem()
        reloadConfiguration()
        if CommandLine.arguments.contains("--diagnose-status-item") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                printStatusItemDiagnostics()
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--trace-status-item") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                printStatusItemDiagnostics()
            }
        }
        // A menu-bar app should stay out of the way at launch (especially when
        // registered as a login item). Only open Settings when explicitly asked
        // or when the configuration needs attention.
        if CommandLine.arguments.contains("--show-settings") || loadError != nil {
            DispatchQueue.main.async { [self] in
                openSettings()
            }
        }
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        // Finder sends this when the user explicitly opens an app that does not
        // handle documents. Keep login-item launches quiet, but make opening the
        // app bundle a reliable way to reach Settings if its menu-bar item is
        // hidden or crowded out.
        openSettings()
        return true
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        openSettings()
        return true
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else {
            statusItem = item
            return
        }

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        let icon = (
            NSImage(systemSymbolName: "arrow.2.squarepath", accessibilityDescription: "KeyChord")
            ?? NSImage(systemSymbolName: "switch.2", accessibilityDescription: "KeyChord")
            ?? NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "KeyChord")
        )?.withSymbolConfiguration(symbolConfig)

        icon?.isTemplate = true
        button.image = icon
        button.imagePosition = .imageOnly
        button.title = ""
        button.setAccessibilityLabel("KeyChord")
        button.toolTip = "KeyChord"
        statusItem = item
        applyStatusItemVisibility(configuration?.settings.showMenuBarIcon ?? true)
        rebuildMenu()
    }

    private func printStatusItemDiagnostics() {
        guard let statusItem else {
            print("statusItem=nil")
            return
        }
        guard let button = statusItem.button else {
            print("statusItem.visible=\(statusItem.isVisible) button=nil")
            return
        }
        let windowDescription = button.window.map {
            "number=\($0.windowNumber) frame=\($0.frame) visible=\($0.isVisible)"
        } ?? "nil"
        print(
            "statusItem.visible=\(statusItem.isVisible) "
                + "length=\(statusItem.length) "
                + "button.frame=\(button.frame) "
                + "button.title=\(button.title.debugDescription) "
                + "window=\(windowDescription)"
        )
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        todayMenuItem = nil

        let heading = NSMenuItem(title: "KeyChord", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)

        if let loadError {
            let errorItem = NSMenuItem(
                title: "Configuration error: \(loadError.localizedDescription)",
                action: nil,
                keyEquivalent: ""
            )
            errorItem.isEnabled = false
            menu.addItem(errorItem)
        } else {
            let successfulCount = registrations.filter { $0.error == nil }.count
            let status = NSMenuItem(
                title: "\(successfulCount) of \(registrations.count) shortcuts active",
                action: nil,
                keyEquivalent: ""
            )
            status.isEnabled = false
            menu.addItem(status)

            if configuration?.settings.recordUsageStatistics ?? true {
                let today = NSMenuItem(
                    title: todayUsageTitle(),
                    action: #selector(openStatistics),
                    keyEquivalent: ""
                )
                today.target = self
                today.toolTip = "Show today's switching statistics"
                menu.addItem(today)
                todayMenuItem = today
            }

            if !NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.stairways.keyboardmaestro.engine"
            ).isEmpty {
                let warning = NSMenuItem(
                    title: "⚠︎ Disable Keyboard Maestro's App switcher group",
                    action: nil,
                    keyEquivalent: ""
                )
                warning.isEnabled = false
                menu.addItem(warning)
            }

            if configuration?.settings.showShortcutsInMenu ?? true {
                for registration in registrations {
                    let item = NSMenuItem(
                        title: "\(registration.shortcut.displayShortcut)  \(registration.shortcut.name)",
                        action: #selector(activateShortcut(_:)),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = registration.shortcut
                    item.image = menuIcon(for: registration.shortcut)
                    if registration.error != nil {
                        let icon = NSImage(
                            systemSymbolName: "exclamationmark.triangle.fill",
                            accessibilityDescription: "Shortcut unavailable"
                        )
                        icon?.isTemplate = true
                        item.image = icon
                        item.toolTip = "macOS refused to register \(registration.shortcut.displayShortcut). Another app may already use it."
                    } else {
                        item.toolTip = "Activate \(registration.shortcut.name)"
                    }
                    menu.addItem(item)
                }
            }
        }

        menu.addItem(.separator())
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let reloadItem = NSMenuItem(
            title: "Reload Configuration",
            action: #selector(reloadConfiguration),
            keyEquivalent: "r"
        )
        reloadItem.target = self
        menu.addItem(reloadItem)

        let openItem = NSMenuItem(
            title: "Open Configuration File",
            action: #selector(openConfiguration),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: "Quit KeyChord",
            action: #selector(quitApplication),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem?.menu = menu
    }

    private func menuIcon(for shortcut: ShortcutDefinition) -> NSImage? {
        guard !shortcut.iconBundleIdentifier.isEmpty,
              let applicationURL = NSWorkspace.shared.urlForApplication(
                  withBundleIdentifier: shortcut.iconBundleIdentifier
              ) else {
            if shortcut.isTextAction || shortcut.isWorkflow {
                let icon = NSImage(
                    systemSymbolName: shortcut.isWorkflow ? "wand.and.stars" : "text.bubble",
                    accessibilityDescription: shortcut.isWorkflow ? "Workflow" : "Text action"
                )
                icon?.isTemplate = true
                return icon
            }
            let icon = NSImage(
                systemSymbolName: "app.dashed",
                accessibilityDescription: "Application not installed"
            )
            icon?.isTemplate = true
            return icon
        }
        let icon = NSWorkspace.shared.icon(forFile: applicationURL.path)
        icon.size = NSSize(width: 18, height: 18)
        return icon
    }

    private func todayUsageTitle() -> String {
        let total = usageStatistics
            .summary(for: configuration?.shortcuts ?? [])
            .todayTotal
        switch total {
        case 0: return "No switches yet today"
        case 1: return "1 switch today"
        default: return "\(total) switches today"
        }
    }

    @objc private func openStatistics() {
        openSettings()
        settingsWindowController?.viewModel.showStatistics()
    }

    /// Entry point for the Services menu. `NSMessage` in Info.plist names this
    /// selector, and macOS puts the frontmost app's selection on `pasteboard`.
    @objc func sendSelectionToKeyChord(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let selection = pasteboard.string(forType: .string),
              !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error.pointee = "There was no text in the selection." as NSString
            return
        }
        guard let shortcut = selectionAction() else {
            error.pointee = """
                No KeyChord action accepts a selection. Turn on                 "Accept selection from Services menu" for one of your actions or workflows.
                """ as NSString
            return
        }
        hotKeyManager.perform(shortcut, providedText: selection)
    }

    /// The action the Services menu routes to.
    ///
    /// macOS reads service entries from a static Info.plist, so there is one
    /// menu item and it points at the first action that opted in. Such an
    /// action does not need a chord — a Services-only action is legitimate,
    /// which is why `enabled` is not part of this test.
    private func selectionAction() -> ShortcutDefinition? {
        configuration?.shortcuts.first(where: \.acceptsSelection)
    }

    @objc private func activateShortcut(_ sender: NSMenuItem) {
        guard let shortcut = sender.representedObject as? ShortcutDefinition else { return }
        hotKeyManager.perform(shortcut)
    }

    private func publishRegistrationIssues() {
        var issues: [String: String] = [:]
        for registration in registrations where registration.error != nil {
            issues[registration.shortcut.id] =
                "macOS refused to register \(registration.shortcut.displayShortcut) (error \(registration.error ?? 0)). Another app may already use it."
        }
        settingsWindowController?.viewModel.updateRegistrationIssues(issues)
    }

    @objc private func reloadConfiguration() {
        do {
            let loadedConfiguration = try configurationStore.loadOrCreate()
            configuration = loadedConfiguration
            registrations = hotKeyManager.register(loadedConfiguration.shortcuts)
            loadError = nil
            applyDockVisibility(loadedConfiguration.settings.showDockIcon)
            applyStatusItemVisibility(loadedConfiguration.settings.showMenuBarIcon)
            usageStatistics.setEnabled(loadedConfiguration.settings.recordUsageStatistics)
            settingsWindowController?.viewModel.replacePersistedConfiguration(
                loadedConfiguration
            )
        } catch {
            hotKeyManager.unregisterAll()
            configuration = nil
            registrations = []
            loadError = error
            applyDockVisibility(true)
            applyStatusItemVisibility(true)
        }
        publishRegistrationIssues()
        rebuildMenu()
    }

    @objc private func openSettings() {
        do {
            let currentConfiguration = try configurationStore.loadOrCreate()
            if let settingsWindowController {
                settingsWindowController.viewModel.replacePersistedConfiguration(
                    currentConfiguration
                )
                settingsWindowController.show()
                return
            }

            let viewModel = SettingsViewModel(
                configuration: currentConfiguration,
                store: configurationStore,
                statistics: usageStatistics
            ) { [weak self] updatedConfiguration in
                self?.applyConfiguration(updatedConfiguration)
            }
            let controller = SettingsWindowController(viewModel: viewModel)
            settingsWindowController = controller
            publishRegistrationIssues()
            controller.show()
        } catch {
            loadError = error
            rebuildMenu()
        }
    }

    private func applyConfiguration(_ updatedConfiguration: SwitcherConfiguration) {
        configuration = updatedConfiguration
        registrations = hotKeyManager.register(updatedConfiguration.shortcuts)
        loadError = nil
        applyDockVisibility(updatedConfiguration.settings.showDockIcon)
        applyStatusItemVisibility(updatedConfiguration.settings.showMenuBarIcon)
        usageStatistics.setEnabled(updatedConfiguration.settings.recordUsageStatistics)
        publishRegistrationIssues()
        rebuildMenu()
    }

    private func applyDockVisibility(_ showDockIcon: Bool) {
        let policy: NSApplication.ActivationPolicy = showDockIcon ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
    }

    private func applyStatusItemVisibility(_ showMenuBarIcon: Bool) {
        statusItem?.isVisible = showMenuBarIcon
    }

    @objc private func openConfiguration() {
        do {
            _ = try configurationStore.loadOrCreate()
            NSWorkspace.shared.open(configurationStore.fileURL)
        } catch {
            loadError = error
            rebuildMenu()
        }
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            loadError = nil
        } catch {
            loadError = error
        }
        rebuildMenu()
    }

    @objc private func quitApplication() {
        NSApp.terminate(nil)
    }
}

extension AppDelegate: NSMenuDelegate {
    /// The switch counter changes while the menu sits idle, so refresh the one
    /// line that goes stale instead of rebuilding the whole menu.
    func menuNeedsUpdate(_ menu: NSMenu) {
        todayMenuItem?.title = todayUsageTitle()
    }
}
