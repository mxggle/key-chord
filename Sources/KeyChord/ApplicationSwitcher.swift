import AppKit

protocol RunningApplicationControlling: AnyObject {
    var isActive: Bool { get }
    var isHidden: Bool { get }
    @discardableResult func hide() -> Bool
    @discardableResult func unhide() -> Bool
    @discardableResult func activateAllWindows() -> Bool
    @discardableResult func activateFrontWindow() -> Bool
}

extension NSRunningApplication: RunningApplicationControlling {
    func activateAllWindows() -> Bool {
        activate(options: [.activateAllWindows])
    }

    func activateFrontWindow() -> Bool {
        activate(options: [])
    }
}

protocol WorkspaceControlling: AnyObject {
    func runningApplications(bundleIdentifier: String) -> [RunningApplicationControlling]
    func openApplication(bundleIdentifier: String)
}

final class SystemWorkspace: WorkspaceControlling {
    func runningApplications(bundleIdentifier: String) -> [RunningApplicationControlling] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    }

    func openApplication(bundleIdentifier: String) {
        let workspace = NSWorkspace.shared
        guard let applicationURL = workspace.urlForApplication(
            withBundleIdentifier: bundleIdentifier
        ) else {
            NSLog("KeyChord could not find an application for %@", bundleIdentifier)
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        workspace.openApplication(at: applicationURL, configuration: configuration) { _, error in
            if let error {
                NSLog("KeyChord could not launch %@: %@", bundleIdentifier, error.localizedDescription)
            }
        }
    }
}

/// What a chord press actually did. Usage statistics only count presses that
/// moved something on screen.
enum SwitchOutcome: String, Equatable, Sendable {
    case activated
    case hidden
    case launched
    /// A text action delivered its payload to a URL or another app.
    case sent
    case ignored

    var countsAsSwitch: Bool {
        self != .ignored
    }
}

final class ApplicationSwitcher {
    private let workspace: WorkspaceControlling

    init(workspace: WorkspaceControlling = SystemWorkspace()) {
        self.workspace = workspace
    }

    @discardableResult
    func perform(_ shortcut: ShortcutDefinition) -> SwitchOutcome {
        perform(
            bundleIdentifier: shortcut.bundleIdentifier,
            name: shortcut.name,
            // An app shortcut that does not hide when frontmost is exactly an
            // `activate` step: pressing it while the app is already in front
            // leaves the screen alone.
            mode: shortcut.hideWhenFrontmost ? .toggle : .activate,
            launchIfNeeded: shortcut.launchIfNeeded,
            activateAllWindows: shortcut.activateAllWindows
        )
    }

    /// The one place an application is activated or hidden.
    ///
    /// A chord press and a workflow's app step both land here, so "press the
    /// chord again to hide it" behaves the same however it was reached.
    @discardableResult
    func perform(
        bundleIdentifier: String,
        name: String,
        mode: AppStepMode,
        launchIfNeeded: Bool,
        activateAllWindows: Bool
    ) -> SwitchOutcome {
        NSLog("KeyChord performing %@ on %@ (%@)", mode.rawValue, name, bundleIdentifier)
        if let application = workspace.runningApplications(
            bundleIdentifier: bundleIdentifier
        ).first {
            if mode == .hide {
                guard !application.isHidden else { return .ignored }
                NSLog("KeyChord hiding app: %@", name)
                _ = application.hide()
                return .hidden
            }

            if application.isActive {
                guard mode == .toggle else { return .ignored }
                NSLog("KeyChord hiding frontmost app: %@", name)
                _ = application.hide()
                return .hidden
            }

            if application.isHidden {
                _ = application.unhide()
            }
            let didActivate: Bool
            if activateAllWindows {
                didActivate = application.activateAllWindows()
            } else {
                didActivate = application.activateFrontWindow()
            }
            NSLog("KeyChord direct activation result for %@: %d", name, didActivate ? 1 : 0)
            if didActivate {
                NSLog(
                    "KeyChord refreshing %@ through NSWorkspace to reopen closed windows",
                    bundleIdentifier
                )
            } else {
                NSLog(
                    "KeyChord activation was refused for %@; retrying through NSWorkspace",
                    bundleIdentifier
                )
            }
            // Direct activation can succeed by changing only the menu bar when
            // an app's last window was closed. Launch Services follows the same
            // reopen contract as clicking the Dock icon: existing windows stay
            // intact, while a windowless process gets a chance to create one.
            workspace.openApplication(bundleIdentifier: bundleIdentifier)
            return .activated
        }

        guard mode != .hide else { return .ignored }
        guard launchIfNeeded else {
            NSLog("KeyChord app %@ is not running and launchIfNeeded is false", name)
            return .ignored
        }
        NSLog("KeyChord launching stopped app: %@ (%@)", name, bundleIdentifier)
        workspace.openApplication(bundleIdentifier: bundleIdentifier)
        return .launched
    }
}
