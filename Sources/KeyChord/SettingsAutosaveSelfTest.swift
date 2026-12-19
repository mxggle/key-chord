import Foundation

/// Settings has no Save button: each edit is written and applied on its own,
/// and an edit that cannot be saved stays visibly unsaved instead.
@MainActor
enum SettingsAutosaveSelfTest {
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ value: Bool, _ message: String) {
            if !value { failures.append("Settings autosave: " + message) }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let app = ShortcutDefinition(id: "app", name: "App", bundleIdentifier: "com.example.app",
                                     key: "a", modifiers: [.option], enabled: true, launchIfNeeded: true)
        var other = app
        other.id = "other"
        other.name = "Other"
        other.bundleIdentifier = "com.example.other"
        other.key = "b"
        var window = app
        window.id = "window"
        window.name = "Window"
        window.key = "w"
        window.windowTarget = .init(bindingID: UUID(), title: "Doc", applicationName: "App")
        let original = SwitcherConfiguration(version: 2, shortcuts: [app, other, window])
        var applied: [SwitcherConfiguration] = []
        let model = SettingsViewModel(configuration: original, store: store, onApply: { applied.append($0) })
        do {
            try store.save(original)

            // A single edit through a row binding is saved and applied at once.
            let binding = model.binding(forShortcutID: app.id)!
            var edit = binding.wrappedValue
            edit.launchIfNeeded = false
            binding.wrappedValue = edit
            check(!model.isDirty && applied.count == 1, "row edit is applied without a Save step")
            check(try store.loadOrCreate().shortcuts[0].launchIfNeeded == false, "row edit is written to disk")

            // Settings toggles save on their own too.
            model.configuration.settings.showShortcutsInMenu.toggle()
            check(try store.loadOrCreate().settings == model.configuration.settings && applied.count == 2,
                  "settings toggle saves immediately")

            // Clearing a recorded shortcut is one valid step, never an invalid intermediate.
            _ = model.assignShortcut(to: other.id, key: "", modifiers: [])
            let cleared = try store.loadOrCreate().shortcuts[1]
            check(cleared.key.isEmpty && !cleared.enabled && !model.isDirty, "clearing a shortcut saves a valid row")

            // Invalid edits stay unsaved and are not applied; Revert restores the saved state.
            let appliedBeforeInvalid = applied.count
            let savedBeforeInvalid = try store.loadOrCreate()
            var invalid = model.configuration.shortcuts[1]
            invalid.enabled = true
            model.binding(forShortcutID: other.id)!.wrappedValue = invalid
            check(model.isDirty && applied.count == appliedBeforeInvalid, "invalid edit is not applied")
            check(try store.loadOrCreate() == savedBeforeInvalid, "invalid edit is not written")
            check(model.feedbackIsError && model.feedbackMessage != nil, "invalid edit explains why it was not saved")
            model.revert()
            check(!model.isDirty && model.configuration == savedBeforeInvalid, "revert returns to the saved state")

            // Changing the application keeps the recorded keys and options.
            let beforeChange = model.configuration.shortcuts[0]
            model.replaceApplication(for: app.id, bundleIdentifier: "com.example.new", name: "New App")
            let changed = model.configuration.shortcuts[0]
            check(changed.bundleIdentifier == "com.example.new" && changed.name == "New App",
                  "change application updates the target app")
            check(changed.key == beforeChange.key && changed.modifiers == beforeChange.modifiers
                    && changed.enabled == beforeChange.enabled && changed.id == beforeChange.id
                    && changed.launchIfNeeded == beforeChange.launchIfNeeded,
                  "change application keeps keys, state and options")
            check(try store.loadOrCreate().shortcuts[0] == changed && applied.last?.shortcuts[0] == changed,
                  "change application saves and applies immediately")

            let beforeDuplicate = model.configuration
            model.replaceApplication(for: app.id, bundleIdentifier: other.bundleIdentifier, name: "Dup")
            check(model.configuration == beforeDuplicate && model.feedbackIsError,
                  "change application rejects an app that already has a shortcut")
            model.replaceApplication(for: window.id, bundleIdentifier: "com.example.elsewhere", name: "Elsewhere")
            check(model.configuration == beforeDuplicate, "window shortcuts cannot have their app swapped")

            // A disk failure leaves the edit unsaved and unapplied.
            let blocked = directory.appendingPathComponent("not-a-directory")
            try Data("blocked".utf8).write(to: blocked)
            var failingApplied = 0
            let failing = SettingsViewModel(configuration: original,
                store: ConfigurationStore(fileURL: blocked.appendingPathComponent("config.json")),
                onApply: { _ in failingApplied += 1 })
            failing.configuration.settings.showShortcutsInMenu.toggle()
            check(failing.isDirty && failingApplied == 0 && failing.feedbackIsError,
                  "failed write is reported and not applied")
        } catch { failures.append("Settings autosave: \(error.localizedDescription)") }
        return failures
    }
}
