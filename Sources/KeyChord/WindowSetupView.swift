import AppKit
import SwiftUI

struct WindowSetupRequest: Identifiable {
    let id = UUID()
    let shortcutID: String?
}

/// A sheet owns the entire draft: selection, naming, chord and optional matching.
/// Closing it never leaves a half-configured shortcut in the user's list.
struct WindowSetupView: View {
    @ObservedObject var viewModel: SettingsViewModel
    let request: WindowSetupRequest
    @Environment(\.dismiss) private var dismiss
    @State private var trusted = WindowShortcutService.shared.isTrusted
    @State private var applications: [WindowApplication] = []
    @State private var bundleIdentifier = ""
    @State private var candidates: [WindowCandidate] = []
    @State private var selection: UUID?
    @State private var name = ""
    @State private var key = ""
    @State private var modifiers: [ShortcutModifier] = []
    @State private var minimizeWhenFocused = true
    @State private var reconnectByTitle = false
    @State private var isLoading = false
    @State private var isPreviewing = false
    @State private var issue: String?
    private struct Replacement {
        let draft: ShortcutDefinition
        let conflict: SettingsViewModel.ShortcutConflict
    }
    @State private var replacement: Replacement?
    @State private var loadID = UUID()
    @State private var newShortcutID = "window-" + UUID().uuidString.lowercased()

    private var existing: ShortcutDefinition? {
        viewModel.configuration.shortcuts.first { $0.id == request.shortcutID }
    }
    private var selectedWindow: WindowCandidate? { candidates.first { $0.id == selection } }
    private var selectedApp: WindowApplication? { applications.first { $0.id == bundleIdentifier } }
    private var conflict: SettingsViewModel.ShortcutConflict? {
        guard let shortcut = draft() else { return nil }
        return viewModel.shortcutConflict(for: shortcut)
    }
    private var canSave: Bool {
        trusted && selectedWindow != nil && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !key.isEmpty && !modifiers.isEmpty && !isLoading && !isPreviewing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "macwindow.badge.plus")
                    .font(.system(size: 28)).foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(existing == nil ? "Add Window Shortcut" : "Choose a Window")
                        .font(.title2.weight(.semibold))
                    Text("One shortcut for one window. Other windows stay open.")
                        .foregroundStyle(.secondary)
                }
            }
            if trusted { windowForm } else { permissionExplanation }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if trusted {
                    Button(conflict != nil ? "Replace Shortcut…" : (viewModel.isDirty ? "Save All Changes" : "Save Shortcut"), action: save)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                }
            }
        }
        .padding(24)
        .frame(width: 580)
        .alert("Replace Shortcut?", isPresented: Binding(
            get: { replacement != nil },
            set: { if !$0 { replacement = nil } }
        ), presenting: replacement) { pending in
            Button("Cancel", role: .cancel) {}
            Button("Replace and Save", role: .destructive) {
                do { try viewModel.saveWindowShortcut(pending.draft, replacing: pending.conflict) }
                catch { issue = error.localizedDescription }
                replacement = nil
            }
        } message: { pending in
            let conflict = pending.conflict
            Text("\(conflict.displayShortcut) is assigned to \(conflict.sourceName). Assign it to “\(conflict.targetName)” instead? The previous assignments will be cleared."
                 + (viewModel.isDirty ? " Your other pending changes will also be saved." : ""))
        }
        .task { initialize() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checkPermission()
        }
        .onChange(of: bundleIdentifier) { _, _ in refreshWindows() }
        .onChange(of: selection) { _, _ in
            if existing == nil, let selectedWindow {
                name = String(selectedWindow.displayTitle.prefix(80))
            }
            if selectedWindow?.title.isEmpty != false { reconnectByTitle = false }
            issue = nil
        }
        .onDisappear { loadID = UUID() }
    }

    private var permissionExplanation: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Allow window control").font(.headline)
            Text("macOS requires Accessibility access to list, focus, and minimize windows in other apps. KeyChord only uses it when you set up or use a window shortcut.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Application shortcuts continue to work without this access. No Screen Recording or Input Monitoring is needed.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Allow Accessibility…") { WindowShortcutService.shared.requestAccess() }
                    .buttonStyle(.borderedProminent)
                Button("Open System Settings") { WindowShortcutService.shared.openAccessSettings() }
            }
            Text("Enable KeyChord in Privacy & Security → Accessibility, then return here.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Check Again", action: checkPermission)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var windowForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("1. Choose an open window").font(.headline)
                Spacer()
                Button(action: refreshApplicationsAndWindows) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }.disabled(isLoading)
            }
            Picker("Application", selection: $bundleIdentifier) {
                Text("Choose an application…").tag("")
                ForEach(applications) { app in Text(app.name).tag(app.id) }
            }
            if isLoading {
                HStack { ProgressView().controlSize(.small); Text("Looking for windows…") }
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else if candidates.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "macwindow").font(.title).foregroundStyle(.secondary)
                    Text(bundleIdentifier.isEmpty ? "Choose an application above" : "No accessible windows found")
                    Text("Open the window you want to use, then refresh.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 150)
            } else {
                List(candidates, selection: $selection) { candidate in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(candidate.displayTitle).lineLimit(1).help(candidate.displayTitle)
                        Text(candidate.detail).font(.caption).foregroundStyle(.secondary)
                    }.tag(candidate.id).padding(.vertical, 3)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(height: 150)
                .accessibilityLabel("Open windows")
            }
            HStack {
                Text("Select a window, then give its shortcut a memorable name.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Show Window", action: preview)
                    .disabled(selectedWindow == nil || isPreviewing || isLoading)
                    .help("Bring the selected window forward to identify it. Return to KeyChord to finish.")
            }
            Divider()
            Text("2. Set its shortcut").font(.headline)
            HStack(spacing: 12) {
                TextField("Shortcut name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Shortcut name")
                    .onChange(of: name) { _, value in name = String(value.prefix(80)) }
                ShortcutRecorder(key: $key, modifiers: $modifiers)
                    .frame(width: 148, height: 28)
            }
            if let conflict {
                Label("Used by \(conflict.sourceName). Choose Replace Shortcut to reassign it, or record a different combination.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            } else {
                Text("Click Record Shortcut and press your key combination. Escape cancels recording.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Press again to minimize this window", isOn: $minimizeWhenFocused)
            Text("When the window closes or KeyChord restarts, use Choose Window to reconnect.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Automatic reconnection (optional)") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("By default, choose the window again from its shortcut row. Changes to its title are fine while the selected window stays open.")
                    Toggle("Reconnect to a window with exactly the same title", isOn: $reconnectByTitle)
                        .disabled(selectedWindow?.title.isEmpty != false)
                    Text("Only reconnects when exactly one window in this app matches. A different window may reuse the same title, so leave this off for changing or sensitive windows.")
                        .foregroundStyle(.secondary)
                }.font(.caption).padding(.top, 6)
            }
            if viewModel.isDirty {
                Text("Saving also applies your pending changes in Settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func initialize() {
        if let existing {
            name = existing.name; key = existing.key; modifiers = existing.modifiers
            minimizeWhenFocused = existing.hideWhenFrontmost
            reconnectByTitle = existing.windowTarget?.reconnectByTitle ?? false
        }
        refreshApplications()
        if let existing, applications.contains(where: { $0.id == existing.bundleIdentifier }) {
            bundleIdentifier = existing.bundleIdentifier
        }
    }

    private func refreshApplications() {
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        applications = Dictionary(running.compactMap { app -> (String, WindowApplication)? in
            guard let id = app.bundleIdentifier else { return nil }
            return (id, WindowApplication(id: id, name: app.localizedName ?? id))
        }, uniquingKeysWith: { first, _ in first }).values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        if !applications.contains(where: { $0.id == bundleIdentifier }) { bundleIdentifier = "" }
    }

    private func refreshApplicationsAndWindows() {
        refreshApplications()
        refreshWindows()
    }

    private func checkPermission() {
        let wasTrusted = trusted
        trusted = WindowShortcutService.shared.isTrusted
        if trusted && !wasTrusted { refreshApplicationsAndWindows() }
    }

    private func refreshWindows() {
        let generation = UUID()
        loadID = generation
        selection = nil; candidates = []; issue = nil
        guard trusted, !bundleIdentifier.isEmpty else { isLoading = false; return }
        let bundle = bundleIdentifier
        isLoading = true
        Task {
            do {
                let windows = try await WindowShortcutService.shared.windows(for: bundle)
                guard generation == loadID else { return }
                candidates = windows
                // Never auto-select the first of several windows.
                if windows.count == 1 { selection = windows[0].id }
            } catch {
                guard generation == loadID else { return }
                issue = error.localizedDescription
                trusted = WindowShortcutService.shared.isTrusted
            }
            isLoading = false
        }
    }

    private func draft() -> ShortcutDefinition? {
        guard let window = selectedWindow, let app = selectedApp else { return nil }
        return ShortcutDefinition(
            id: existing?.id ?? newShortcutID,
            name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
            bundleIdentifier: app.id, key: key, modifiers: modifiers,
            enabled: existing?.enabled ?? true, launchIfNeeded: false, hideWhenFrontmost: minimizeWhenFocused,
            activateAllWindows: false,
            windowTarget: .init(bindingID: window.id, title: String(window.title.prefix(1024)),
                                applicationName: app.name, reconnectByTitle: reconnectByTitle)
        )
    }

    private func save() {
        guard canSave, let shortcut = draft() else { return }
        if let conflict = viewModel.shortcutConflict(for: shortcut) {
            replacement = Replacement(draft: shortcut, conflict: conflict)
            return
        }
        do { try viewModel.saveWindowShortcut(shortcut) }
        catch { issue = error.localizedDescription }
    }

    private func preview() {
        guard var shortcut = draft() else { return }
        shortcut.hideWhenFrontmost = false
        isPreviewing = true
        Task {
            let result = await WindowShortcutService.shared.perform(shortcut)
            issue = result.issue
            isPreviewing = false
        }
    }
}

private struct WindowApplication: Identifiable {
    let id: String
    let name: String
}
