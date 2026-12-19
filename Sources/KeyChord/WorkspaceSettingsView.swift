import AppKit
import SwiftUI

extension SettingsView {
    var workspacesPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                pageHeader(
                    title: "Workspaces",
                    subtitle: "One chord brings back a whole setup: its apps, their window layout, and nothing else on screen."
                )

                if !WindowShortcutService.shared.isTrusted {
                    settingsGroup("Window layouts") {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 20))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Switching apps works without any permission. Saving and restoring window positions needs Accessibility, which KeyChord asks for only when you save a layout.")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button("Allow Accessibility…", action: viewModel.requestAccessibility)
                                    .buttonStyle(.link)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if viewModel.configuration.workspaces.isEmpty {
                    emptyWorkspacesState
                } else {
                    workspaceList
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { saveBar }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: viewModel.addWorkspaceFromCurrentDesktop) {
                    Label("New Workspace", systemImage: "plus")
                }
                .keyboardShortcut("n")
                .help("New workspace from the apps on screen (⌘N)")
            }
        }
    }

    private var workspaceList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your Workspaces")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            VStack(spacing: 0) {
                ForEach(viewModel.configuration.workspaces) { workspace in
                    if let binding = viewModel.binding(forWorkspaceID: workspace.id) {
                        WorkspaceRow(
                            workspace: binding,
                            issue: viewModel.registrationIssues[workspace.id] ?? viewModel.workspaceIssues[workspace.id],
                            hasCurrentLayout: viewModel.hasLayoutForCurrentDisplays(workspace),
                            isCapturing: viewModel.capturingWorkspaceID == workspace.id,
                            onShortcutChange: { key, modifiers in
                                viewModel.assignWorkspaceChord(to: workspace.id, key: key, modifiers: modifiers)
                            },
                            onCapture: { viewModel.captureLayout(for: workspace.id) },
                            onEditApplications: {
                                viewModel.editingWorkspaceApplications = .init(workspaceID: workspace.id)
                            },
                            onClearLayouts: { viewModel.clearLayouts(for: workspace.id) },
                            onRemove: { viewModel.removeWorkspace(id: workspace.id) }
                        )
                        if workspace.id != viewModel.configuration.workspaces.last?.id {
                            Divider().padding(.leading, 76)
                        }
                    }
                }
            }
            .clipShape(containerShape)
            .background(Color(nsColor: .controlBackgroundColor), in: containerShape)
            .overlay {
                containerShape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
            }
            .animation(.smooth, value: viewModel.configuration.workspaces)

            Text("The first app in a workspace comes to the front. Layouts are kept separately for each display setup.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 2)
        }
    }

    private var emptyWorkspacesState: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.3.group")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text("No Workspaces Yet")
                .font(.title3.weight(.semibold))
            Text("Arrange the apps you use for one kind of work, then capture them as a workspace.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: viewModel.addWorkspaceFromCurrentDesktop) {
                Label("New Workspace from Current Desktop", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }
}

private struct WorkspaceRow: View {
    @Binding var workspace: WorkspaceDefinition
    var issue: String?
    var hasCurrentLayout: Bool
    var isCapturing: Bool
    let onShortcutChange: (String, [ShortcutModifier]) -> Void
    let onCapture: () -> Void
    let onEditApplications: () -> Void
    let onClearLayouts: () -> Void
    let onRemove: () -> Void

    @State private var isHovering = false
    @State private var isRenaming = false
    @State private var draftName = ""

    var body: some View {
        HStack(spacing: 12) {
            WorkspaceIconStack(applications: workspace.applications)
                .opacity(workspace.enabled ? 1 : 0.6)

            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let issue {
                    Text(issue).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    if isCapturing {
                        ProgressView().controlSize(.mini)
                        Text("Reading windows…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button(hasCurrentLayout ? "Update Layout" : "Save Layout", action: onCapture)
                            .buttonStyle(.link).font(.caption)
                            .help("Remember where this workspace's windows are on the current displays")
                    }
                    Button("Edit Apps…", action: onEditApplications)
                        .buttonStyle(.link).font(.caption)
                }
            }

            Spacer(minLength: 16)

            if let issue {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(issue)
                    .accessibilityLabel(issue)
            }

            ShortcutRecorder(
                key: $workspace.key,
                modifiers: $workspace.modifiers,
                onShortcutChange: onShortcutChange
            )
            .frame(width: 132, height: 26)

            Toggle("", isOn: $workspace.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(workspace.key.isEmpty || workspace.modifiers.isEmpty)
                .help(workspace.key.isEmpty ? "Record a shortcut before enabling it." : "Enable workspace shortcut")
                .accessibilityLabel("Enable shortcut for \(workspace.name)")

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
            .accessibilityLabel("More actions for \(workspace.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(isHovering ? 0.04 : 0))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu { rowActions }
        .alert("Rename Workspace", isPresented: $isRenaming) {
            TextField("Workspace name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Rename", action: commitRename)
                .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var summary: String {
        let apps = workspace.applications.count == 1 ? "1 app" : "\(workspace.applications.count) apps"
        let layout: String
        if hasCurrentLayout {
            layout = "layout saved for these displays"
        } else if workspace.layouts.isEmpty {
            layout = "no saved layout"
        } else {
            layout = "no layout for these displays yet"
        }
        return "\(apps) · \(layout)"
    }

    @ViewBuilder
    private var rowActions: some View {
        Button("Rename…") {
            draftName = workspace.name
            isRenaming = true
        }
        Button("Edit Apps…", action: onEditApplications)
        Button(hasCurrentLayout ? "Update Layout" : "Save Layout", action: onCapture)
            .disabled(isCapturing)
        Divider()
        Toggle("Hide other apps", isOn: $workspace.hideOtherApplications)
        Button("Forget Saved Layouts", action: onClearLayouts)
            .disabled(workspace.layouts.isEmpty)
        Divider()
        Button("Remove Workspace", role: .destructive, action: onRemove)
    }

    private func commitRename() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        workspace.name = String(trimmed.prefix(80))
    }
}

private struct WorkspaceIconStack: View {
    let applications: [String]

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(Array(applications.prefix(3).enumerated()), id: \.offset) { index, bundleIdentifier in
                WorkspaceAppIcon(bundleIdentifier: bundleIdentifier, size: 30)
                    .offset(x: CGFloat(index) * 9)
                    .zIndex(Double(3 - index))
            }
        }
        .frame(width: 50, height: 38, alignment: .leading)
        .accessibilityHidden(true)
    }
}

private struct WorkspaceAppIcon: View {
    let bundleIdentifier: String
    var size: CGFloat

    var body: some View {
        Group {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "app.dashed")
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.18)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Edits a workspace's app list as a draft; nothing changes until Done.
struct WorkspaceApplicationsSheet: View {
    @ObservedObject var viewModel: SettingsViewModel
    let workspaceID: String
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [String] = []
    @State private var candidates: [String] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Apps in “\(workspaceName)”")
                .font(.title3.weight(.semibold))
            Text("Checked apps open with this workspace. The one marked Front comes to the front.")
                .font(.callout)
                .foregroundStyle(.secondary)

            List {
                ForEach(candidates, id: \.self) { bundleIdentifier in
                    HStack(spacing: 10) {
                        Toggle("", isOn: membership(bundleIdentifier))
                            .labelsHidden()
                        WorkspaceAppIcon(bundleIdentifier: bundleIdentifier, size: 22)
                        Text(displayName(bundleIdentifier))
                        Spacer()
                        if selected.first == bundleIdentifier {
                            Text("Front").font(.caption).foregroundStyle(.secondary)
                        } else if selected.contains(bundleIdentifier) {
                            Button("Make First") { makeFirst(bundleIdentifier) }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                }
            }
            .frame(minHeight: 260)

            HStack {
                Button("Add Other App…", action: addOtherApplication)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    viewModel.setWorkspaceApplications(selected, for: workspaceID)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear(perform: load)
    }

    private var workspaceName: String {
        viewModel.configuration.workspaces.first { $0.id == workspaceID }?.name ?? "Workspace"
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        selected = viewModel.configuration.workspaces.first { $0.id == workspaceID }?.applications ?? []
        var list = selected
        for bundleIdentifier in WorkspaceSwitcher.visibleApplications() + viewModel.configuration.shortcuts.map(\.bundleIdentifier)
        where !list.contains(bundleIdentifier) {
            list.append(bundleIdentifier)
        }
        candidates = list
    }

    private func membership(_ bundleIdentifier: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(bundleIdentifier) },
            set: { isOn in
                if isOn {
                    guard !selected.contains(bundleIdentifier),
                          selected.count < ConfigurationValidator.maximumWorkspaceApplications else { return }
                    selected.append(bundleIdentifier)
                } else {
                    selected.removeAll { $0 == bundleIdentifier }
                }
            }
        )
    }

    private func makeFirst(_ bundleIdentifier: String) {
        selected.removeAll { $0 == bundleIdentifier }
        selected.insert(bundleIdentifier, at: 0)
    }

    private func displayName(_ bundleIdentifier: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return bundleIdentifier
        }
        return FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")
    }

    private func addOtherApplication() {
        let panel = NSOpenPanel()
        panel.title = "Choose an application"
        panel.prompt = "Add to Workspace"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleIdentifier = Bundle(url: url)?.bundleIdentifier, !bundleIdentifier.isEmpty else { return }
        if !candidates.contains(bundleIdentifier) { candidates.append(bundleIdentifier) }
        membership(bundleIdentifier).wrappedValue = true
    }
}
