import Foundation

enum SelfTest {
    @MainActor
    static func run() -> [String] {
        var failures: [String] = SettingsBindingSelfTest.run() + WindowSelfTest.run() + ShortcutReplacementSelfTest.run()
            + SettingsAutosaveSelfTest.run()

        expect("default configuration validates", failures: &failures) {
            try ConfigurationValidator.validate(ConfigurationStore.defaultConfiguration)
        }
        check(
            ConfigurationStore.defaultConfiguration.shortcuts.count == 15,
            "default configuration has 15 shortcuts",
            failures: &failures
        )
        check(!AppInfo.version.isEmpty, "app version is non-empty", failures: &failures)
        check(KeyCodeResolver.resolve("1") == 18, "1 uses key code 18", failures: &failures)
        check(KeyCodeResolver.resolve("A") == 0, "A uses key code 0", failures: &failures)
        check(KeyCodeResolver.resolve("Q") == 12, "Q uses key code 12", failures: &failures)
        check(KeyCodeResolver.resolve("R") == 15, "R uses key code 15", failures: &failures)

        var pressGate = HotKeyPressGate()
        check(
            pressGate.acceptPress(1),
            "initial hot-key press is accepted",
            failures: &failures
        )
        check(
            !pressGate.acceptPress(1),
            "held-key repeat is ignored",
            failures: &failures
        )
        check(
            pressGate.acceptPress(2),
            "a different hot key remains responsive",
            failures: &failures
        )
        pressGate.release(1)
        check(
            pressGate.acceptPress(1),
            "hot key is accepted again after release",
            failures: &failures
        )
        pressGate.reset()
        check(
            pressGate.acceptPress(1),
            "registration reset clears held-key state",
            failures: &failures
        )

        let displayShortcut = makeShortcut(
            modifiers: [.command, .shift, .option, .control]
        )
        check(
            displayShortcut.displayShortcut == "⌃⌥⇧⌘A",
            "modifier symbols use standard Mac order",
            failures: &failures
        )

        expectFailure("duplicate enabled hot key is rejected", failures: &failures) {
            let configuration = SwitcherConfiguration(
                version: 1,
                shortcuts: [makeShortcut(id: "one"), makeShortcut(id: "two")]
            )
            try ConfigurationValidator.validate(configuration)
        }

        let conflictSource = makeShortcut(id: "source", modifiers: [.option, .shift])
        let conflictTarget = ShortcutDefinition(
            id: "target-two",
            name: "Target Two",
            bundleIdentifier: "com.example.target-two",
            key: "",
            modifiers: [],
            enabled: false,
            launchIfNeeded: false
        )
        let conflictConfiguration = SwitcherConfiguration(
            version: 1,
            shortcuts: [conflictSource, conflictTarget]
        )
        check(
            conflictConfiguration.shortcutUsing(
                key: "A",
                modifiers: [.shift, .option],
                excludingID: conflictTarget.id
            )?.id == conflictSource.id,
            "shortcut conflicts identify the owning application regardless of key case or modifier order",
            failures: &failures
        )
        check(
            conflictConfiguration.shortcutUsing(
                key: "a",
                modifiers: [.option, .shift],
                excludingID: conflictSource.id
            ) == nil,
            "shortcut conflict lookup excludes the edited application",
            failures: &failures
        )

        let conflictViewModel = SettingsViewModel(
            configuration: conflictConfiguration,
            store: ConfigurationStore(
                fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("keychord-conflict-self-test.json")
            ),
            onApply: { _ in }
        )
        if let conflict = conflictViewModel.assignShortcut(
            to: conflictTarget.id,
            key: "a",
            modifiers: [.option, .shift]
        ) {
            conflictViewModel.moveShortcut(conflict)
            let movedSource = conflictViewModel.configuration.shortcuts.first {
                $0.id == conflictSource.id
            }
            let movedTarget = conflictViewModel.configuration.shortcuts.first {
                $0.id == conflictTarget.id
            }
            check(
                movedSource?.key.isEmpty == true && movedSource?.enabled == false,
                "moving a shortcut clears and disables its previous owner",
                failures: &failures
            )
            check(
                movedTarget?.usesHotKey(key: "a", modifiers: [.option, .shift]) == true
                    && movedTarget?.enabled == true,
                "moving a shortcut assigns and enables its new owner",
                failures: &failures
            )
        } else {
            failures.append("moving a shortcut reports its current owner")
        }

        expect("legacy configuration gains modern defaults", failures: &failures) {
            let legacyJSON = #"{"version":1,"shortcuts":[{"id":"legacy","name":"Legacy","bundleIdentifier":"com.example.legacy","key":"a","modifiers":["option"],"enabled":true,"launchIfNeeded":false}]}"#
            let decoded = try JSONDecoder().decode(
                SwitcherConfiguration.self,
                from: Data(legacyJSON.utf8)
            )
            if decoded.settings != .defaults
                || decoded.settings.showMenuBarIcon != true
                || decoded.shortcuts.first?.hideWhenFrontmost != true
                || decoded.shortcuts.first?.activateAllWindows != true {
                throw SelfTestError.failedExpectation
            }
        }

        let activeApplication = FakeRunningApplication(isActive: true, isHidden: false)
        let activeWorkspace = FakeWorkspace(applications: [activeApplication])
        let hideOutcome = ApplicationSwitcher(workspace: activeWorkspace).perform(makeShortcut())
        check(
            activeApplication.hideCount == 1 && activeApplication.activateCount == 0
                && hideOutcome == .hidden,
            "frontmost app is hidden",
            failures: &failures
        )

        let leaveActiveApplication = FakeRunningApplication(isActive: true, isHidden: false)
        let leaveActiveWorkspace = FakeWorkspace(applications: [leaveActiveApplication])
        var leaveActiveShortcut = makeShortcut()
        leaveActiveShortcut.hideWhenFrontmost = false
        let leaveActiveOutcome = ApplicationSwitcher(workspace: leaveActiveWorkspace)
            .perform(leaveActiveShortcut)
        check(
            leaveActiveApplication.hideCount == 0 && leaveActiveOutcome == .ignored,
            "frontmost app remains visible when hiding is disabled",
            failures: &failures
        )

        let hiddenApplication = FakeRunningApplication(isActive: false, isHidden: true)
        let hiddenWorkspace = FakeWorkspace(applications: [hiddenApplication])
        ApplicationSwitcher(workspace: hiddenWorkspace).perform(makeShortcut())
        check(
            hiddenApplication.unhideCount == 1
                && hiddenApplication.activateCount == 1
                && hiddenWorkspace.openedBundleIdentifiers == ["com.example.target"],
            "hidden app is unhidden, activated, and reopened through the workspace",
            failures: &failures
        )

        let frontWindowApplication = FakeRunningApplication(isActive: false, isHidden: false)
        let frontWindowWorkspace = FakeWorkspace(applications: [frontWindowApplication])
        var frontWindowShortcut = makeShortcut()
        frontWindowShortcut.activateAllWindows = false
        ApplicationSwitcher(workspace: frontWindowWorkspace).perform(frontWindowShortcut)
        check(
            frontWindowApplication.frontWindowActivationCount == 1
                && frontWindowApplication.allWindowsActivationCount == 0
                && frontWindowWorkspace.openedBundleIdentifiers == ["com.example.target"],
            "front-window-only activation is respected",
            failures: &failures
        )

        let refusedApplication = FakeRunningApplication(
            isActive: false,
            isHidden: false,
            activationSucceeds: false
        )
        let refusedWorkspace = FakeWorkspace(applications: [refusedApplication])
        ApplicationSwitcher(workspace: refusedWorkspace).perform(makeShortcut())
        check(
            refusedWorkspace.openedBundleIdentifiers == ["com.example.target"],
            "failed direct activation retries through the workspace",
            failures: &failures
        )

        let inactiveApplication = FakeRunningApplication(isActive: false, isHidden: false)
        let inactiveWorkspace = FakeWorkspace(applications: [inactiveApplication])
        ApplicationSwitcher(workspace: inactiveWorkspace).perform(makeShortcut())
        check(
            inactiveWorkspace.openedBundleIdentifiers == ["com.example.target"]
                && inactiveApplication.activateCount == 1,
            "inactive app uses direct activation followed by a workspace reopen",
            failures: &failures
        )

        let stoppedWorkspace = FakeWorkspace(applications: [])
        let stoppedOutcome = ApplicationSwitcher(workspace: stoppedWorkspace).perform(
            makeShortcut(launchIfNeeded: false)
        )
        check(
            stoppedWorkspace.openedBundleIdentifiers.isEmpty && stoppedOutcome == .ignored,
            "stopped app remains stopped by default",
            failures: &failures
        )

        let launchWorkspace = FakeWorkspace(applications: [])
        let launchOutcome = ApplicationSwitcher(workspace: launchWorkspace).perform(
            makeShortcut(launchIfNeeded: true)
        )
        check(
            launchWorkspace.openedBundleIdentifiers == ["com.example.target"]
                && launchOutcome == .launched,
            "stopped app launches when configured",
            failures: &failures
        )

        check(
            !SwitchOutcome.ignored.countsAsSwitch
                && SwitchOutcome.activated.countsAsSwitch
                && SwitchOutcome.hidden.countsAsSwitch
                && SwitchOutcome.launched.countsAsSwitch,
            "only presses that moved something count as a switch",
            failures: &failures
        )

        failures.append(contentsOf: runUsageStatisticsChecks())

        return failures
    }

    // MARK: - Usage statistics

    @MainActor
    private static func runUsageStatisticsChecks() -> [String] {
        var failures: [String] = []

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let today = calendar.date(from: DateComponents(year: 2026, month: 8, day: 14))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let longAgo = calendar.date(byAdding: .day, value: -90, to: today)!

        check(
            UsageCalendar.dayKey(for: today, calendar: calendar) == "2026-08-14",
            "day keys are zero padded and sortable",
            failures: &failures
        )
        check(
            UsageCalendar.cutoffKey(for: today, retainedDays: 30, calendar: calendar)
                == "2026-07-16",
            "the retention window covers the trailing 30 days including today",
            failures: &failures
        )

        var log = UsageLog()
        log.record(bundleIdentifier: "com.example.editor", on: "2026-08-14")
        log.record(bundleIdentifier: "com.example.editor", on: "2026-08-14")
        log.record(bundleIdentifier: "com.example.browser", on: "2026-08-14")
        log.record(bundleIdentifier: "com.example.editor", on: "2026-08-13")
        log.record(bundleIdentifier: "com.example.editor", on: "2026-05-16")
        check(
            log.counts(on: "2026-08-14") == [
                "com.example.editor": 2,
                "com.example.browser": 1
            ],
            "switches accumulate per app within a day",
            failures: &failures
        )
        check(log.days.count == 3, "each day gets its own record", failures: &failures)

        log.prune(before: UsageCalendar.cutoffKey(for: today, calendar: calendar))
        check(
            log.days.map(\.date) == ["2026-08-13", "2026-08-14"],
            "days outside the retention window are dropped",
            failures: &failures
        )
        check(
            log.totals(from: "2026-07-16") == [
                "com.example.editor": 3,
                "com.example.browser": 1
            ],
            "window totals sum every retained day",
            failures: &failures
        )

        let shortcuts = [
            ShortcutDefinition(id: "editor", name: "Editor", bundleIdentifier: "com.example.editor", key: "z", modifiers: [.option], enabled: true, launchIfNeeded: true),
            ShortcutDefinition(id: "browser", name: "Browser", bundleIdentifier: "com.example.browser", key: "a", modifiers: [.option], enabled: true, launchIfNeeded: true),
            ShortcutDefinition(id: "mail", name: "Mail", bundleIdentifier: "com.example.mail", key: "m", modifiers: [.option], enabled: true, launchIfNeeded: true),
            ShortcutDefinition(id: "notes", name: "Notes", bundleIdentifier: "com.example.notes", key: "", modifiers: [], enabled: false, launchIfNeeded: true)
        ]
        let summary = UsageSummary.make(
            log: log,
            shortcuts: shortcuts,
            reference: today,
            barDays: 7,
            calendar: calendar
        )
        check(summary.todayTotal == 3, "today's total counts every app", failures: &failures)
        check(summary.windowTotal == 4, "the window total spans retained days", failures: &failures)
        check(
            summary.today.map(\.name) == ["Editor", "Browser"],
            "today's leaderboard is ordered by switches",
            failures: &failures
        )
        check(
            summary.today.first?.shortcut == "⌥Z",
            "leaderboard entries resolve their chord from the configuration",
            failures: &failures
        )
        check(
            summary.activeDays == 2 && summary.dailyAverage == 2 && summary.busiestDayTotal == 3,
            "averages use days that actually saw a switch",
            failures: &failures
        )
        check(
            summary.dormant.map(\.name) == ["Mail"],
            "dormant chords list enabled shortcuts that never fired",
            failures: &failures
        )
        check(
            summary.chordsUsed == 2 && summary.chordsEnabled == 3,
            "chord coverage ignores shortcuts without a key",
            failures: &failures
        )
        check(
            summary.bars.count == 7 && summary.bars.last?.isToday == true
                && summary.bars.last?.count == 3 && summary.bars.first?.count == 0,
            "the bar chart ends on today and pads empty days",
            failures: &failures
        )

        let emptySummary = UsageSummary.make(
            log: UsageLog(),
            shortcuts: shortcuts,
            reference: today,
            calendar: calendar
        )
        check(
            emptySummary.dailyAverage == 0 && emptySummary.windowTotal == 0,
            "an empty log summarises without dividing by zero",
            failures: &failures
        )

        let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("keychord-usage-self-test.json")
        try? FileManager.default.removeItem(at: storeURL)
        let store = UsageStatisticsStore(fileURL: storeURL, calendar: calendar)
        let shortcut = shortcuts[0]
        // Recorded oldest first, the way a running app sees them: each write
        // prunes against the day it is recording.
        store.record(shortcut, outcome: .activated, at: longAgo)
        store.record(shortcut, outcome: .launched, at: yesterday)
        store.record(shortcut, outcome: .activated, at: today)
        store.record(shortcut, outcome: .hidden, at: today)
        store.record(shortcut, outcome: .ignored, at: today)
        check(
            store.summary(for: shortcuts, reference: today).todayTotal == 2,
            "the store ignores presses that changed nothing",
            failures: &failures
        )
        check(
            store.snapshot().days.map(\.date) == ["2026-08-13", "2026-08-14"],
            "the store prunes as it records",
            failures: &failures
        )

        store.setEnabled(false)
        store.record(shortcut, outcome: .activated, at: today)
        check(
            store.summary(for: shortcuts, reference: today).todayTotal == 2,
            "recording stops when statistics are switched off",
            failures: &failures
        )

        store.flush()
        let reloaded = UsageStatisticsStore(fileURL: storeURL, calendar: calendar)
        check(
            reloaded.summary(for: shortcuts, reference: today).todayTotal == 2,
            "counts survive a restart",
            failures: &failures
        )
        reloaded.reset()
        check(
            reloaded.snapshot().days.isEmpty
                && !FileManager.default.fileExists(atPath: storeURL.path),
            "resetting statistics clears memory and disk",
            failures: &failures
        )

        let corruptedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("keychord-usage-corrupt-self-test.json")
        try? Data("not json".utf8).write(to: corruptedURL)
        check(
            UsageStatisticsStore(fileURL: corruptedURL, calendar: calendar)
                .snapshot().days.isEmpty,
            "an unreadable usage file starts over instead of failing",
            failures: &failures
        )
        try? FileManager.default.removeItem(at: corruptedURL)

        return failures
    }

    private static func check(
        _ condition: @autoclosure () -> Bool,
        _ message: String,
        failures: inout [String]
    ) {
        if !condition() {
            failures.append(message)
        }
    }

    private static func expect(
        _ message: String,
        failures: inout [String],
        operation: () throws -> Void
    ) {
        do {
            try operation()
        } catch {
            failures.append("\(message): \(error.localizedDescription)")
        }
    }

    private static func expectFailure(
        _ message: String,
        failures: inout [String],
        operation: () throws -> Void
    ) {
        do {
            try operation()
            failures.append(message)
        } catch {
            // Expected.
        }
    }

    private static func makeShortcut(
        id: String = "target",
        modifiers: [ShortcutModifier] = [.option],
        launchIfNeeded: Bool = false
    ) -> ShortcutDefinition {
        ShortcutDefinition(
            id: id,
            name: "Target",
            bundleIdentifier: "com.example.target",
            key: "a",
            modifiers: modifiers,
            enabled: true,
            launchIfNeeded: launchIfNeeded
        )
    }
}

private enum SelfTestError: Error {
    case failedExpectation
}

private final class FakeRunningApplication: RunningApplicationControlling {
    var isActive: Bool
    var isHidden: Bool
    var hideCount = 0
    var unhideCount = 0
    var activateCount = 0
    var allWindowsActivationCount = 0
    var frontWindowActivationCount = 0
    let activationSucceeds: Bool

    init(
        isActive: Bool,
        isHidden: Bool,
        activationSucceeds: Bool = true
    ) {
        self.isActive = isActive
        self.isHidden = isHidden
        self.activationSucceeds = activationSucceeds
    }

    func hide() -> Bool {
        hideCount += 1
        return true
    }

    func unhide() -> Bool {
        unhideCount += 1
        return true
    }

    func activateAllWindows() -> Bool {
        activateCount += 1
        allWindowsActivationCount += 1
        return activationSucceeds
    }

    func activateFrontWindow() -> Bool {
        activateCount += 1
        frontWindowActivationCount += 1
        return activationSucceeds
    }
}

private final class FakeWorkspace: WorkspaceControlling {
    let applications: [RunningApplicationControlling]
    var openedBundleIdentifiers: [String] = []

    init(applications: [RunningApplicationControlling]) {
        self.applications = applications
    }

    func runningApplications(bundleIdentifier: String) -> [RunningApplicationControlling] {
        applications
    }

    func openApplication(bundleIdentifier: String) {
        openedBundleIdentifiers.append(bundleIdentifier)
    }
}
