import Foundation

@MainActor
enum ShortcutReplacementSelfTest {
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ value: Bool, _ message: String) {
            if !value { failures.append("Shortcut replacement: " + message) }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let source = ShortcutDefinition(id: "app", name: "App", bundleIdentifier: "com.example.app",
                                        key: "a", modifiers: [.option, .control], enabled: true, launchIfNeeded: true)
        var disabled = source
        disabled.id = "disabled"
        disabled.enabled = false
        var target = source
        target.id = "window"
        target.name = "Window"
        target.enabled = false
        target.key = "b"
        target.windowTarget = .init(bindingID: UUID(), title: "Window", applicationName: "App")
        let original = SwitcherConfiguration(version: 2, shortcuts: [source, disabled, target])
        var applied = 0
        let model = SettingsViewModel(configuration: original, store: store, onApply: { _ in applied += 1 })
        do {
            try store.save(original)
            // Merely recording a conflict / cancelling must not alter either row.
            let conflict = model.assignShortcut(to: target.id, key: "A", modifiers: [.control, .option])!
            check(conflict.sources.count == 2, "confirmation includes enabled and disabled owners")
            check(model.configuration == original && !model.isDirty && applied == 0, "cancel leaves assignments intact")
            model.moveShortcut(conflict)
            check(model.configuration.shortcuts.prefix(2).allSatisfy { !$0.enabled && $0.key.isEmpty && $0.modifiers.isEmpty },
                  "row replacement clears all old owners")
            check(model.configuration.shortcuts[2].enabled && model.configuration.shortcuts[2].key == "A", "new owner is enabled")
            check(try store.loadOrCreate() == model.configuration && !model.isDirty && applied == 1,
                  "row replacement saves and applies immediately")
            model.configuration = original
            check(try store.loadOrCreate() == original && applied == 2, "restoring assignments saves them too")

            var draft = target
            draft.key = "a"
            let confirmation = model.shortcutConflict(for: draft)!
            model.configuration.shortcuts[1].key = "c"
            let changed = model.configuration
            let appliedBeforeStale = applied
            do {
                try model.saveWindowShortcut(draft, replacing: confirmation)
                failures.append("Shortcut replacement: stale confirmation accepted")
            } catch { }
            check(model.configuration == changed && applied == appliedBeforeStale,
                  "stale confirmation preserves current assignments")
            model.configuration = original
            let appliedBeforeWizard = applied
            try model.saveWindowShortcut(draft, replacing: confirmation)
            check(model.configuration.shortcuts.count == 3 && model.configuration.shortcuts[2].enabled,
                  "wizard replaces existing target and enables it")
            check(model.configuration.shortcuts[2].windowTarget == target.windowTarget,
                  "window binding survives replacement")
            check(model.configuration.shortcuts[0].launchIfNeeded && model.configuration.shortcuts[0].key.isEmpty,
                  "clearing old shortcut preserves app settings")
            check(try store.loadOrCreate() == model.configuration && !model.isDirty && applied == appliedBeforeWizard + 1,
                  "wizard persists and applies replacement together")

            // Reassign a window-owned combination to a new window, retaining both rows.
            var newWindow = draft
            newWindow.id = "new-window"
            newWindow.windowTarget?.bindingID = UUID()
            let windowConflict = model.shortcutConflict(for: newWindow)!
            try model.saveWindowShortcut(newWindow, replacing: windowConflict)
            check(model.configuration.shortcuts.count == 4 && !model.configuration.shortcuts[2].enabled
                    && model.configuration.shortcuts[3].enabled, "window to window replacement works")

            // A real filesystem failure must not clear owners or apply partial settings.
            let blocked = directory.appendingPathComponent("not-a-directory")
            try Data("blocked".utf8).write(to: blocked)
            let failing = SettingsViewModel(configuration: original,
                store: ConfigurationStore(fileURL: blocked.appendingPathComponent("config.json")),
                onApply: { _ in failures.append("Shortcut replacement: applied despite failed write") })
            do {
                try failing.saveWindowShortcut(draft, replacing: failing.shortcutConflict(for: draft)!)
                failures.append("Shortcut replacement: failed write accepted")
            } catch { }
            check(failing.configuration == original && !failing.isDirty, "failed disk write preserves original owners")
        } catch { failures.append("Shortcut replacement: \(error.localizedDescription)") }
        return failures
    }
}
