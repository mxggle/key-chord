import AppKit
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var configuration: SwitcherConfiguration
    @Published var searchText = ""
    @Published var selectedSection: SettingsSection? = .shortcuts
    /// The workflow open in the step editor, if any. Nil means the list.
    @Published var editingWorkflowID: String?
    @Published private(set) var feedbackMessage: String?
    @Published private(set) var feedbackIsError = false
    @Published private(set) var launchAtLoginEnabled: Bool
    @Published private(set) var registrationIssues: [String: String] = [:]
    @Published private(set) var usageSummary: UsageSummary = .empty

    private let store: ConfigurationStore
    private let statistics: UsageStatisticsStore?
    /// Backs the editor's preview and its Test button. Previewing never opens
    /// anything — `plan` resolves the steps without performing them.
    private let workflowRunner = WorkflowRunner(pasteboard: CachingPasteboard())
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

    /// The Shortcuts page lists apps and text actions. Workflows have a page of
    /// their own, and showing them in both lists only makes both lists longer.
    var filteredShortcuts: [ShortcutDefinition] {
        matching(appShortcuts)
    }

    var appShortcuts: [ShortcutDefinition] {
        configuration.shortcuts.filter { !$0.isWorkflow }
    }

    var workflows: [ShortcutDefinition] {
        configuration.shortcuts.filter(\.isWorkflow)
    }

    var filteredWorkflows: [ShortcutDefinition] {
        matching(workflows)
    }

    private func matching(_ shortcuts: [ShortcutDefinition]) -> [ShortcutDefinition] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return shortcuts }
        return shortcuts.filter { shortcut in
            shortcut.name.localizedCaseInsensitiveContains(query)
                || shortcut.bundleIdentifier.localizedCaseInsensitiveContains(query)
                || shortcut.displayShortcut.localizedCaseInsensitiveContains(query)
                || shortcut.subtitle.localizedCaseInsensitiveContains(query)
        }
    }

    struct ShortcutConflict: Identifiable, Equatable {
        let sourceID: String
        let sourceName: String
        let targetID: String
        let targetName: String
        let key: String
        let modifiers: [ShortcutModifier]

        var id: String {
            "\(sourceID):\(targetID):\(key):\(modifiers.map(\.rawValue).joined(separator: ","))"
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

    /// A binding that keeps working while the list moves underneath it.
    ///
    /// Rows are looked up by ID rather than by a captured index, so removing or
    /// reordering a shortcut while one of its controls is on screen writes to
    /// the right row — or to none at all — instead of whatever moved into that
    /// slot. `snapshot` is only ever read in the window between a removal and
    /// SwiftUI dropping the row.
    func binding(forShortcutID id: String) -> Binding<ShortcutDefinition>? {
        guard let index = configuration.shortcuts.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let snapshot = configuration.shortcuts[index]
        return Binding(
            get: { self.configuration.shortcuts.first { $0.id == id } ?? snapshot },
            set: { newValue in
                guard let index = self.configuration.shortcuts.firstIndex(where: {
                    $0.id == id
                }) else { return }
                self.configuration.shortcuts[index] = newValue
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

        if let source = configuration.shortcutUsing(
            key: key,
            modifiers: modifiers,
            excludingID: targetID
        ) {
            return ShortcutConflict(
                sourceID: source.id,
                sourceName: source.name,
                targetID: targetID,
                targetName: configuration.shortcuts[targetIndex].name,
                key: key,
                modifiers: modifiers
            )
        }

        configuration.shortcuts[targetIndex].key = key
        configuration.shortcuts[targetIndex].modifiers = modifiers
        return nil
    }

    func moveShortcut(_ conflict: ShortcutConflict) {
        guard let sourceIndex = configuration.shortcuts.firstIndex(where: {
            $0.id == conflict.sourceID
        }),
        let targetIndex = configuration.shortcuts.firstIndex(where: {
            $0.id == conflict.targetID
        }),
        configuration.shortcuts[sourceIndex].usesHotKey(
            key: conflict.key,
            modifiers: conflict.modifiers
        ) else {
            setFeedback(
                "The shortcut changed before it could be moved. Please record it again.",
                isError: true
            )
            return
        }

        configuration.shortcuts[sourceIndex].key = ""
        configuration.shortcuts[sourceIndex].modifiers = []
        configuration.shortcuts[sourceIndex].enabled = false
        configuration.shortcuts[targetIndex].key = conflict.key
        configuration.shortcuts[targetIndex].modifiers = conflict.modifiers
        configuration.shortcuts[targetIndex].enabled = true
        setFeedback(
            "\(conflict.displayShortcut) moved from \(conflict.sourceName) to \(conflict.targetName). Save to apply."
        )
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
        closeEditorIfWorkflowIsGone()
        setFeedback("Unsaved changes were discarded.")
    }

    /// Reverting or reloading can take away the workflow being edited. Falling
    /// back to the list is better than an editor bound to nothing.
    private func closeEditorIfWorkflowIsGone() {
        guard let editingWorkflowID else { return }
        if !configuration.shortcuts.contains(where: { $0.id == editingWorkflowID }) {
            self.editingWorkflowID = nil
        }
    }

    func replacePersistedConfiguration(_ newConfiguration: SwitcherConfiguration) {
        guard !isDirty else { return }
        configuration = newConfiguration
        persistedConfiguration = newConfiguration
        closeEditorIfWorkflowIsGone()
        refreshStatistics()
        setFeedback(nil)
    }

    func resetToDefaults() {
        configuration = ConfigurationStore.defaultConfiguration
        setFeedback("Defaults restored. Save to apply them.")
    }

    /// Runs the Choose-an-Application panel. Shared by the Add button and by a
    /// workflow's app step, so both name an app the same way.
    func chooseApplication(prompt: String, message: String) -> (identifier: String, name: String)? {
        let panel = NSOpenPanel()
        panel.title = "Choose an application"
        panel.prompt = prompt
        panel.message = message
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = true

        guard panel.runModal() == .OK, let applicationURL = panel.url else {
            return nil
        }
        guard applicationURL.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: applicationURL),
              let bundleIdentifier = bundle.bundleIdentifier,
              !bundleIdentifier.isEmpty else {
            setFeedback("The selected item is not a valid macOS application.", isError: true)
            return nil
        }
        let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? applicationURL.deletingPathExtension().lastPathComponent
        return (bundleIdentifier, displayName)
    }

    func addApplication() {
        guard let chosen = chooseApplication(
            prompt: "Add Application",
            message: "Select the application you want to activate with a shortcut."
        ) else {
            return
        }
        let bundleIdentifier = chosen.identifier
        guard !configuration.shortcuts.contains(where: {
            $0.bundleIdentifier == bundleIdentifier && !$0.isWorkflow
        }) else {
            setFeedback("That application already has a shortcut.", isError: true)
            return
        }

        let displayName = chosen.name
        let identifier = uniqueID(basedOn: displayName)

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

    // MARK: - Workflows

    /// Adds a workflow and opens it in the step editor. A preset is only a
    /// starting list of steps — nothing about it stays special afterwards.
    @discardableResult
    func addWorkflow(_ preset: WorkflowPreset = .blank) -> String {
        let identifier = uniqueID(basedOn: preset.id)
        configuration.shortcuts.append(preset.makeShortcut(id: identifier))
        searchText = ""
        selectedSection = .workflows
        editingWorkflowID = identifier
        setFeedback("\(preset.name) added. Record a shortcut, then enable it.")
        return identifier
    }

    func duplicateShortcut(id: String) {
        guard let index = configuration.shortcuts.firstIndex(where: { $0.id == id }) else {
            return
        }
        var copy = configuration.shortcuts[index]
        copy.id = uniqueID(basedOn: "\(copy.id)-copy")
        copy.name = String("\(copy.name) Copy".prefix(80))
        // A duplicate never inherits the chord: two shortcuts on one chord is
        // the one thing the validator refuses outright.
        copy.key = ""
        copy.modifiers = []
        copy.enabled = false
        if var workflow = copy.workflow {
            workflow.acceptsSelection = false
            copy.action = .workflow(workflow)
        }
        configuration.shortcuts.insert(copy, at: index + 1)
        if copy.isWorkflow {
            editingWorkflowID = copy.id
        }
        setFeedback("\(copy.name) added. Record a shortcut, then enable it.")
    }

    /// Rewrites a text action as the workflow that does the same thing, so the
    /// step editor can take over an action created before workflows existed.
    func convertToWorkflow(id: String) {
        guard let index = configuration.shortcuts.firstIndex(where: { $0.id == id }),
              let action = configuration.shortcuts[index].sendTextAction else { return }
        configuration.shortcuts[index].action = .workflow(action.asWorkflow())
        selectedSection = .workflows
        editingWorkflowID = id
        setFeedback(
            "\(configuration.shortcuts[index].name) is now a workflow. Save to apply."
        )
    }

    /// What the workflow would do right now, resolved by the runner itself so
    /// the preview cannot drift from the behaviour.
    func preview(_ shortcut: ShortcutDefinition) -> WorkflowReport? {
        guard let workflow = shortcut.workflow else { return nil }
        return workflowRunner.plan(workflow, for: shortcut)
    }

    /// Runs the workflow for real, exactly as pressing its chord would.
    func runNow(_ shortcut: ShortcutDefinition) {
        guard let workflow = shortcut.workflow else { return }
        setFeedback("Running \(shortcut.name)…")
        workflowRunner.run(workflow, for: shortcut) { [weak self] report in
            self?.setFeedback(
                report.stoppedReason.map { "Stopped — \($0)" } ?? "\(report.lines.count) steps ran.",
                isError: report.didStop
            )
        }
    }

    /// Only one shortcut can be reached from the Services menu, because macOS
    /// reads service entries from a static Info.plist. Choosing a new one has
    /// to clear the old one rather than add a second.
    func setAcceptsSelection(_ accepts: Bool, forShortcutID id: String) {
        for index in configuration.shortcuts.indices {
            let isTarget = configuration.shortcuts[index].id == id
            let current = configuration.shortcuts[index].acceptsSelection
            let newValue = isTarget ? accepts : (accepts ? false : current)
            guard current != newValue else { continue }
            switch configuration.shortcuts[index].action {
            case .switchApp:
                continue
            case .sendText(var action):
                action.acceptsSelection = newValue
                configuration.shortcuts[index].action = .sendText(action)
            case .workflow(var workflow):
                workflow.acceptsSelection = newValue
                configuration.shortcuts[index].action = .workflow(workflow)
            }
        }
        setFeedback(
            accepts
                ? "\"Send Selection to KeyChord\" now runs this one. Save to apply."
                : "This no longer accepts a selection. Save to apply."
        )
    }

    var selectionActionName: String? {
        configuration.shortcuts.first(where: \.acceptsSelection)?.name
    }

    private func uniqueID(basedOn base: String) -> String {
        let baseID = slug(base)
        var identifier = baseID
        var suffix = 2
        let existingIDs = Set(configuration.shortcuts.map(\.id))
        while existingIDs.contains(identifier) {
            identifier = "\(baseID)-\(suffix)"
            suffix += 1
        }
        return identifier
    }

    func removeShortcut(id: String) {
        configuration.shortcuts.removeAll { $0.id == id }
        if editingWorkflowID == id {
            editingWorkflowID = nil
        }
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
    case workflows
    case statistics
    case general
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shortcuts: "Shortcuts"
        case .workflows: "Workflows"
        case .statistics: "Statistics"
        case .general: "General"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .shortcuts: "command.square"
        case .workflows: "wand.and.stars"
        case .statistics: "chart.bar.xaxis"
        case .general: "gearshape"
        case .about: "info.circle"
        }
    }
}
