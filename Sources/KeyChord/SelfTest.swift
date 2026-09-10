import Foundation

enum SelfTest {
    @MainActor
    static func run() -> [String] {
        var failures: [String] = []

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

        check(
            SwitchOutcome.sent.countsAsSwitch,
            "a delivered text action counts as a switch",
            failures: &failures
        )

        failures.append(contentsOf: runUsageStatisticsChecks())
        failures.append(contentsOf: runActionChecks())
        failures.append(contentsOf: runWorkflowChecks())

        return failures
    }

    // MARK: - Text actions

    private static func runActionChecks() -> [String] {
        var failures: [String] = []

        // MARK: File format

        let legacyJSON = """
            {"version":1,"shortcuts":[{"id":"finder","name":"Finder",
            "bundleIdentifier":"com.apple.finder","key":"1","modifiers":["option"],
            "enabled":true,"launchIfNeeded":true}]}
            """
        expect("a configuration written before actions still decodes", failures: &failures) {
            let configuration = try JSONDecoder().decode(
                SwitcherConfiguration.self,
                from: Data(legacyJSON.utf8)
            )
            try ConfigurationValidator.validate(configuration)
            guard configuration.shortcuts.first?.action == .switchApp else {
                throw SelfTestError.failedExpectation
            }
        }

        expect("an app shortcut encodes without an action key", failures: &failures) {
            let data = try JSONEncoder().encode(makeShortcut())
            guard let json = String(data: data, encoding: .utf8),
                  !json.contains("\"action\"") else {
                throw SelfTestError.failedExpectation
            }
        }

        let askChatGPT = makeAction(
            destination: .url("https://chatgpt.com/?q={{text}}"),
            acceptsSelection: true
        )
        expect("a text action round-trips through JSON", failures: &failures) {
            let shortcut = makeActionShortcut(askChatGPT)
            let data = try JSONEncoder().encode(shortcut)
            let decoded = try JSONDecoder().decode(ShortcutDefinition.self, from: data)
            guard decoded == shortcut else { throw SelfTestError.failedExpectation }
        }

        expectFailure("an unknown action kind is rejected", failures: &failures) {
            let json = """
                {"id":"x","name":"X","bundleIdentifier":"com.example.x","key":"a",
                "modifiers":["option"],"enabled":false,"launchIfNeeded":false,
                "action":{"kind":"runShellScript","command":"rm -rf /"}}
                """
            _ = try JSONDecoder().decode(ShortcutDefinition.self, from: Data(json.utf8))
        }

        // MARK: Validation

        expect("a URL action needs no bundle identifier", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(makeActionShortcut(askChatGPT, bundleIdentifier: ""))
            )
        }
        expectFailure("an app shortcut still needs a bundle identifier", failures: &failures) {
            var shortcut = makeShortcut()
            shortcut.bundleIdentifier = ""
            try ConfigurationValidator.validate(makeConfiguration(shortcut))
        }
        expect("a Services-only action needs no chord", failures: &failures) {
            var shortcut = makeActionShortcut(askChatGPT)
            shortcut.key = ""
            shortcut.modifiers = []
            shortcut.enabled = false
            try ConfigurationValidator.validate(makeConfiguration(shortcut))
        }

        for scheme in ["javascript:alert(1)", "file:///etc/passwd", "ftp://example.com/{{text}}"] {
            expectFailure("a \(scheme) destination is rejected", failures: &failures) {
                try ConfigurationValidator.validate(
                    makeConfiguration(makeActionShortcut(makeAction(destination: .url(scheme))))
                )
            }
        }
        expectFailure("an empty template is rejected", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(makeActionShortcut(makeAction(template: "")))
            )
        }
        expectFailure("a zero-length cap is rejected", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(makeActionShortcut(makeAction(maximumLength: 0)))
            )
        }
        expectFailure("a hand-off to a bad bundle identifier is rejected", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(
                    makeActionShortcut(
                        makeAction(destination: .handOff(bundleIdentifier: "not a bundle id"))
                    )
                )
            )
        }
        // MARK: Templating

        check(
            ActionTemplate.encode("a b&c+d=e#f/g?h") == "a%20b%26c%2Bd%3De%23f%2Fg%3Fh",
            "substituted text cannot break out of the query it lands in",
            failures: &failures
        )
        check(
            ActionTemplate.encode("café 東京 🙂")
                == "caf%C3%A9%20%E6%9D%B1%E4%BA%AC%20%F0%9F%99%82",
            "non-ASCII text is percent-encoded as UTF-8",
            failures: &failures
        )
        check(
            ActionTemplate.renderURL(
                "https://example.com/a?q={{text}}&hl=en",
                text: "x&y"
            )?.absoluteString == "https://example.com/a?q=x%26y&hl=en",
            "the template's own separators survive substitution",
            failures: &failures
        )
        check(
            ActionTemplate.truncate("abcdef", to: 4) == "abc…"
                && ActionTemplate.truncate("abc", to: 4) == "abc",
            "truncation marks the cut and leaves short text alone",
            failures: &failures
        )

        // MARK: Running

        let shortcut = makeActionShortcut(askChatGPT)
        var context = ActionContext(clipboard: "hello world")
        check(
            context.runner.run(askChatGPT, for: shortcut) == .sent
                && context.opener.opened.first?.absoluteString
                    == "https://chatgpt.com/?q=hello%20world",
            "a clipboard action opens the resolved URL",
            failures: &failures
        )

        context = ActionContext(clipboard: "   \n  ")
        check(
            context.runner.run(askChatGPT, for: shortcut) == .ignored
                && context.opener.opened.isEmpty
                && context.reporter.messages.count == 1,
            "an empty clipboard reports instead of opening a blank chat",
            failures: &failures
        )

        context = ActionContext(clipboard: "from clipboard")
        _ = context.runner.run(askChatGPT, for: shortcut, providedText: "from selection")
        check(
            context.opener.opened.first?.absoluteString
                == "https://chatgpt.com/?q=from%20selection",
            "a Services selection wins over the clipboard",
            failures: &failures
        )

        context = ActionContext(clipboard: "")
        let fixed = makeAction(source: .none, template: "What is on my calendar?")
        _ = context.runner.run(fixed, for: makeActionShortcut(fixed))
        check(
            context.opener.opened.first?.absoluteString
                == "https://chatgpt.com/?q=What%20is%20on%20my%20calendar%3F",
            "a fixed-text action needs nothing on the clipboard",
            failures: &failures
        )

        // MARK: Overflow

        let long = String(repeating: "x", count: 50)
        let capped = makeAction(maximumLength: 10)
        context = ActionContext(clipboard: long)
        check(
            context.runner.resolve(capped, for: makeActionShortcut(capped))
                == .handOff(bundleIdentifier: "com.openai.chat", text: long),
            "text over the cap hands off whole rather than being cut to fit a URL",
            failures: &failures
        )

        context = ActionContext(clipboard: long)
        if case .url(let url) = context.runner.resolve(
            capped,
            for: makeActionShortcut(capped, bundleIdentifier: "")
        ) {
            check(
                url.absoluteString.hasSuffix("%E2%80%A6"),
                "with no app to hand off to, over-long text is visibly truncated",
                failures: &failures
            )
        } else {
            failures.append("with no app to hand off to, over-long text is visibly truncated")
        }

        // MARK: Hand-off

        let handOff = makeAction(
            template: "Review this:\n\n{{text}}",
            destination: .handOff(bundleIdentifier: "com.anthropic.claudefordesktop")
        )
        context = ActionContext(clipboard: "some code")
        check(
            context.runner.run(handOff, for: makeActionShortcut(handOff)) == .sent
                && context.pasteboard.written == ["Review this:\n\nsome code"]
                && context.workspace.openedBundleIdentifiers
                    == ["com.anthropic.claudefordesktop"]
                && context.opener.opened.isEmpty,
            "a hand-off stages the text and brings the app forward",
            failures: &failures
        )

        // MARK: Bookkeeping

        check(
            makeShortcut().statisticsKey == "com.example.target"
                && makeActionShortcut(askChatGPT, id: "ask").statisticsKey == "action:ask",
            "actions are counted under a key that cannot collide with a bundle identifier",
            failures: &failures
        )
        check(
            makeActionShortcut(handOff).iconBundleIdentifier
                == "com.anthropic.claudefordesktop",
            "a hand-off action borrows the icon of the app it targets",
            failures: &failures
        )

        var log = UsageLog()
        let actionShortcut = makeActionShortcut(askChatGPT, id: "ask")
        log.record(bundleIdentifier: actionShortcut.statisticsKey, on: "2026-08-23")
        let summary = UsageSummary.make(
            log: log,
            shortcuts: [actionShortcut],
            reference: makeDate("2026-08-23")
        )
        check(
            summary.today.first?.name == "Ask ChatGPT"
                && summary.today.first?.iconBundleIdentifier == "com.openai.chat",
            "an action shows its own name in the statistics, not a raw key",
            failures: &failures
        )

        check(
            makeActionShortcut(askChatGPT).subtitle == "Clipboard → chatgpt.com"
                && makeActionShortcut(handOff).subtitle
                    == "Clipboard → com.anthropic.claudefordesktop",
            "an action row says where the text comes from and where it goes",
            failures: &failures
        )

        return failures
    }

    private static func makeAction(
        source: TextSource = .clipboard,
        template: String = "{{text}}",
        destination: ActionDestination = .url("https://chatgpt.com/?q={{text}}"),
        maximumLength: Int = SendTextAction.defaultMaximumLength,
        acceptsSelection: Bool = false
    ) -> SendTextAction {
        SendTextAction(
            source: source,
            template: template,
            destination: destination,
            maximumLength: maximumLength,
            acceptsSelection: acceptsSelection
        )
    }

    private static func makeActionShortcut(
        _ action: SendTextAction,
        id: String = "ask-chatgpt",
        bundleIdentifier: String = "com.openai.chat"
    ) -> ShortcutDefinition {
        ShortcutDefinition(
            id: id,
            name: "Ask ChatGPT",
            bundleIdentifier: bundleIdentifier,
            key: "g",
            modifiers: [.option],
            enabled: true,
            launchIfNeeded: true,
            action: .sendText(action)
        )
    }

    private static func makeConfiguration(
        _ shortcut: ShortcutDefinition
    ) -> SwitcherConfiguration {
        SwitcherConfiguration(version: 1, shortcuts: [shortcut])
    }

    private static func makeDate(_ day: String) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: day) ?? Date()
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

    // MARK: - Workflows

    private static func runWorkflowChecks() -> [String] {
        var failures: [String] = []

        // MARK: File format

        let everyStep: [WorkflowStep] = [
            .clipboard(required: true),
            .ask(prompt: "What?", prefill: true),
            .template("Q: {{text}}"),
            .transform(.replace(find: "a", replacement: "b")),
            .transform(.truncate(limit: 20)),
            .transform(.singleLine),
            .copy,
            .openURL(
                template: "https://example.com/?q={{text}}",
                maximumLength: 100,
                whenTooLong: .truncate
            ),
            .app(bundleIdentifier: "com.apple.finder", mode: .toggle),
            .delay(milliseconds: 100)
        ]
        expect("a workflow round-trips through JSON", failures: &failures) {
            let shortcut = makeWorkflowShortcut(everyStep)
            let data = try JSONEncoder().encode(shortcut)
            let decoded = try JSONDecoder().decode(ShortcutDefinition.self, from: data)
            guard decoded == shortcut else { throw SelfTestError.failedExpectation }
        }

        expect("a hand-written workflow decodes with its defaults", failures: &failures) {
            let json = """
                {"version":1,"shortcuts":[{"id":"search","name":"Search",
                "bundleIdentifier":"","key":"s","modifiers":["option","shift"],
                "enabled":true,"launchIfNeeded":true,
                "action":{"kind":"workflow","steps":[
                  {"step":"clipboard"},
                  {"step":"transform","transform":"singleLine"},
                  {"step":"openURL","url":"https://www.google.com/search?q={{text}}"}
                ]}}]}
                """
            let configuration = try JSONDecoder().decode(
                SwitcherConfiguration.self,
                from: Data(json.utf8)
            )
            try ConfigurationValidator.validate(configuration)
            guard let steps = configuration.shortcuts.first?.workflow?.steps,
                  steps.count == 3,
                  steps.first == .clipboard(required: true),
                  steps.last == .openURL(
                      template: "https://www.google.com/search?q={{text}}",
                      maximumLength: WorkflowLimits.defaultTextLimit,
                      whenTooLong: .stop
                  ) else {
                throw SelfTestError.failedExpectation
            }
        }

        expectFailure("an unknown step kind is rejected", failures: &failures) {
            let json = """
                {"id":"x","name":"X","bundleIdentifier":"","key":"a",
                "modifiers":["option"],"enabled":false,"launchIfNeeded":false,
                "action":{"kind":"workflow","steps":[
                  {"step":"runShellScript","command":"rm -rf /"}
                ]}}
                """
            _ = try JSONDecoder().decode(ShortcutDefinition.self, from: Data(json.utf8))
        }

        // MARK: Validation

        for preset in WorkflowPreset.all + [.blank] {
            expect("preset \(preset.id) validates", failures: &failures) {
                try ConfigurationValidator.validate(
                    makeConfiguration(preset.makeShortcut(id: preset.id))
                )
            }
        }
        expectFailure("a workflow with no steps is rejected", failures: &failures) {
            try ConfigurationValidator.validate(makeConfiguration(makeWorkflowShortcut([])))
        }
        expectFailure("a workflow over the step limit is rejected", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(
                    makeWorkflowShortcut(
                        Array(repeating: .copy, count: WorkflowLimits.maximumSteps + 1)
                    )
                )
            )
        }
        for scheme in ["javascript:alert(1)", "file:///etc/passwd", "ftp://example.com/{{text}}"] {
            expectFailure("a \(scheme) step is rejected", failures: &failures) {
                try ConfigurationValidator.validate(
                    makeConfiguration(
                        makeWorkflowShortcut([
                            .openURL(
                                template: scheme,
                                maximumLength: 100,
                                whenTooLong: .stop
                            )
                        ])
                    )
                )
            }
        }
        expectFailure("an app step needs a real bundle identifier", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(
                    makeWorkflowShortcut([.app(bundleIdentifier: "not a bundle id", mode: .activate)])
                )
            )
        }
        expectFailure("find and replace needs something to find", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(
                    makeWorkflowShortcut([.transform(.replace(find: "", replacement: "x"))])
                )
            )
        }
        expectFailure("a wait longer than the cap is rejected", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(
                    makeWorkflowShortcut([
                        .delay(milliseconds: WorkflowLimits.maximumDelayMilliseconds + 1)
                    ])
                )
            )
        }
        expect("a workflow needs no bundle identifier of its own", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(
                    makeWorkflowShortcut([.copy], bundleIdentifier: "")
                )
            )
        }

        // MARK: Transforms

        check(
            TextTransform.singleLine.apply(to: "one\n\n  two  \nthree") == "one two three",
            "joining into one line drops blank lines and edge spaces",
            failures: &failures
        )
        check(
            TextTransform.collapseWhitespace.apply(to: "a   b\tc") == "a b c",
            "collapsing whitespace leaves single spaces",
            failures: &failures
        )
        check(
            TextTransform.replace(find: "cat", replacement: "dog").apply(to: "cat cat") == "dog dog",
            "find and replace rewrites every occurrence",
            failures: &failures
        )
        check(
            TextTransform.replace(find: "", replacement: "x").apply(to: "abc") == "abc",
            "an empty search leaves the text alone",
            failures: &failures
        )
        check(
            TextTransform.truncate(limit: 4).apply(to: "abcdefg") == "abc…",
            "shortening marks the cut",
            failures: &failures
        )
        check(
            TextTransform.trim.apply(to: "  hi \n") == "hi",
            "trimming removes surrounding whitespace",
            failures: &failures
        )

        // MARK: Running

        let searchSteps: [WorkflowStep] = [
            .clipboard(required: true),
            .transform(.singleLine),
            .template("site:example.com {{text}}"),
            .openURL(
                template: "https://www.google.com/search?q={{text}}",
                maximumLength: 400,
                whenTooLong: .stop
            )
        ]
        let search = WorkflowContext(clipboard: "hello\nworld")
        let searchReport = search.run(searchSteps)
        check(
            search.opener.opened.map(\.absoluteString)
                == ["https://www.google.com/search?q=site%3Aexample.com%20hello%20world"],
            "a workflow encodes only the text it substitutes",
            failures: &failures
        )
        check(
            searchReport.outcome == .sent && !searchReport.didStop
                && searchReport.lines.count == searchSteps.count,
            "a workflow that opened a URL counts as a switch",
            failures: &failures
        )

        let empty = WorkflowContext(clipboard: nil)
        let emptyReport = empty.run(searchSteps)
        check(
            empty.opener.opened.isEmpty && emptyReport.outcome == .ignored
                && emptyReport.didStop && empty.reporter.messages.count == 1,
            "an empty clipboard stops the workflow and reports it once",
            failures: &failures
        )

        let optional = WorkflowContext(clipboard: nil)
        _ = optional.run([
            .clipboard(required: false),
            .template("fixed text"),
            .copy
        ])
        check(
            optional.pasteboard.written == ["fixed text"],
            "an optional clipboard step lets a fixed-text workflow through",
            failures: &failures
        )

        let selection = WorkflowContext(clipboard: "on the clipboard")
        _ = selection.run(searchSteps, providedText: "  from the selection  ")
        check(
            selection.opener.opened.first?.absoluteString
                == "https://www.google.com/search?q=site%3Aexample.com%20from%20the%20selection",
            "a Services selection wins over the clipboard",
            failures: &failures
        )

        let handOff = WorkflowContext(clipboard: "note this")
        let handOffReport = handOff.run([
            .clipboard(required: true),
            .copy,
            .delay(milliseconds: 250),
            .app(bundleIdentifier: "com.anthropic.claudefordesktop", mode: .activate)
        ])
        check(
            handOff.pasteboard.written == ["note this"]
                && handOff.workspace.openedBundleIdentifiers == ["com.anthropic.claudefordesktop"]
                && handOffReport.outcome == .sent,
            "a hand-off copies the text, waits, then brings the app forward",
            failures: &failures
        )

        // MARK: Overflow

        let long = String(repeating: "x", count: 500)
        let stops = WorkflowContext(clipboard: long)
        let stopReport = stops.run([
            .clipboard(required: true),
            .openURL(
                template: "https://example.com/?q={{text}}",
                maximumLength: 100,
                whenTooLong: .stop
            )
        ])
        check(
            stops.opener.opened.isEmpty && stopReport.didStop,
            "text over the limit stops rather than opening half of it",
            failures: &failures
        )

        let shortens = WorkflowContext(clipboard: long)
        _ = shortens.run([
            .clipboard(required: true),
            .openURL(
                template: "https://example.com/?q={{text}}",
                maximumLength: 100,
                whenTooLong: .truncate
            )
        ])
        check(
            shortens.opener.opened.first?.absoluteString.hasSuffix("%E2%80%A6") == true,
            "shortening marks the cut inside the URL too",
            failures: &failures
        )

        // MARK: Guards

        let scheme = WorkflowContext(clipboard: "anything")
        let schemeReport = scheme.run([
            .openURL(template: "ftp://example.com/{{text}}", maximumLength: 100, whenTooLong: .stop)
        ])
        check(
            scheme.opener.opened.isEmpty && schemeReport.didStop,
            "the runner re-checks the scheme allow-list the validator already checked",
            failures: &failures
        )

        let unanswered = WorkflowContext(clipboard: "anything", answer: nil)
        let unansweredReport = unanswered.run([
            .ask(prompt: "What?", prefill: false),
            .copy
        ])
        check(
            unanswered.pasteboard.written.isEmpty && unansweredReport.didStop,
            "a cancelled question stops the workflow",
            failures: &failures
        )

        let answered = WorkflowContext(clipboard: nil, answer: "typed in")
        _ = answered.run([.ask(prompt: "What?", prefill: false), .copy])
        check(
            answered.pasteboard.written == ["typed in"],
            "an answered question becomes the workflow's text",
            failures: &failures
        )

        let missingApp = WorkflowContext(clipboard: "x")
        check(
            missingApp.run([.app(bundleIdentifier: "", mode: .activate)]).didStop,
            "a step with no application set stops rather than guessing",
            failures: &failures
        )

        // MARK: Previewing

        let preview = WorkflowContext(clipboard: "hello")
        let plan = preview.runner.plan(
            Workflow(steps: searchSteps),
            for: makeWorkflowShortcut(searchSteps)
        )
        check(
            plan.lines.count == searchSteps.count
                && preview.opener.opened.isEmpty
                && preview.pasteboard.written.isEmpty,
            "a preview resolves every step without doing any of them",
            failures: &failures
        )

        // MARK: Switching modes

        let frontmost = FakeRunningApplication(isActive: true, isHidden: false)
        let frontmostSwitcher = ApplicationSwitcher(
            workspace: FakeWorkspace(applications: [frontmost])
        )
        check(
            frontmostSwitcher.perform(
                bundleIdentifier: "com.example.target",
                name: "Target",
                mode: .activate,
                launchIfNeeded: true,
                activateAllWindows: true
            ) == .ignored && frontmost.hideCount == 0,
            "activating an app that is already in front leaves it alone",
            failures: &failures
        )
        check(
            frontmostSwitcher.perform(
                bundleIdentifier: "com.example.target",
                name: "Target",
                mode: .toggle,
                launchIfNeeded: true,
                activateAllWindows: true
            ) == .hidden && frontmost.hideCount == 1,
            "toggling an app that is in front hides it",
            failures: &failures
        )

        let background = FakeRunningApplication(isActive: false, isHidden: false)
        let backgroundWorkspace = FakeWorkspace(applications: [background])
        let backgroundSwitcher = ApplicationSwitcher(workspace: backgroundWorkspace)
        check(
            backgroundSwitcher.perform(
                bundleIdentifier: "com.example.target",
                name: "Target",
                mode: .hide,
                launchIfNeeded: true,
                activateAllWindows: true
            ) == .hidden && background.hideCount == 1
                && backgroundWorkspace.openedBundleIdentifiers.isEmpty,
            "hiding never launches anything",
            failures: &failures
        )

        let stopped = FakeWorkspace(applications: [])
        check(
            ApplicationSwitcher(workspace: stopped).perform(
                bundleIdentifier: "com.example.target",
                name: "Target",
                mode: .hide,
                launchIfNeeded: true,
                activateAllWindows: true
            ) == .ignored && stopped.openedBundleIdentifiers.isEmpty,
            "hiding an app that is not running does nothing",
            failures: &failures
        )

        // MARK: Bookkeeping

        let bookkeeping = makeWorkflowShortcut(searchSteps)
        check(
            bookkeeping.statisticsKey == "workflow:flow",
            "a workflow is counted under its own key",
            failures: &failures
        )
        check(
            bookkeeping.subtitle == "Clipboard → Join into one line → Text → …",
            "a workflow row summarises its steps",
            failures: &failures
        )
        check(
            makeWorkflowShortcut([
                .copy,
                .app(bundleIdentifier: "com.apple.finder", mode: .activate)
            ]).iconBundleIdentifier == "com.apple.finder",
            "a workflow borrows the icon of the first app it names",
            failures: &failures
        )

        // MARK: Converting

        let converted = makeAction(
            destination: .handOff(bundleIdentifier: "com.anthropic.claudefordesktop"),
            acceptsSelection: true
        ).asWorkflow()
        check(
            converted.steps == [
                .clipboard(required: true),
                .copy,
                .app(bundleIdentifier: "com.anthropic.claudefordesktop", mode: .activate)
            ] && converted.acceptsSelection,
            "a hand-off action converts to copy-then-activate",
            failures: &failures
        )
        expect("a converted action still validates", failures: &failures) {
            try ConfigurationValidator.validate(
                makeConfiguration(
                    makeWorkflowShortcut(
                        makeAction(template: "Explain: {{text}}").asWorkflow().steps
                    )
                )
            )
        }

        return failures
    }

    private static func makeWorkflowShortcut(
        _ steps: [WorkflowStep],
        id: String = "flow",
        bundleIdentifier: String = "",
        acceptsSelection: Bool = false
    ) -> ShortcutDefinition {
        ShortcutDefinition(
            id: id,
            name: "Flow",
            bundleIdentifier: bundleIdentifier,
            key: "j",
            modifiers: [.option],
            enabled: true,
            launchIfNeeded: true,
            action: .workflow(Workflow(steps: steps, acceptsSelection: acceptsSelection))
        )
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

private final class FakePasteboard: PasteboardAccess {
    var contents: String?
    var written: [String] = []

    init(contents: String?) {
        self.contents = contents
    }

    func readString() -> String? { contents }

    func write(_ text: String) {
        written.append(text)
        contents = text
    }
}

private final class FakeURLOpener: URLOpening {
    var opened: [URL] = []

    func open(_ url: URL) {
        opened.append(url)
    }
}

private final class FakeReporter: ActionReporting {
    var messages: [String] = []

    func report(_ message: String) {
        messages.append(message)
    }
}

/// One runner wired to fakes, so a check can assert on what it tried to do.
private struct ActionContext {
    let pasteboard: FakePasteboard
    let opener = FakeURLOpener()
    let workspace = FakeWorkspace(applications: [])
    let reporter = FakeReporter()
    let runner: ActionRunner

    init(clipboard: String?) {
        pasteboard = FakePasteboard(contents: clipboard)
        runner = ActionRunner(
            pasteboard: pasteboard,
            opener: opener,
            workspace: workspace,
            reporter: reporter
        )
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

/// Answers a workflow's `ask` step without a window.
private final class FakeTextPrompt: TextPrompting {
    let answer: String?
    var questions: [String] = []

    init(answer: String?) {
        self.answer = answer
    }

    func requestText(prompt: String, defaultText: String) -> String? {
        questions.append(prompt)
        return answer
    }
}

/// One workflow runner wired to fakes, so a check can assert on what it tried
/// to do. Waits run inline — there is no run loop to come back to here.
private struct WorkflowContext {
    let pasteboard: FakePasteboard
    let opener = FakeURLOpener()
    let workspace: FakeWorkspace
    let reporter = FakeReporter()
    let prompt: FakeTextPrompt
    let runner: WorkflowRunner

    init(
        clipboard: String?,
        answer: String? = nil,
        applications: [RunningApplicationControlling] = []
    ) {
        pasteboard = FakePasteboard(contents: clipboard)
        workspace = FakeWorkspace(applications: applications)
        prompt = FakeTextPrompt(answer: answer)
        runner = WorkflowRunner(
            pasteboard: pasteboard,
            opener: opener,
            switcher: ApplicationSwitcher(workspace: workspace),
            reporter: reporter,
            prompt: prompt,
            schedule: WorkflowRunner.immediateScheduler
        )
    }

    func run(_ steps: [WorkflowStep], providedText: String? = nil) -> WorkflowReport {
        var report: WorkflowReport?
        runner.run(
            Workflow(steps: steps),
            for: ShortcutDefinition(
                id: "flow",
                name: "Flow",
                bundleIdentifier: "",
                key: "j",
                modifiers: [.option],
                enabled: true,
                launchIfNeeded: true,
                action: .workflow(Workflow(steps: steps))
            ),
            providedText: providedText
        ) { report = $0 }
        return report ?? WorkflowReport(
            lines: [],
            text: "",
            outcome: .ignored,
            stoppedReason: "the workflow never finished"
        )
    }
}
