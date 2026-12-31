import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    @State private var showResetConfirmation = false
    @State private var showStatisticsResetConfirmation = false
    @State private var shortcutConflict: SettingsViewModel.ShortcutConflict?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    private let contentMaxWidth: CGFloat = 720
    private var containerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        } detail: {
            detail
        }
        .sheet(item: $viewModel.windowSetup) { request in
            WindowSetupView(viewModel: viewModel, request: request)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 840, minHeight: 580)
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: toggleSidebar) {
                    Label("Toggle Sidebar", systemImage: "sidebar.leading")
                }
                .keyboardShortcut("s", modifiers: [.option, .command])
                .help("Toggle Sidebar (⌥⌘S)")
            }
        }
        .alert("Restore default settings?", isPresented: $showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Restore Defaults", role: .destructive) {
                viewModel.resetToDefaults()
            }
        } message: {
            Text("Your current shortcut list will be replaced right away.")
        }
        .alert(
            "Shortcut Already in Use",
            isPresented: Binding(
                get: { shortcutConflict != nil },
                set: { if !$0 { shortcutConflict = nil } }
            ),
            presenting: shortcutConflict
        ) { conflict in
            Button("Cancel", role: .cancel) {}
            Button("Replace Shortcut", role: .destructive) {
                viewModel.moveShortcut(conflict)
                shortcutConflict = nil
            }
        } message: { conflict in
            Text(
                "\(conflict.displayShortcut) is currently assigned to \(conflict.sourceName). "
                    + "Assign it to “\(conflict.targetName)” instead? The previous assignments will be cleared."
            )
        }
    }

    private func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.2)) {
            columnVisibility = columnVisibility == .all ? .detailOnly : .all
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsSection.allCases) { section in
                SidebarRow(
                    section: section,
                    badge: sidebarBadge(for: section),
                    isSelected: viewModel.selectedSection == section
                ) {
                    viewModel.selectedSection = section
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        .navigationTitle("KeyChord")
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                Divider()
                Label("Native · Private · Fast", systemImage: "leaf.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
            }
            .background(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch viewModel.selectedSection ?? .shortcuts {
        case .shortcuts:
            shortcutsPage
        case .statistics:
            statisticsPage
        case .general:
            generalPage
        case .about:
            aboutPage
        }
    }

    private func sidebarBadge(for section: SettingsSection) -> Int {
        switch section {
        case .shortcuts: viewModel.configuration.shortcuts.count
        case .statistics: viewModel.usageSummary.todayTotal
        case .general, .about: 0
        }
    }

    // MARK: - Shortcuts

    private var shortcutsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                pageHeader(
                    title: "Keyboard Shortcuts",
                    subtitle: "Switch to an app or a specific window. Press again to hide the app or minimize the window."
                )

                if viewModel.configuration.shortcuts.isEmpty {
                    emptyShortcutsState
                } else if viewModel.filteredShortcuts.isEmpty {
                    ContentUnavailableView(
                        "No Results",
                        systemImage: "magnifyingglass",
                        description: Text("No shortcuts match your search.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    shortcutListSection
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { saveBar }
        .searchable(
            text: $viewModel.searchText,
            placement: .toolbar,
            prompt: "Search apps, windows, or shortcuts"
        )
        .toolbar { addApplicationToolbar }
    }

    private var shortcutListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Applications & Windows")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                shortcutStatus
            }
            .padding(.horizontal, 2)

            VStack(spacing: 0) {
                ForEach(viewModel.filteredShortcuts) { shortcut in
                    if let binding = viewModel.binding(forShortcutID: shortcut.id) {
                        ShortcutRow(
                            shortcut: binding,
                            issue: viewModel.registrationIssues[shortcut.id] ?? viewModel.windowIssues[shortcut.id],
                            onChooseWindow: { viewModel.chooseWindow(for: shortcut.id) },
                            onChangeApplication: { viewModel.changeApplication(for: shortcut.id) },
                            onShortcutChange: { key, modifiers in
                                shortcutConflict = viewModel.assignShortcut(
                                    to: shortcut.id,
                                    key: key,
                                    modifiers: modifiers
                                )
                            }
                        ) {
                            viewModel.removeShortcut(id: shortcut.id)
                        }
                        if shortcut.id != viewModel.filteredShortcuts.last?.id {
                            Divider().padding(.leading, 64)
                        }
                    }
                }
            }
            .clipShape(containerShape)
            .background(Color(nsColor: .controlBackgroundColor), in: containerShape)
            .overlay {
                containerShape.strokeBorder(
                    Color(nsColor: .separatorColor).opacity(0.5),
                    lineWidth: 1
                )
            }
            .animation(.smooth, value: viewModel.filteredShortcuts)
        }
    }

    @ViewBuilder
    private var shortcutStatus: some View {
        let isSearching = !viewModel.searchText
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isSearching {
            Text("\(viewModel.filteredShortcuts.count) of \(viewModel.configuration.shortcuts.count)")
                .font(.callout)
                .foregroundStyle(.tertiary)
        } else {
            let enabledCount = viewModel.configuration.shortcuts.filter(\.enabled).count
            HStack(spacing: 5) {
                Circle()
                    .fill(.green)
                    .frame(width: 6, height: 6)
                Text("\(enabledCount) enabled")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var emptyShortcutsState: some View {
        VStack(spacing: 10) {
            Image(systemName: "command.square")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text("No Shortcuts Yet")
                .font(.title3.weight(.semibold))
            Text("Add an application or an open window to get started.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button(action: viewModel.addApplication) {
                Label("Add Application", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
            Button("Add Window…", action: viewModel.addWindow)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }

    // MARK: - Statistics

    private var statisticsPage: some View {
        let summary = viewModel.usageSummary
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                pageHeader(
                    title: "Statistics",
                    subtitle: "How often your chords actually carry you between apps."
                )

                if !viewModel.configuration.settings.recordUsageStatistics {
                    statisticsDisabledState
                } else if summary.windowTotal == 0 {
                    statisticsEmptyState
                } else {
                    statisticsTiles(summary)
                    settingsGroup("Last \(summary.bars.count) days") {
                        UsageBarChart(bars: summary.bars)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 14)
                    }
                    statisticsLeaderboard(summary)
                    if !summary.dormant.isEmpty {
                        statisticsDormant(summary)
                    }
                }

                statisticsPrivacyGroup

                HStack {
                    Button("Reset Statistics", role: .destructive) {
                        showStatisticsResetConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.usageSummary.windowTotal == 0)
                    Spacer()
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { saveBar }
        .toolbar { addApplicationToolbar }
        .onAppear { viewModel.refreshStatistics() }
        .alert("Reset statistics?", isPresented: $showStatisticsResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                viewModel.resetStatistics()
            }
        } message: {
            Text("Every recorded switch is deleted from this Mac. This cannot be undone.")
        }
    }

    private func statisticsTiles(_ summary: UsageSummary) -> some View {
        HStack(spacing: 12) {
            StatTile(
                value: "\(summary.todayTotal)",
                title: "Today",
                caption: summary.todayTotal == 1 ? "switch" : "switches",
                isHighlighted: true
            )
            StatTile(
                value: "\(summary.dailyAverage)",
                title: "Daily average",
                caption: "across \(summary.activeDays) active \(summary.activeDays == 1 ? "day" : "days")"
            )
            StatTile(
                value: "\(summary.windowTotal)",
                title: "Last \(summary.windowDays) days",
                caption: "busiest day: \(summary.busiestDayTotal)"
            )
            StatTile(
                value: "\(summary.chordsUsed)/\(summary.chordsEnabled)",
                title: "Apps in use",
                caption: "with active shortcuts"
            )
        }
    }

    private func statisticsLeaderboard(_ summary: UsageSummary) -> some View {
        // Today is the headline, but an empty morning shouldn't leave the page
        // blank — fall back to the window so there is always something to read.
        let showsToday = !summary.today.isEmpty
        let entries = Array((showsToday ? summary.today : summary.window).prefix(10))
        let maximum = entries.first?.count ?? 1
        return settingsGroup(showsToday ? "Today by app" : "Last \(summary.windowDays) days by app") {
            if !showsToday {
                HStack(spacing: 8) {
                    Image(systemName: "moon.zzz.fill")
                        .foregroundStyle(.secondary)
                    Text("No switches yet today. Here is your recent history instead.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider()
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                UsageLeaderboardRow(usage: entry, maximum: maximum)
                if index != entries.count - 1 {
                    Divider().padding(.leading, 54)
                }
            }
        }
    }

    private func statisticsDormant(_ summary: UsageSummary) -> some View {
        settingsGroup("Unused apps") {
            HStack(spacing: 8) {
                Image(systemName: "lightbulb.fill")
                    .foregroundStyle(.yellow)
                Text(
                    "Apps you haven't switched to in \(summary.windowDays) days. "
                        + "Window and application shortcuts share the same app totals."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ForEach(Array(summary.dormant.prefix(8).enumerated()), id: \.element.id) { index, entry in
                HStack(spacing: 12) {
                    AppIconView(bundleIdentifier: entry.bundleIdentifier)
                        .frame(width: 26, height: 26)
                    Text(entry.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    ChordBadge(chord: entry.shortcut)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                if index != min(summary.dormant.count, 8) - 1 {
                    Divider().padding(.leading, 54)
                }
            }
        }
    }

    private var statisticsPrivacyGroup: some View {
        settingsGroup("Recording") {
            SettingsToggleRow(
                title: "Count my switches",
                subtitle: "Only chords you press are counted. KeyChord never watches other apps.",
                symbol: "chart.bar.fill",
                color: .teal,
                isOn: $viewModel.configuration.settings.recordUsageStatistics
            )
            Divider().padding(.leading, 54)
            HStack(spacing: 12) {
                SettingsGlyph(symbol: "internaldrive.fill", color: .gray)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stored on this Mac")
                        .font(.body.weight(.medium))
                    Text("usage.json in Application Support, kept for \(UsageLog.retainedDays) days, never uploaded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private var statisticsEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text("Nothing Counted Yet")
                .font(.title3.weight(.semibold))
            Text("Press one of your chords and this page fills in.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }

    private var statisticsDisabledState: some View {
        VStack(spacing: 10) {
            Image(systemName: "eye.slash")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text("Counting Is Off")
                .font(.title3.weight(.semibold))
            Text("Turn on “Count my switches” below to see your switching habits.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    // MARK: - General

    private var generalPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                pageHeader(
                    title: "General",
                    subtitle: "Choose how KeyChord starts and what appears in its menu."
                )

                settingsGroup("Startup") {
                    SettingsToggleRow(
                        title: "Launch at login",
                        subtitle: "Keep your shortcuts available after every restart.",
                        symbol: "arrow.up.right.circle.fill",
                        color: .blue,
                        isOn: Binding(
                            get: { viewModel.launchAtLoginEnabled },
                            set: { viewModel.setLaunchAtLogin($0) }
                        )
                    )
                    Divider().padding(.leading, 54)
                    SettingsToggleRow(
                        title: "Show in Dock",
                        subtitle: "Keep a permanent Dock icon for reliable access to Settings.",
                        symbol: "dock.rectangle",
                        color: .indigo,
                        isOn: $viewModel.configuration.settings.showDockIcon
                    )
                }

                settingsGroup("Menu Bar") {
                    SettingsToggleRow(
                        title: "Show icon in menu bar",
                        subtitle: "Display the KeyChord icon in the macOS menu bar.",
                        symbol: "menubar.arrow.up.rectangle",
                        color: .green,
                        isOn: $viewModel.configuration.settings.showMenuBarIcon
                    )
                    Divider().padding(.leading, 54)
                    SettingsToggleRow(
                        title: "Show shortcut list",
                        subtitle: "Display every active app shortcut in the menu-bar menu.",
                        symbol: "list.bullet.rectangle.fill",
                        color: .purple,
                        isOn: $viewModel.configuration.settings.showShortcutsInMenu
                    )
                }

                settingsGroup("Configuration") {
                    HStack(spacing: 12) {
                        SettingsGlyph(symbol: "folder.fill", color: .gray)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Configuration file")
                                .font(.body.weight(.medium))
                            Text("Stored locally in Application Support")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Show in Finder", action: viewModel.revealConfiguration)
                            .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }

                HStack {
                    Button("Restore Defaults", role: .destructive) {
                        showResetConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { saveBar }
        .toolbar { addApplicationToolbar }
    }

    // MARK: - About

    private var aboutPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                pageHeader(
                    title: "About KeyChord",
                    subtitle: "A focused, native replacement for application-switching macros."
                )

                HStack(spacing: 18) {
                    aboutIcon
                        .frame(width: 84, height: 84)
                        .shadow(color: .indigo.opacity(0.25), radius: 14, y: 7)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("KeyChord")
                            .font(.system(size: 24, weight: .bold))
                        Text("Version \(appVersion)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("Built with Swift, SwiftUI, AppKit, and Carbon.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Link("Developer on X: @szyproto", destination: URL(string: "https://x.com/szyproto")!)
                            .font(.callout)
                    }
                }

                settingsGroup("Designed for focus") {
                    FeatureRow(
                        symbol: "lock.shield.fill",
                        color: .green,
                        title: "Private by design",
                        detail: "No analytics, network access, or account required."
                    )
                    Divider().padding(.leading, 54)
                    FeatureRow(
                        symbol: "hand.raised.slash.fill",
                        color: .blue,
                        title: "Optional window control",
                        detail: "App shortcuts need no permissions. Window shortcuts use Accessibility."
                    )
                    Divider().padding(.leading, 54)
                    FeatureRow(
                        symbol: "bolt.fill",
                        color: .orange,
                        title: "Lightweight & fast",
                        detail: "Runs quietly in the background with near-zero resource usage."
                    )
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .toolbar { addApplicationToolbar }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? AppInfo.version
    }

    /// Loads the shipped artwork from the SwiftPM resource bundle. The bundle
    /// is absent in hand-assembled app packages, so probe before touching it.
    private static var resourceBundleAppIcon: NSImage? {
        guard let resourceBundleURL = Bundle.main.resourceURL?
            .appendingPathComponent("KeyChord_KeyChord.bundle"),
            FileManager.default.fileExists(atPath: resourceBundleURL.path),
            let resourceBundle = Bundle(url: resourceBundleURL),
            let iconURL = resourceBundle.url(forResource: "AppIcon", withExtension: "png"),
            let image = NSImage(contentsOf: iconURL)
        else { return nil }
        return image
    }

    @ToolbarContentBuilder
    private var addApplicationToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button(action: viewModel.addApplication) {
                Label("Add Application", systemImage: "plus")
            }
            .keyboardShortcut("n")
            .help("Add Application (⌘N)")
        }
        ToolbarItem(placement: .primaryAction) {
            Button(action: viewModel.addWindow) {
                Label("Add Window", systemImage: "macwindow.badge.plus")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .help("Add a shortcut for one open window (⇧⌘N)")
        }
    }

    /// Shows the real app icon, including in unpackaged `swift run` builds
    /// where the app bundle (and its icon) doesn't exist yet.
    @ViewBuilder
    private var aboutIcon: some View {
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") != nil
            || Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") != nil {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
        } else if let resourceIcon = Self.resourceBundleAppIcon {
            Image(nsImage: resourceIcon)
                .resizable()
                .interpolation(.high)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.blue, .indigo],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
    }

    // MARK: - Shared components

    private func pageHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var saveBar: some View {
        // Edits save themselves, so this bar only appears for a message or for
        // an edit that could not be saved (for example, one that is invalid).
        if viewModel.isDirty || viewModel.feedbackMessage != nil {
            HStack(spacing: 12) {
                if let feedback = viewModel.feedbackMessage {
                    Label(
                        feedback,
                        systemImage: viewModel.feedbackIsError
                            ? "exclamationmark.circle.fill"
                            : "checkmark.circle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(viewModel.feedbackIsError ? .red : .secondary)
                    .lineLimit(1)
                    .transition(.opacity)
                } else if let validationMessage = viewModel.validationMessage {
                    Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                Spacer()
                if viewModel.isDirty {
                    Button("Revert", action: viewModel.revert)
                    Button("Try Again", action: viewModel.save)
                        .disabled(viewModel.validationMessage != nil)
                }
            }
            .animation(.smooth, value: viewModel.feedbackMessage)
            .padding(.horizontal, 20)
            .frame(height: 54)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) { Divider() }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func settingsGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            VStack(spacing: 0) {
                content()
            }
            .background(Color(nsColor: .controlBackgroundColor), in: containerShape)
            .overlay {
                containerShape.strokeBorder(
                    Color(nsColor: .separatorColor).opacity(0.5),
                    lineWidth: 1
                )
            }
        }
    }
}

// MARK: - Sidebar row

private struct SidebarRow: View {
    let section: SettingsSection
    let badge: Int
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Label(section.title, systemImage: section.symbol)
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                if badge > 0 {
                    Text(badge, format: .number)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isSelected ? Color.white : .primary)
            .background {
                if isSelected {
                    rowShape.fill(Color.accentColor)
                } else if isHovering {
                    rowShape.fill(Color.primary.opacity(0.05))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.snappy(duration: 0.12), value: isHovering)
        .animation(.snappy(duration: 0.12), value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Shortcut row

private struct ShortcutRow: View {
    @Binding var shortcut: ShortcutDefinition
    var issue: String?
    var onChooseWindow: () -> Void = {}
    var onChangeApplication: () -> Void = {}
    let onShortcutChange: (String, [ShortcutModifier]) -> Void
    let onRemove: () -> Void

    @State private var isHovering = false
    @State private var isRenaming = false
    @State private var draftName = ""

    var body: some View {
        HStack(spacing: 12) {
            if shortcut.windowTarget == nil {
                Button(action: onChangeApplication) { applicationIcon }
                    .buttonStyle(.plain)
                    .help("Change the application for this shortcut, keeping its keys")
                    .accessibilityLabel("Change application for \(shortcut.name)")
            } else {
                applicationIcon
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(shortcut.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if let target = shortcut.windowTarget {
                    Label("Window · \(target.applicationName)", systemImage: "macwindow")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let issue {
                        Text(issue).font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Choose Window…", action: onChooseWindow)
                        .buttonStyle(.link).font(.caption)
                        .help("Select or replace the window for this shortcut")
                } else {
                    Text(shortcut.bundleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .opacity(shortcut.enabled ? 1 : 0.55)

            Spacer(minLength: 16)

            if let issue {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .imageScale(.medium)
                    .help(issue)
                    .accessibilityLabel(issue)
            }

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
                        ? "Record a shortcut before enabling it."
                        : "Enable shortcut"
                )
                .accessibilityLabel("Enable shortcut for \(shortcut.name)")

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
            .accessibilityLabel("More actions for \(shortcut.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(isHovering ? 0.04 : 0))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .animation(.snappy(duration: 0.15), value: isHovering)
        .contextMenu { rowActions }
        .alert("Rename Shortcut", isPresented: $isRenaming) {
            TextField("Shortcut name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Rename", action: commitRename)
                .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("This name appears in your shortcut list.")
        }
    }

    @ViewBuilder
    private var rowActions: some View {
        Button("Rename…") {
            draftName = shortcut.name
            isRenaming = true
        }
        Divider()
        if shortcut.windowTarget != nil {
            Button("Choose Window…", action: onChooseWindow)
            Toggle("Minimize when focused", isOn: $shortcut.hideWhenFrontmost)
        } else {
            Button("Change Application…", action: onChangeApplication)
            Divider()
            Toggle("Launch if closed", isOn: $shortcut.launchIfNeeded)
            Toggle("Hide when active", isOn: $shortcut.hideWhenFrontmost)
            Toggle("Activate all windows", isOn: $shortcut.activateAllWindows)
        }
        Divider()
        Button("Remove Shortcut", role: .destructive, action: onRemove)
    }

    private func commitRename() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        shortcut.name = String(trimmed.prefix(80))
    }

    private var applicationIcon: some View {
        Group {
            if let applicationURL = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: shortcut.bundleIdentifier
            ) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: applicationURL.path))
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "app.dashed")
                    .resizable()
                    .scaledToFit()
                    .padding(7)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 38, height: 38)
        .saturation(shortcut.enabled ? 1 : 0.35)
        .opacity(shortcut.enabled ? 1 : 0.65)
        .accessibilityHidden(true)
    }
}

// MARK: - Statistics components

private struct StatTile: View {
    let value: String
    let title: String
    var caption: String = ""
    var isHighlighted = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 28, weight: .semibold).monospacedDigit())
                .foregroundStyle(isHighlighted ? Color.accentColor : .primary)
                .contentTransition(.numericText())
            Text(title)
                .font(.system(size: 12, weight: .medium))
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay {
            shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
        }
    }
}

private struct UsageBarChart: View {
    let bars: [UsageSummary.DayBar]

    private var maximum: Int {
        max(bars.map(\.count).max() ?? 0, 1)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(bars) { bar in
                VStack(spacing: 5) {
                    Text(bar.count == 0 ? " " : "\(bar.count)")
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(bar.isToday ? Color.accentColor : Color.accentColor.opacity(0.35))
                        // Empty days keep a hairline so the week still reads as
                        // a rhythm rather than a gap.
                        .frame(height: max(2, 84 * CGFloat(bar.count) / CGFloat(maximum)))
                    Text(bar.label)
                        .font(.system(size: 10))
                        .foregroundStyle(bar.isToday ? .primary : .secondary)
                }
                .frame(maxWidth: .infinity)
                .help("\(bar.key): \(bar.count)")
            }
        }
        .frame(height: 122, alignment: .bottom)
    }
}

private struct UsageLeaderboardRow: View {
    let usage: UsageSummary.AppUsage
    let maximum: Int

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(bundleIdentifier: usage.bundleIdentifier)
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 4) {
                Text(usage.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                        Capsule()
                            .fill(Color.accentColor.opacity(0.65))
                            .frame(
                                width: max(
                                    4,
                                    proxy.size.width * CGFloat(usage.count) / CGFloat(max(maximum, 1))
                                )
                            )
                    }
                }
                .frame(height: 5)
            }

            ChordBadge(chord: usage.shortcut)

            Text("\(usage.count)")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(minWidth: 32, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

private struct ChordBadge: View {
    let chord: String

    var body: some View {
        Text(chord.isEmpty ? "—" : chord)
            .font(.system(size: 11, weight: .medium).monospaced())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .accessibilityLabel(chord.isEmpty ? "No shortcut" : chord)
    }
}

private struct AppIconView: View {
    let bundleIdentifier: String

    var body: some View {
        Group {
            if let applicationURL = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: bundleIdentifier
            ) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: applicationURL.path))
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: "app.dashed")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Reusable rows

private struct SettingsGlyph: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(
                color.gradient,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            SettingsGlyph(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

private struct FeatureRow: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            SettingsGlyph(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}
