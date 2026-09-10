import Foundation

@MainActor
enum SettingsBindingSelfTest {
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append("Shortcut row bindings: " + message) }
        }
        let shortcuts = (0..<3).map { index in
            ShortcutDefinition(
                id: "row-\(index)", name: "Row \(index)", bundleIdentifier: "com.example.app\(index)",
                key: "", modifiers: [], enabled: false, launchIfNeeded: false
            )
        }
        func model(_ rows: [ShortcutDefinition]) -> SettingsViewModel {
            SettingsViewModel(
                configuration: .init(version: 1, shortcuts: rows),
                store: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("keychord-binding-test-\(UUID().uuidString).json")),
                onApply: { _ in }
            )
        }
        for removedIndex in shortcuts.indices {
            let viewModel = model(shortcuts)
            // SwiftUI can retain these bindings while a removed row animates out.
            let bindings = shortcuts.map { viewModel.binding(forShortcutID: $0.id)! }
            let removed = shortcuts[removedIndex]
            viewModel.removeShortcut(id: removed.id)
            for (index, binding) in bindings.enumerated() {
                check(binding.wrappedValue.id == shortcuts[index].id,
                      "removing row \(removedIndex) preserves binding identity for row \(index)")
            }
            let survivors = viewModel.configuration.shortcuts
            var staleEdit = removed
            staleEdit.name = "Late disappearing-row update"
            bindings[removedIndex].wrappedValue = staleEdit
            check(viewModel.configuration.shortcuts == survivors,
                  "a deleted row's late write does not edit a sibling or resurrect the row")
            for index in shortcuts.indices where index != removedIndex {
                var edit = bindings[index].wrappedValue
                edit.name = "Edited \(index)"
                bindings[index].wrappedValue = edit
                check(viewModel.configuration.shortcuts.first { $0.id == edit.id }?.name == edit.name,
                      "surviving row \(index) remains editable after removal")
            }
        }

        let single = model([shortcuts[0]])
        let lastBinding = single.binding(forShortcutID: shortcuts[0].id)!
        single.removeShortcut(id: shortcuts[0].id)
        check(lastBinding.wrappedValue.id == shortcuts[0].id, "last row remains readable during teardown")
        lastBinding.wrappedValue = shortcuts[0]
        check(single.configuration.shortcuts.isEmpty, "late write leaves the empty list empty")
        check(single.binding(forShortcutID: shortcuts[0].id) == nil, "new binding is unavailable for a deleted ID")

        let reordered = model(shortcuts)
        let originalBinding = reordered.binding(forShortcutID: shortcuts[0].id)!
        reordered.configuration.shortcuts.reverse()
        reordered.configuration.shortcuts[2].name = "Updated current value"
        check(originalBinding.wrappedValue.name == "Updated current value", "reads current value by ID after reorder")
        var changedIdentity = originalBinding.wrappedValue
        changedIdentity.id = shortcuts[1].id
        let before = reordered.configuration.shortcuts
        originalBinding.wrappedValue = changedIdentity
        check(reordered.configuration.shortcuts == before, "row binding cannot change shortcut identity")
        return failures
    }
}
