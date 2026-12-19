import AppKit
@preconcurrency import ApplicationServices

struct WindowCandidate: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let detail: String
    var displayTitle: String { title.isEmpty ? "Untitled window" : title }
}

struct WindowSwitchResult: Sendable {
    var outcome: SwitchOutcome = .ignored
    var issue: String?
}

enum WindowControlError: Error, LocalizedError {
    case permission, unavailable, ambiguous, unsupported, fullScreen, unresponsive, focusFailed

    var errorDescription: String? {
        switch self {
        case .permission: "Allow Accessibility in System Settings to use window shortcuts."
        case .unavailable: "Window unavailable. Choose an open window again."
        case .ambiguous: "More than one window has this title. Choose the window again."
        case .unsupported: "This window does not support the requested action."
        case .fullScreen: "Exit full screen before minimizing this window."
        case .unresponsive: "The app did not respond. Try again when it is ready."
        case .focusFailed: "Could not focus this window. Check for a dialog or another Space."
        }
    }
}

/// Kept separate from AX so routing, ambiguity, and failure handling are testable.
protocol WindowControlling: AnyObject {
    var isTrusted: Bool { get }
    func resolve(_ target: WindowTarget, bundleIdentifier: String) throws -> UUID
    func isFocused(_ id: UUID) throws -> Bool
    func minimize(_ id: UUID) throws
    func focus(_ id: UUID) throws
}

enum WindowSwitchEngine {
    static func perform(_ shortcut: ShortcutDefinition, using controller: WindowControlling) -> WindowSwitchResult {
        guard let target = shortcut.windowTarget else { return .init() }
        guard controller.isTrusted else { return .init(issue: WindowControlError.permission.localizedDescription) }
        do {
            let id = try controller.resolve(target, bundleIdentifier: shortcut.bundleIdentifier)
            if try controller.isFocused(id) {
                guard shortcut.hideWhenFrontmost else { return .init() }
                try controller.minimize(id)
                return .init(outcome: .minimized)
            }
            try controller.focus(id)
            return .init(outcome: .activated)
        } catch {
            return .init(issue: error.localizedDescription)
        }
    }

    static func uniqueTitleMatch(_ title: String, in candidates: [WindowCandidate]) throws -> UUID {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WindowControlError.unavailable
        }
        let matches = candidates.filter { $0.title == title }
        guard matches.count <= 1 else { throw WindowControlError.ambiguous }
        guard let match = matches.first else { throw WindowControlError.unavailable }
        return match.id
    }
}

/// All AX objects and calls stay on this serial queue. Nothing polls the desktop;
/// workspace restores wait, bounded, only for apps they just launched or unhid.
/// Each IPC has a timeout; discovery has a total budget and reads only the chosen app.
final class WindowShortcutService: @unchecked Sendable {
    static let shared = WindowShortcutService()
    let queue = DispatchQueue(label: "com.harry.keychord.windows", qos: .userInitiated)
    private let controller = AccessibilityWindowController()

    var isTrusted: Bool { AXIsProcessTrusted() }

    @MainActor
    func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    func openAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func windows(for bundleIdentifier: String) async throws -> [WindowCandidate] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do { continuation.resume(returning: try controller.windows(for: bundleIdentifier)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    func perform(_ shortcut: ShortcutDefinition) async -> WindowSwitchResult {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: WindowSwitchEngine.perform(shortcut, using: controller))
            }
        }
    }

    func statuses(for shortcuts: [ShortcutDefinition]) async -> [String: String] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                var issues: [String: String] = [:]
                // No enumeration or IPC here. Validate live references when a chord is pressed.
                for shortcut in shortcuts {
                    guard let target = shortcut.windowTarget else { continue }
                    if !controller.isTrusted {
                        issues[shortcut.id] = WindowControlError.permission.localizedDescription
                    } else if !controller.hasBinding(target.bindingID) && !target.reconnectByTitle {
                        issues[shortcut.id] = WindowControlError.unavailable.localizedDescription
                    }
                }
                continuation.resume(returning: issues)
            }
        }
    }
}

private final class AccessibilityWindowController {
    private struct Window {
        let element: AXUIElement
        let application: NSRunningApplication
        let appElement: AXUIElement
    }
    private var windowsByID: [UUID: Window] = [:]
    // Selection IDs survive title changes while the live AX window exists.
    private var aliases: [UUID: UUID] = [:]
    var isTrusted: Bool { AXIsProcessTrusted() }
    func hasBinding(_ id: UUID) -> Bool { windowsByID[aliases[id] ?? id] != nil }

    func windows(for bundleIdentifier: String) throws -> [WindowCandidate] {
        guard isTrusted else { throw WindowControlError.permission }
        let deadline = Date().addingTimeInterval(3)
        var candidates: [WindowCandidate] = []
        var currentIDs = Set<UUID>()
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        for application in applications {
            guard Date() < deadline else { throw WindowControlError.unresponsive }
            let app = AXUIElementCreateApplication(application.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.25)
            let elements: [AXUIElement] = try attribute(app, kAXWindowsAttribute) ?? []
            guard elements.count <= 100 else { throw WindowControlError.unsupported }
            for (index, element) in elements.enumerated() {
                guard Date() < deadline else { throw WindowControlError.unresponsive }
                AXUIElementSetMessagingTimeout(element, 0.25)
                let role: String? = try attribute(element, kAXRoleAttribute)
                guard role == (kAXWindowRole as String) else { continue }
                let title: String = try attribute(element, kAXTitleAttribute) ?? ""
                let minimized: Bool = try attribute(element, kAXMinimizedAttribute) ?? false
                let id = windowsByID.first {
                    !$0.value.application.isTerminated
                        && $0.value.application.processIdentifier == application.processIdentifier
                        && CFEqual($0.value.element, element)
                }?.key ?? UUID()
                windowsByID[id] = Window(element: element, application: application, appElement: app)
                currentIDs.insert(id)
                candidates.append(.init(
                    id: id, title: title,
                    detail: "Window \(index + 1)" + (minimized ? " · Minimized" : "")
                ))
            }
        }
        // Remove closed windows only after a complete enumeration; a timeout must
        // never invalidate live bindings or make a partial title match look unique.
        windowsByID = windowsByID.filter {
            !$0.value.application.isTerminated
                && ($0.value.application.bundleIdentifier != bundleIdentifier || currentIDs.contains($0.key))
        }
        aliases = aliases.filter { windowsByID[$0.value] != nil }
        return candidates
    }

    private func window(_ id: UUID) throws -> Window {
        guard let window = windowsByID[id], !window.application.isTerminated else {
            throw WindowControlError.unavailable
        }
        return window
    }

    private func attribute<T>(_ element: AXUIElement, _ name: String) throws -> T? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if error == .attributeUnsupported || error == .noValue { return nil }
        try check(error)
        return value as? T
    }

    private func check(_ error: AXError) throws {
        guard error != .success else { return }
        switch error {
        case .apiDisabled: throw WindowControlError.permission
        case .invalidUIElement: throw WindowControlError.unavailable
        case .cannotComplete: throw WindowControlError.unresponsive
        default: throw WindowControlError.unsupported
        }
    }

    private func set(_ element: AXUIElement, _ name: String, _ value: Bool) throws {
        var settable = DarwinBoolean(false)
        try check(AXUIElementIsAttributeSettable(element, name as CFString, &settable))
        guard settable.boolValue else { throw WindowControlError.unsupported }
        try check(AXUIElementSetAttributeValue(element, name as CFString, value ? kCFBooleanTrue : kCFBooleanFalse))
    }
}

extension AccessibilityWindowController: WindowControlling {
    func resolve(_ target: WindowTarget, bundleIdentifier: String) throws -> UUID {
        let cached = aliases[target.bindingID] ?? target.bindingID
        let candidates = try windows(for: bundleIdentifier)
        if candidates.contains(where: { $0.id == cached }) { return cached }
        guard target.reconnectByTitle else { throw WindowControlError.unavailable }
        let id = try WindowSwitchEngine.uniqueTitleMatch(target.title, in: candidates)
        aliases[target.bindingID] = id
        return id
    }

    func isFocused(_ id: UUID) throws -> Bool {
        let target = try window(id)
        guard target.application.isActive, !target.application.isHidden else { return false }
        let minimized: Bool = try attribute(target.element, kAXMinimizedAttribute) ?? false
        guard !minimized else { return false }
        guard let focused: AXUIElement = try attribute(target.appElement, kAXFocusedWindowAttribute) else {
            return false
        }
        return CFEqual(focused, target.element)
    }

    func minimize(_ id: UUID) throws {
        let target = try window(id)
        AXUIElementSetMessagingTimeout(target.element, 1.5)
        let fullScreen: Bool = try attribute(target.element, "AXFullScreen") ?? false
        guard !fullScreen else { throw WindowControlError.fullScreen }
        try set(target.element, kAXMinimizedAttribute, true)
        try waitForMinimized(true, window: target.element)
    }

    private func waitForMinimized(_ expected: Bool, window: AXUIElement) throws {
        // AX writes can be acknowledged before the Dock animation updates state.
        // Bound the wait and verify the result rather than count the request itself.
        let deadline = Date().addingTimeInterval(1.5)
        repeat {
            let minimized: Bool? = try attribute(window, kAXMinimizedAttribute)
            if minimized == expected { return }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        throw WindowControlError.unresponsive
    }

    func focus(_ id: UUID) throws {
        let target = try window(id)
        AXUIElementSetMessagingTimeout(target.element, 1.5)
        let minimized: Bool = try attribute(target.element, kAXMinimizedAttribute) ?? false
        if minimized {
            try set(target.element, kAXMinimizedAttribute, false)
            try waitForMinimized(false, window: target.element)
        }
        // unhide() can return false even when a subsequent activation succeeds.
        // Treat activation plus verified window focus as the success criterion.
        if target.application.isHidden { _ = target.application.unhide() }
        let activated = target.application.activate(options: [])
        guard activated else { throw WindowControlError.focusFailed }
        // Main is not the same as keyboard focus. Raise and then verify focusedWindow.
        try? set(target.element, kAXMainAttribute, true)
        try check(AXUIElementPerformAction(target.element, kAXRaiseAction as CFString))
        let focusDeadline = Date().addingTimeInterval(1.5)
        repeat {
            if try isFocused(id) { return }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < focusDeadline
        throw WindowControlError.focusFailed
    }
}
