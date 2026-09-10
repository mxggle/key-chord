import Foundation

@MainActor
enum WindowSelfTest {
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ value: Bool, _ message: String) {
            if !value { failures.append("Window shortcuts: " + message) }
        }
        let id = UUID()
        var shortcut = ShortcutDefinition(
            id: "window-test", name: "Project A", bundleIdentifier: "com.example.editor",
            key: "a", modifiers: [.control, .option], enabled: true, launchIfNeeded: false,
            windowTarget: .init(bindingID: id, title: "Project A", applicationName: "Editor")
        )
        let controller = FakeWindowController(id: id)
        var result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(result.outcome == .activated && controller.focusedIDs == [id], "focuses selected window")
        result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(result.outcome == .minimized && controller.minimizedIDs == [id], "second press minimizes only selected window")
        check(result.outcome.countsAsSwitch, "successful minimize counts as a switch")
        result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(result.outcome == .activated && controller.focusedIDs.count == 2, "restores selected minimized window")
        controller.focused = UUID()
        result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(result.outcome == .activated, "active sibling window does not trigger minimize")
        shortcut.hideWhenFrontmost = false
        result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(result.outcome == .ignored && result.issue == nil, "focus-only shortcut is a no-op when focused")
        shortcut.hideWhenFrontmost = true
        controller.actionError = WindowControlError.unsupported
        result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(result.outcome == .ignored && result.issue != nil, "unsupported minimize does not count success")
        controller.focused = nil
        result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(!result.outcome.countsAsSwitch && result.issue != nil, "failed activation does not count success")
        controller.actionError = nil
        controller.resolveError = WindowControlError.unavailable
        let actionsBefore = controller.focusedIDs.count + controller.minimizedIDs.count
        result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(result.issue == WindowControlError.unavailable.localizedDescription, "closed window has actionable failure")
        check(actionsBefore == controller.focusedIDs.count + controller.minimizedIDs.count, "unavailable target never acts on another window")
        controller.isTrusted = false
        let resolutionsBefore = controller.resolveCount
        result = WindowSwitchEngine.perform(shortcut, using: controller)
        check(result.issue == WindowControlError.permission.localizedDescription, "denied permission is reported")
        check(controller.resolveCount == resolutionsBefore, "permission denial makes no window calls")

        let candidate = WindowCandidate(id: id, title: "Project A", detail: "Window 1")
        do {
            let match = try WindowSwitchEngine.uniqueTitleMatch("Project A", in: [candidate])
            check(match == id, "unique exact title reconnects")
        } catch { failures.append(error.localizedDescription) }
        for (title, candidates) in [
            ("", [candidate]), ("Project", [candidate]), ("project a", [candidate]),
            ("Project A", []),
            ("Project A", [candidate, WindowCandidate(id: UUID(), title: "Project A", detail: "Window 2")])
        ] {
            do {
                _ = try WindowSwitchEngine.uniqueTitleMatch(title, in: candidates)
                failures.append("Window shortcuts: empty, partial, missing or ambiguous title was accepted")
            } catch { /* Must fail closed. */ }
        }
        do {
            let encoded = try JSONEncoder().encode(shortcut)
            check(try JSONDecoder().decode(ShortcutDefinition.self, from: encoded) == shortcut, "window target round-trips")
            let oldJSON = #"{"id":"old","name":"Old","bundleIdentifier":"com.example.old","key":"a","modifiers":["option"],"enabled":true,"launchIfNeeded":true}"#
            let old = try JSONDecoder().decode(ShortcutDefinition.self, from: Data(oldJSON.utf8))
            check(old.windowTarget == nil, "legacy config remains app mode")
            var second = shortcut
            second.id = "second"; second.key = "b"; second.windowTarget?.bindingID = UUID()
            try ConfigurationValidator.validate(.init(version: 2, shortcuts: [shortcut, second]))
            check(true, "multiple window shortcuts for one app validate")
            do {
                try ConfigurationValidator.validate(.init(version: 1, shortcuts: [shortcut]))
                failures.append("Window shortcuts: window target accepted under legacy schema")
            } catch { }
            second.key = shortcut.key
            do {
                try ConfigurationValidator.validate(.init(version: 2, shortcuts: [shortcut, second]))
                failures.append("Window shortcuts: duplicate window chord accepted")
            } catch { }
            var invalid = shortcut
            invalid.windowTarget?.title = ""
            invalid.windowTarget?.reconnectByTitle = true
            do {
                try ConfigurationValidator.validate(.init(version: 2, shortcuts: [invalid]))
                failures.append("Window shortcuts: blank automatic matching rule accepted")
            } catch { }
        } catch { failures.append("Window config: \(error.localizedDescription)") }

        // Saving a wizard draft is atomic; conflicts must preserve the old file and list.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let model = SettingsViewModel(configuration: .init(version: 1, shortcuts: []), store: store, onApply: { _ in })
        do {
            try model.saveWindowShortcut(shortcut)
            check(model.configuration.version == 2, "window save upgrades schema so older binaries fail closed")
            check(!model.isDirty && model.configuration.shortcuts == [shortcut], "wizard saves complete enabled shortcut")
            var replacement = shortcut
            replacement.windowTarget?.bindingID = UUID()
            try model.saveWindowShortcut(replacement)
            check(model.configuration.shortcuts.count == 1, "reselection replaces rather than duplicates shortcut")
            var conflict = shortcut
            conflict.id = "conflict"
            do {
                try model.saveWindowShortcut(conflict)
                failures.append("Window shortcuts: wizard accepted conflicting shortcut")
            } catch { }
            check(model.configuration.shortcuts == [replacement], "failed save preserves settings")
            check(try store.loadOrCreate().shortcuts == [replacement], "failed save preserves disk configuration")
        } catch { failures.append("Window wizard: \(error.localizedDescription)") }
        return failures
    }
}

private final class FakeWindowController: WindowControlling {
    let id: UUID
    var isTrusted = true
    var focused: UUID?
    var focusedIDs: [UUID] = []
    var minimizedIDs: [UUID] = []
    var actionError: Error?
    var resolveError: Error?
    var resolveCount = 0
    init(id: UUID) { self.id = id }
    func resolve(_ target: WindowTarget, bundleIdentifier: String) throws -> UUID {
        resolveCount += 1
        if let resolveError { throw resolveError }
        return id
    }
    func isFocused(_ id: UUID) throws -> Bool { focused == id }
    func minimize(_ id: UUID) throws {
        if let actionError { throw actionError }
        minimizedIDs.append(id); focused = nil
    }
    func focus(_ id: UUID) throws {
        if let actionError { throw actionError }
        focusedIDs.append(id); focused = id
    }
}
