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
    case minimized
    case launched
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
        guard shortcut.windowTarget == nil else { return .ignored }
        NSLog("KeyChord performing shortcut: %@ (%@)", shortcut.name, shortcut.bundleIdentifier)
        if let application = workspace.runningApplications(
            bundleIdentifier: shortcut.bundleIdentifier
        ).first {
            if application.isActive {
                guard shortcut.hideWhenFrontmost else { return .ignored }
                NSLog("KeyChord hiding frontmost app: %@", shortcut.name)
                _ = application.hide()
                return .hidden
            }

            if application.isHidden {
                _ = application.unhide()
            }
            let didActivate: Bool
            if shortcut.activateAllWindows {
                didActivate = application.activateAllWindows()
            } else {
                didActivate = application.activateFrontWindow()
            }
            NSLog("KeyChord direct activation result for %@: %d", shortcut.name, didActivate ? 1 : 0)
            if didActivate {
                NSLog(
                    "KeyChord refreshing %@ through NSWorkspace to reopen closed windows",
                    shortcut.bundleIdentifier
                )
            } else {
                NSLog(
                    "KeyChord activation was refused for %@; retrying through NSWorkspace",
                    shortcut.bundleIdentifier
                )
            }
            // Direct activation can succeed by changing only the menu bar when
            // an app's last window was closed. Launch Services follows the same
            // reopen contract as clicking the Dock icon: existing windows stay
            // intact, while a windowless process gets a chance to create one.
            workspace.openApplication(bundleIdentifier: shortcut.bundleIdentifier)
            return .activated
        }

        guard shortcut.launchIfNeeded else {
            NSLog("KeyChord app %@ is not running and launchIfNeeded is false", shortcut.name)
            return .ignored
        }
        NSLog("KeyChord launching stopped app: %@ (%@)", shortcut.name, shortcut.bundleIdentifier)
        workspace.openApplication(bundleIdentifier: shortcut.bundleIdentifier)
        return .launched
    }
}
