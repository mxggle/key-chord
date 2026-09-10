import AppKit
import SwiftUI

/// The Workflows page: the list, and the step editor for one workflow.
///
/// A workflow is an ordinary shortcut with a list of steps, so everything on
/// this page — the chord recorder, the enabled switch, the conflict handling —
/// is the same machinery the Shortcuts page uses. What is new is the editor,
/// and the preview underneath it, which is produced by the runner rather than
/// by a second description of what the runner does.
struct WorkflowsPane: View {
    @ObservedObject var viewModel: SettingsViewModel
    /// Recording a chord goes back through the view model so a chord already
    /// used by another shortcut raises the same conflict alert as anywhere else.
    let onShortcutChange: (String, String, [ShortcutModifier]) -> Void

    private let contentMaxWidth: CGFloat = 760

    var body: some View {
        if let identifier = viewModel.editingWorkflowID,
           let shortcut = viewModel.binding(forShortcutID: identifier),
           shortcut.wrappedValue.isWorkflow {
            WorkflowEditor(
                viewModel: viewModel,
                shortcut: shortcut,
                onShortcutChange: { key, modifiers in
                    onShortcutChange(identifier, key, modifiers)
                }
            )
        } else {
            list
        }
    }

    // MARK: - List

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                WorkflowPageHeader(
                    title: "Workflows",
                    subtitle: "Chain a few steps behind one chord: take some text, "
                        + "reshape it, and send it somewhere."
                )

                if viewModel.workflows.isEmpty {
                    emptyState
                } else if viewModel.filteredWorkflows.isEmpty {
                    ContentUnavailableView(
                        "No Results",
                        systemImage: "magnifyingglass",
                        description: Text("No workflows match your search.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    listSection
                }

                if !viewModel.workflows.isEmpty {
                    convertibleActions
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .searchable(
            text: $viewModel.searchText,
            placement: .toolbar,
            prompt: "Search workflows"
        )
        .toolbar { addToolbar }
    }

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Your Workflows")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(viewModel.workflows.filter(\.enabled).count) active")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            VStack(spacing: 0) {
                ForEach(viewModel.filteredWorkflows) { workflow in
                    if let binding = viewModel.binding(forShortcutID: workflow.id) {
                        WorkflowRow(
                            shortcut: binding,
                            issue: viewModel.registrationIssues[workflow.id],
                            onShortcutChange: { key, modifiers in
                                onShortcutChange(workflow.id, key, modifiers)
                            },
                            onEdit: { viewModel.editingWorkflowID = workflow.id },
                            onDuplicate: { viewModel.duplicateShortcut(id: workflow.id) },
                            onAcceptsSelectionChange: { accepts in
                                viewModel.setAcceptsSelection(accepts, forShortcutID: workflow.id)
                            },
                            onRemove: { viewModel.removeShortcut(id: workflow.id) }
                        )
                        if workflow.id != viewModel.filteredWorkflows.last?.id {
                            Divider().padding(.leading, 64)
                        }
                    }
                }
            }
            .workflowCard()
            .animation(.smooth, value: viewModel.filteredWorkflows)
        }
    }

    /// Text actions predate workflows. Rather than keep two editors alive, the
    /// page offers to rewrite one as the workflow that does the same thing.
    @ViewBuilder
    private var convertibleActions: some View {
        let actions = viewModel.configuration.shortcuts.filter(\.isTextAction)
        if !actions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Text Actions")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)
                VStack(spacing: 0) {
                    ForEach(actions) { action in
                        HStack(spacing: 12) {
                            Image(systemName: "text.bubble")
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.name)
                                    .font(.system(size: 13, weight: .semibold))
                                Text(action.subtitle)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 12)
                            Button("Convert to Workflow") {
                                viewModel.convertToWorkflow(id: action.id)
                            }
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        if action.id != actions.last?.id {
                            Divider().padding(.leading, 48)
                        }
                    }
                }
                .workflowCard()
                Text("Converting turns an action into steps you can edit. It keeps working either way.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 2)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text("No Workflows Yet")
                .font(.title3.weight(.semibold))
            Text("A workflow is a short list of steps behind one chord — read the "
                + "clipboard, wrap it in a prompt, open it somewhere.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button {
                    viewModel.addWorkflow()
                } label: {
                    Label("New Workflow", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Menu {
                    ForEach(WorkflowPreset.all) { preset in
                        Button {
                            viewModel.addWorkflow(preset)
                        } label: {
                            Label(preset.name, systemImage: preset.symbol)
                        }
                        .help(preset.summary)
                    }
                } label: {
                    Label("Start From a Preset", systemImage: "sparkles")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.large)
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    @ToolbarContentBuilder
    private var addToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Blank Workflow") {
                    viewModel.addWorkflow()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Section("Start From") {
                    ForEach(WorkflowPreset.all) { preset in
                        Button {
                            viewModel.addWorkflow(preset)
                        } label: {
                            Label(preset.name, systemImage: preset.symbol)
                        }
                        .help(preset.summary)
                    }
                }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .menuIndicator(.hidden)
            .help("Add a workflow")
        }
    }
}

// MARK: - List row

private struct WorkflowRow: View {
    @Binding var shortcut: ShortcutDefinition
    var issue: String?
    let onShortcutChange: (String, [ShortcutModifier]) -> Void
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onAcceptsSelectionChange: (Bool) -> Void
    let onRemove: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            icon

            VStack(alignment: .leading, spacing: 2) {
                Text(shortcut.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if shortcut.acceptsSelection {
                        Image(systemName: "text.cursor")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .help("Also available as \"Send Selection to KeyChord\" in the Services menu")
                    }
                    Text(shortcut.subtitle)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .opacity(shortcut.enabled ? 1 : 0.55)

            Spacer(minLength: 16)

            if let issue {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(issue)
                    .accessibilityLabel("Shortcut registration problem")
            }

            Text("\(shortcut.workflow?.steps.count ?? 0)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .help("\(shortcut.workflow?.steps.count ?? 0) steps")

            ShortcutRecorder(
                key: $shortcut.key,
                modifiers: $shortcut.modifiers,
                onShortcutChange: onShortcutChange
            )
            .frame(width: 132, height: 26)

            Toggle("", isOn: $shortcut.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(shortcut.key.isEmpty || shortcut.modifiers.isEmpty)
                .help(
                    shortcut.key.isEmpty
                        ? "Record a chord before enabling this workflow."
                        : "Enable workflow"
                )
                .accessibilityLabel("Enable \(shortcut.name)")

            Menu {
                rowActions
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More actions")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(isHovering ? 0.04 : 0))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onEdit)
        .contextMenu { rowActions }
    }

    @ViewBuilder
    private var rowActions: some View {
        Button("Edit Steps…", action: onEdit)
        Button("Duplicate", action: onDuplicate)
        Divider()
        Toggle(
            "Accept selection from Services menu",
            isOn: Binding(
                get: { shortcut.acceptsSelection },
                set: { onAcceptsSelectionChange($0) }
            )
        )
        Divider()
        Button("Remove Workflow", role: .destructive, action: onRemove)
    }

    private var icon: some View {
        Group {
            if !shortcut.iconBundleIdentifier.isEmpty {
                AppIconView(bundleIdentifier: shortcut.iconBundleIdentifier)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .padding(1)
                    }
            } else {
                Image(systemName: "wand.and.stars")
                    .resizable()
                    .scaledToFit()
                    .padding(8)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: 38, height: 38)
        .saturation(shortcut.enabled ? 1 : 0.35)
        .opacity(shortcut.enabled ? 1 : 0.65)
        .accessibilityHidden(true)
    }
}

// MARK: - Editor

private struct WorkflowEditor: View {
    @ObservedObject var viewModel: SettingsViewModel
    @Binding var shortcut: ShortcutDefinition
    let onShortcutChange: (String, [ShortcutModifier]) -> Void

    private let contentMaxWidth: CGFloat = 760

    private var workflow: Binding<Workflow> {
        Binding(
            get: { shortcut.workflow ?? Workflow(steps: []) },
            set: { shortcut.action = .workflow($0) }
        )
    }

    private var validationMessage: String? {
        do {
            try ConfigurationValidator.validate(workflow.wrappedValue, named: shortcut.name)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                identity
                steps
                preview
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.runNow(shortcut)
                } label: {
                    Label("Test", systemImage: "play.fill")
                }
                .disabled(validationMessage != nil)
                .help("Run this workflow now, exactly as its chord would")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                viewModel.editingWorkflowID = nil
            } label: {
                Label("All Workflows", systemImage: "chevron.left")
                    .font(.callout)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)

            WorkflowPageHeader(
                title: shortcut.name.isEmpty ? "Workflow" : shortcut.name,
                subtitle: workflow.wrappedValue.summary
            )

            if let validationMessage {
                Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var identity: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Name")
                    .font(.system(size: 13))
                    .frame(width: 64, alignment: .leading)
                TextField("Workflow name", text: $shortcut.name)
                    .textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            HStack(spacing: 12) {
                Text("Chord")
                    .font(.system(size: 13))
                    .frame(width: 64, alignment: .leading)
                ShortcutRecorder(
                    key: $shortcut.key,
                    modifiers: $shortcut.modifiers,
                    onShortcutChange: onShortcutChange
                )
                .frame(width: 150, height: 26)
                Toggle("Enabled", isOn: $shortcut.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(shortcut.key.isEmpty || shortcut.modifiers.isEmpty)
                Spacer()
                Toggle(
                    "Services menu",
                    isOn: Binding(
                        get: { shortcut.acceptsSelection },
                        set: { viewModel.setAcceptsSelection($0, forShortcutID: shortcut.id) }
                    )
                )
                .toggleStyle(.checkbox)
                .help(
                    "Send the frontmost app's selection here from Services. "
                        + "Only one shortcut can hold this."
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .workflowCard()
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Steps")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Each step passes its text to the next one.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 2)

            VStack(spacing: 10) {
                ForEach(Array(workflow.wrappedValue.steps.enumerated()), id: \.offset) { index, step in
                    WorkflowStepCard(
                        index: index,
                        total: workflow.wrappedValue.steps.count,
                        step: binding(for: index, fallback: step),
                        chooseApplication: {
                            viewModel.chooseApplication(
                                prompt: "Use Application",
                                message: "Select the application this step switches to."
                            )?.identifier
                        },
                        move: { offset in move(index, by: offset) },
                        duplicate: { duplicate(index) },
                        remove: { remove(index) }
                    )
                }
            }

            addStepMenu
                .padding(.top, 2)
        }
    }

    private var addStepMenu: some View {
        Menu {
            ForEach(WorkflowStep.Kind.allCases) { kind in
                Button {
                    workflow.wrappedValue.steps.append(.make(kind))
                } label: {
                    Label(kind.title, systemImage: kind.symbol)
                }
                .help(kind.summary)
            }
        } label: {
            Label("Add Step", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(workflow.wrappedValue.steps.count >= WorkflowLimits.maximumSteps)
        .help(
            workflow.wrappedValue.steps.count >= WorkflowLimits.maximumSteps
                ? "A workflow can have at most \(WorkflowLimits.maximumSteps) steps."
                : "Add a step to the end"
        )
    }

    @ViewBuilder
    private var preview: some View {
        let report = viewModel.preview(shortcut)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("What Happens")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Resolved against your clipboard right now")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 0) {
                if let report, !report.lines.isEmpty {
                    ForEach(Array(report.lines.enumerated()), id: \.offset) { index, line in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(index + 1)")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 16, alignment: .trailing)
                            Text(line)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(
                                    report.didStop && index == report.lines.count - 1
                                        ? Color.orange
                                        : .primary
                                )
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        if index != report.lines.count - 1 {
                            Divider().padding(.leading, 38)
                        }
                    }
                } else {
                    Text("Add a step to see what this workflow will do.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(14)
                }
            }
            .workflowCard()
        }
    }

    /// Steps are addressed by position, so a card that is still on screen after
    /// its step was removed reads the snapshot it was drawn with rather than
    /// indexing past the end of the list.
    private func binding(for index: Int, fallback: WorkflowStep) -> Binding<WorkflowStep> {
        Binding(
            get: {
                let steps = workflow.wrappedValue.steps
                return steps.indices.contains(index) ? steps[index] : fallback
            },
            set: { newValue in
                guard workflow.wrappedValue.steps.indices.contains(index) else { return }
                workflow.wrappedValue.steps[index] = newValue
            }
        )
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard workflow.wrappedValue.steps.indices.contains(index),
              workflow.wrappedValue.steps.indices.contains(target) else { return }
        workflow.wrappedValue.steps.swapAt(index, target)
    }

    private func duplicate(_ index: Int) {
        guard workflow.wrappedValue.steps.indices.contains(index),
              workflow.wrappedValue.steps.count < WorkflowLimits.maximumSteps else { return }
        workflow.wrappedValue.steps.insert(
            workflow.wrappedValue.steps[index],
            at: index + 1
        )
    }

    private func remove(_ index: Int) {
        guard workflow.wrappedValue.steps.indices.contains(index) else { return }
        workflow.wrappedValue.steps.remove(at: index)
    }
}

// MARK: - Step card

private struct WorkflowStepCard: View {
    let index: Int
    let total: Int
    @Binding var step: WorkflowStep
    let chooseApplication: () -> String?
    let move: (Int) -> Void
    let duplicate: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("\(index + 1)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.06), in: Circle())
                Image(systemName: step.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(
                        Color.accentColor.gradient,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                Text(step.kind.title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    move(-1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help("Move up")
                Button {
                    move(1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(index == total - 1)
                .help("Move down")
                Menu {
                    Button("Duplicate", action: duplicate)
                    Divider()
                    Button("Remove Step", role: .destructive, action: remove)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .symbolRenderingMode(.hierarchical)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            editor
        }
        .padding(14)
        .workflowCard()
    }

    @ViewBuilder
    private var editor: some View {
        switch step {
        case .clipboard(let required):
            Toggle(
                "Stop if the clipboard is empty",
                isOn: Binding(
                    get: { required },
                    set: { step = .clipboard(required: $0) }
                )
            )
            .toggleStyle(.checkbox)
            caption("Whatever you last copied becomes the workflow's text.")

        case .ask(let prompt, let prefill):
            TextField(
                "Question",
                text: Binding(
                    get: { prompt },
                    set: { step = .ask(prompt: $0, prefill: prefill) }
                )
            )
            .textFieldStyle(.roundedBorder)
            Toggle(
                "Start from the text so far",
                isOn: Binding(
                    get: { prefill },
                    set: { step = .ask(prompt: prompt, prefill: $0) }
                )
            )
            .toggleStyle(.checkbox)
            caption("KeyChord asks in its own panel — no permission needed.")

        case .template(let text):
            TextEditor(
                text: Binding(
                    get: { text },
                    set: { step = .template($0) }
                )
            )
            .font(.system(size: 12, design: .monospaced))
            .scrollContentBackground(.hidden)
            .frame(minHeight: 84)
            .padding(6)
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }
            caption("\(ActionTemplate.placeholder) is replaced with the text so far.")

        case .transform(let transform):
            Picker(
                "",
                selection: Binding(
                    get: { transform.kind },
                    set: { step = .transform(.make($0)) }
                )
            ) {
                ForEach(TextTransform.Kind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .labelsHidden()
            .fixedSize()

            switch transform {
            case .replace(let find, let replacement):
                HStack(spacing: 8) {
                    TextField(
                        "Find",
                        text: Binding(
                            get: { find },
                            set: { step = .transform(.replace(find: $0, replacement: replacement)) }
                        )
                    )
                    Image(systemName: "arrow.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    TextField(
                        "Replace with",
                        text: Binding(
                            get: { replacement },
                            set: { step = .transform(.replace(find: find, replacement: $0)) }
                        )
                    )
                }
                .textFieldStyle(.roundedBorder)
                caption("Plain text, every occurrence. No patterns.")
            case .truncate(let limit):
                HStack(spacing: 8) {
                    Text("Keep at most")
                    TextField(
                        "",
                        value: Binding(
                            get: { limit },
                            set: { step = .transform(.truncate(limit: max(1, $0))) }
                        ),
                        format: .number
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                    Text("characters")
                }
                .font(.system(size: 12))
                caption("A cut is marked with an ellipsis, so a clipped text looks clipped.")
            default:
                EmptyView()
            }

        case .copy:
            caption("Leaves the text on the clipboard, ready for you to paste.")

        case .openURL(let template, let maximumLength, let whenTooLong):
            TextField(
                "https://example.com/?q=\(ActionTemplate.placeholder)",
                text: Binding(
                    get: { template },
                    set: { step = .openURL(template: $0, maximumLength: maximumLength, whenTooLong: whenTooLong) }
                )
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))

            HStack(spacing: 8) {
                Text("If the text is over")
                TextField(
                    "",
                    value: Binding(
                        get: { maximumLength },
                        set: { step = .openURL(template: template, maximumLength: max(1, $0), whenTooLong: whenTooLong) }
                    ),
                    format: .number
                )
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
                Text("characters:")
                Picker(
                    "",
                    selection: Binding(
                        get: { whenTooLong },
                        set: { step = .openURL(template: template, maximumLength: maximumLength, whenTooLong: $0) }
                    )
                ) {
                    ForEach(OverflowPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .font(.system(size: 12))

            schemeCaption(for: template)

        case .app(let bundleIdentifier, let mode):
            HStack(spacing: 10) {
                if bundleIdentifier.isEmpty {
                    Image(systemName: "app.dashed")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 24, height: 24)
                        .foregroundStyle(.tertiary)
                } else {
                    AppIconView(bundleIdentifier: bundleIdentifier)
                        .frame(width: 24, height: 24)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(
                        bundleIdentifier.isEmpty
                            ? "No application chosen"
                            : WorkflowStep.appName(for: bundleIdentifier)
                    )
                    .font(.system(size: 13, weight: .medium))
                    if !bundleIdentifier.isEmpty {
                        Text(bundleIdentifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                Button("Choose…") {
                    if let identifier = chooseApplication() {
                        step = .app(bundleIdentifier: identifier, mode: mode)
                    }
                }
                .controlSize(.small)
            }
            Picker(
                "",
                selection: Binding(
                    get: { mode },
                    set: { step = .app(bundleIdentifier: bundleIdentifier, mode: $0) }
                )
            ) {
                ForEach(AppStepMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .fixedSize()

        case .delay(let milliseconds):
            HStack(spacing: 10) {
                Stepper(
                    value: Binding(
                        get: { milliseconds },
                        set: { step = .delay(milliseconds: $0) }
                    ),
                    in: 0...WorkflowLimits.maximumDelayMilliseconds,
                    step: 50
                ) {
                    Text("\(milliseconds) ms")
                        .font(.system(size: 13).monospacedDigit())
                }
                .fixedSize()
            }
            caption("Useful right after switching apps, before anything else runs.")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// URLs are the one thing a workflow can do that acts on someone else's
    /// intent, so the editor says up front whether this one will be opened.
    @ViewBuilder
    private func schemeCaption(for template: String) -> some View {
        let scheme = ActionTemplate.renderURL(template, text: "keychord")?.scheme?.lowercased()
        if let scheme, ActionDestination.allowedSchemes.contains(scheme) {
            caption("Opens with \(scheme):// — \(ActionTemplate.placeholder) is percent-encoded for you.")
        } else {
            Label(
                "KeyChord only opens: "
                    + ActionDestination.allowedSchemes.sorted().joined(separator: ", "),
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Shared bits

private struct WorkflowPageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension View {
    /// The bordered container used by every group on this page, matching the
    /// one the other settings pages draw.
    func workflowCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return clipShape(shape)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay {
                shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
            }
    }
}
