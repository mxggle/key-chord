import AppKit
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var configuration: SwitcherConfiguration
    @Published var searchText = ""
    @Published var selectedSection: SettingsSection? = .shortcuts
    @Published private(set) var feedbackMessage: String?
    @Published private(set) var feedbackIsError = false
    @Published private(set) var launchAtLoginEnabled: Bool
    @Published private(set) var registrationIssues: [String: String] = [:]
    @Published var windowSetup: WindowSetupRequest?
    @Published private(set) var windowIssues: [String: String] = [:]
    @Published private(set) var usageSummary: UsageSummary = .empty

    private let store: ConfigurationStore
    private let statistics: UsageStatisticsStore?
    private let onApply: (SwitcherConfiguration) -> Void
    private var persistedConfiguration: SwitcherConfiguration
    private var feedbackSequence = 0

    init(
        configuration: SwitcherConfiguration,
        store: ConfigurationStore,
        statistics: UsageStatisticsStore? = nil,
        onApply: @escaping (SwitcherConfiguration) -> Void
    ) {
        self.configuration = configuration
        persistedConfiguration = configuration
        self.store = store
        self.statistics = statistics
        self.onApply = onApply
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
        refreshStatistics()
    }

    var isDirty: Bool {
        configuration != persistedConfiguration
    }

    var validationMessage: String? {
        do {
            try ConfigurationValidator.validate(configuration)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var filteredShortcuts: [ShortcutDefinition] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return configuration.shortcuts
        }
        return configuration.shortcuts.filter { shortcut in
            shortcut.name.localizedCaseInsensitiveContains(query)
                || shortcut.bundleIdentifier.localizedCaseInsensitiveContains(query)
                || shortcut.displayShortcut.localizedCaseInsensitiveContains(query)
        }
    }

    struct ShortcutConflict: Identifiable, Equatable {
        let sources: [ShortcutDefinition]
        var sourceName: String { sources.map { "“\($0.name)”" }.joined(separator: ", ") }
        let targetID: String
        let targetName: String
        let key: String
        let modifiers: [ShortcutModifier]

        var id: String {
            "\(sources.map(\.id).joined(separator: ",")):\(targetID):\(key):\(modifiers.map(\.rawValue).joined(separator: ","))"
        }

        var displayShortcut: String {
            ShortcutDefinition(
                id: "preview",
                name: "Preview",
                bundleIdentifier: "com.example.preview",
                key: key,
                modifiers: modifiers,
                enabled: false,
                launchIfNeeded: false
            ).displayShortcut
        }
    }

    func binding(forShortcutID id: String) -> Binding<ShortcutDefinition>? {
        guard let snapshot = configuration.shortcuts.first(where: { $0.id == id }) else {
            return nil
        }
        // SwiftUI can read or write an outgoing row during its removal animation.
        // Resolve its stable identity each time: saved array indices can either
        // be out of bounds or point at a different shortcut after a deletion.
        // A removed row may still render its snapshot, but cannot mutate the list.
        return Binding(
            get: { self.configuration.shortcuts.first(where: { $0.id == id }) ?? snapshot },
            set: { updated in
                guard updated.id == id,
                      let index = self.configuration.shortcuts.firstIndex(where: { $0.id == id }) else {
                    return
                }
                self.configuration.shortcuts[index] = updated
            }
        )
    }

    /// Applies an available shortcut immediately, or returns a conflict that
    /// the view can present before moving the shortcut away from another app.
    func assignShortcut(
        to targetID: String,
        key: String,
        modifiers: [ShortcutModifier]
    ) -> ShortcutConflict? {
        guard let targetIndex = configuration.shortcuts.firstIndex(where: {
            $0.id == targetID
        }) else {
            return nil
        }

        if key.isEmpty || modifiers.isEmpty {
            configuration.shortcuts[targetIndex].key = ""
            configuration.shortcuts[targetIndex].modifiers = []
            configuration.shortcuts[targetIndex].enabled = false
            return nil
        }

        var target = configuration.shortcuts[targetIndex]
        target.key = key
        target.modifiers = modifiers
        if let conflict = shortcutConflict(for: target) { return conflict }

        configuration.shortcuts[targetIndex].key = key
        configuration.shortcuts[targetIndex].modifiers = modifiers
        return nil
    }

    /// Includes disabled assignments so replacement leaves exactly one owner.
    func shortcutConflict(for target: ShortcutDefinition) -> ShortcutConflict? {
        let sources = configuration.shortcuts.filter {
            $0.id != target.id && $0.usesHotKey(key: target.key, modifiers: target.modifiers)
        }
        guard !sources.isEmpty else { return nil }
        return ShortcutConflict(sources: sources, targetID: target.id, targetName: target.name,
                                key: target.key, modifiers: target.modifiers)
    }

    private enum ReplacementError: LocalizedError {
        case changed
        case confirmationRequired
        var errorDescription: String? {
            switch self {
            case .changed:
                "The shortcut assignments changed. Please try again to review the current conflict."
            case .confirmationRequired:
                "This shortcut is already assigned. Choose Replace Shortcut to reassign it."
            }
        }
    }

    private func clearConfirmedOwners(_ conflict: ShortcutConflict, for target: ShortcutDefinition,
                                      in updated: inout SwitcherConfiguration) throws {
        guard conflict.targetID == target.id,
              target.usesHotKey(key: conflict.key, modifiers: conflict.modifiers),
              let current = shortcutConflict(for: target), current.sources == conflict.sources else {
            throw ReplacementError.changed
        }
        let sourceIDs = Set(conflict.sources.map(\.id))
        for index in updated.shortcuts.indices where sourceIDs.contains(updated.shortcuts[index].id) {
            updated.shortcuts[index].key = ""
            updated.shortcuts[index].modifiers = []
            updated.shortcuts[index].enabled = false
        }
    }

    func moveShortcut(_ conflict: ShortcutConflict) {
        guard let index = configuration.shortcuts.firstIndex(where: { $0.id == conflict.targetID }) else {
            setFeedback(ReplacementError.changed.localizedDescription, isError: true)
            return
        }
        var updated = configuration
        var target = updated.shortcuts[index]
        target.key = conflict.key
        target.modifiers = conflict.modifiers
        target.enabled = true
        do {
            try clearConfirmedOwners(conflict, for: target, in: &updated)
            updated.shortcuts[index] = target
            configuration = updated
            setFeedback("\(conflict.displayShortcut) reassigned to \(target.name). Save to apply.")
        } catch { setFeedback(error.localizedDescription, isError: true) }
    }

    func save() {
        do {
            try store.save(configuration)
            persistedConfiguration = configuration
            setFeedback("Changes saved and shortcuts reloaded.")
            onApply(configuration)
        } catch {
            setFeedback(error.localizedDescription, isError: true)
        }
    }

    func revert() {
        configuration = persistedConfiguration
        setFeedback("Unsaved changes were discarded.")
    }

    func replacePersistedConfiguration(_ newConfiguration: SwitcherConfiguration) {
        guard !isDirty else { return }
        configuration = newConfiguration
        persistedConfiguration = newConfiguration
        refreshStatistics()
        setFeedback(nil)
    }

    func resetToDefaults() {
        configuration = ConfigurationStore.defaultConfiguration
        setFeedback("Defaults restored. Save to apply them.")
    }

    func addApplication() {
        let panel = NSOpenPanel()
        panel.title = "Choose an application"
        panel.prompt = "Add Application"
        panel.message = "Select the application you want to activate with a shortcut."
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = true

        guard panel.runModal() == .OK, let applicationURL = panel.url else {
            return
        }
        guard applicationURL.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: applicationURL),
              let bundleIdentifier = bundle.bundleIdentifier,
              !bundleIdentifier.isEmpty else {
            setFeedback("The selected item is not a valid macOS application.", isError: true)
            return
        }
        guard !configuration.shortcuts.contains(where: {
            $0.bundleIdentifier == bundleIdentifier && $0.windowTarget == nil
        }) else {
            setFeedback("That application already has a shortcut.", isError: true)
            return
        }

        let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? applicationURL.deletingPathExtension().lastPathComponent
        let baseID = slug(displayName)
        var identifier = baseID
        var suffix = 2
        let existingIDs = Set(configuration.shortcuts.map(\.id))
        while existingIDs.contains(identifier) {
            identifier = "\(baseID)-\(suffix)"
            suffix += 1
        }

        configuration.shortcuts.append(
            ShortcutDefinition(
                id: identifier,
                name: String(displayName.prefix(80)),
                bundleIdentifier: bundleIdentifier,
                key: "",
                modifiers: [],
                enabled: false,
                launchIfNeeded: true
            )
        )
        searchText = ""
        setFeedback("\(displayName) added. Record a shortcut, then enable it.")
    }

    func addWindow() {
        windowSetup = WindowSetupRequest(shortcutID: nil)
    }

    func chooseWindow(for id: String) {
        windowSetup = WindowSetupRequest(shortcutID: id)
    }

    func refreshWindowStatuses() {
        let shortcuts = configuration.shortcuts
        Task {
            let statuses = await WindowShortcutService.shared.statuses(for: shortcuts)
            guard shortcuts == configuration.shortcuts else { return }
            // Preserve action errors until re-selection or a successful action.
            for shortcut in shortcuts where shortcut.windowTarget != nil {
                if let issue = statuses[shortcut.id] { windowIssues[shortcut.id] = issue }
                else if windowIssues[shortcut.id] == WindowControlError.permission.localizedDescription {
                    windowIssues[shortcut.id] = nil
                }
            }
        }
    }

    func reportWindowResult(_ shortcut: ShortcutDefinition, result: WindowSwitchResult) {
        windowIssues[shortcut.id] = result.issue
    }

    func showWindowIssue(_ shortcut: ShortcutDefinition, result: WindowSwitchResult) {
        selectedSection = .shortcuts
        searchText = shortcut.name
        reportWindowResult(shortcut, result: result)
    }

    /// Commit the complete wizard draft together so Cancel never edits the list.
    /// Save uses the same conflict and validation rules as ordinary app shortcuts.
    func saveWindowShortcut(_ shortcut: ShortcutDefinition, replacing conflict: ShortcutConflict? = nil) throws {
        var updated = configuration
        var shortcut = shortcut
        if let conflict {
            try clearConfirmedOwners(conflict, for: shortcut, in: &updated)
            shortcut.enabled = true
        } else if shortcutConflict(for: shortcut) != nil {
            throw ReplacementError.confirmationRequired
        }
        updated.version = 2
        if let index = updated.shortcuts.firstIndex(where: { $0.id == shortcut.id }) {
            updated.shortcuts[index] = shortcut
        } else {
            updated.shortcuts.append(shortcut)
        }
        try store.save(updated)
        configuration = updated
        persistedConfiguration = updated
        windowIssues[shortcut.id] = nil
        selectedSection = .shortcuts
        searchText = ""
        onApply(updated)
        setFeedback("Window shortcut saved and ready to use.")
        windowSetup = nil
    }

    func removeShortcut(id: String) {
        configuration.shortcuts.removeAll { $0.id == id }
        setFeedback("Shortcut removed. Save to apply the change.")
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            setFeedback(
                launchAtLoginEnabled
                    ? "KeyChord will launch when you log in."
                    : "Launch at login is off."
            )
        } catch {
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            setFeedback(error.localizedDescription, isError: true)
        }
    }

    func revealConfiguration() {
        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
    }

    func updateRegistrationIssues(_ issues: [String: String]) {
        registrationIssues = issues
    }

    // MARK: - Statistics

    var statisticsAreAvailable: Bool {
        statistics != nil
    }

    /// Recomputed on demand rather than observed: the counters change on a
    /// background flush schedule, and a settings window that is not on screen
    /// has no reason to keep recalculating them.
    func refreshStatistics() {
        guard let statistics else {
            usageSummary = .empty
            return
        }
        usageSummary = statistics.summary(for: configuration.shortcuts)
    }

    func showStatistics() {
        selectedSection = .statistics
        refreshStatistics()
    }

    func resetStatistics() {
        statistics?.reset()
        refreshStatistics()
        setFeedback("Usage statistics cleared.")
    }

    func clearFeedback() {
        feedbackSequence += 1
        feedbackMessage = nil
        feedbackIsError = false
    }

    /// Sets the save-bar feedback message. Informational messages dismiss
    /// themselves after a few seconds; errors stay until the next action.
    private func setFeedback(_ message: String?, isError: Bool = false) {
        feedbackSequence += 1
        let sequence = feedbackSequence
        feedbackMessage = message
        feedbackIsError = isError
        guard message != nil, !isError else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.feedbackSequence == sequence else { return }
            self.clearFeedback()
        }
    }

    private func slug(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let transformed = value.lowercased().unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(String(scalar)) : "-"
        }
        let collapsed = String(transformed)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return String((collapsed.isEmpty ? "application" : collapsed).prefix(64))
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case shortcuts
    case statistics
    case general
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shortcuts: "Shortcuts"
        case .statistics: "Statistics"
        case .general: "General"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .shortcuts: "command.square"
        case .statistics: "chart.bar.xaxis"
        case .general: "gearshape"
        case .about: "info.circle"
        }
    }
}
