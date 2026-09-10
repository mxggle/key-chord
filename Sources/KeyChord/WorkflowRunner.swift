import AppKit
import Foundation

/// Asks the user for a line of text.
///
/// A protocol so the runner stays testable, and so the command line can refuse
/// the step instead of trying to open a window it does not have.
protocol TextPrompting: AnyObject {
    func requestText(prompt: String, defaultText: String) -> String?
}

/// KeyChord's own input panel.
///
/// Showing a window belonging to this app needs no permission — unlike reading
/// the frontmost app's selection, which is the whole reason this step exists.
final class PanelTextPrompt: TextPrompting {
    func requestText(prompt: String, defaultText: String) -> String? {
        // Synchronous by design: a workflow step blocks on the answer, and the
        // runner only ever runs on the main thread.
        MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.messageText = prompt.isEmpty ? AppInfo.name : prompt
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Cancel")

            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.stringValue = defaultText
            field.placeholderString = "Text"
            alert.accessoryView = field
            alert.window.initialFirstResponder = field

            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            return field.stringValue
        }
    }
}

/// The stand-in used when there is no window to ask in — `--run-action` and the
/// self-tests. Refusing is the honest answer; guessing text would be worse.
final class UnavailableTextPrompt: TextPrompting {
    func requestText(prompt: String, defaultText: String) -> String? { nil }
}

/// What a workflow did, or would do.
///
/// `lines` is the same list in both cases, which is what makes the editor's
/// preview trustworthy: it is produced by the runner itself, not by a second
/// description of what the runner is believed to do.
struct WorkflowReport: Equatable {
    var lines: [String]
    var text: String
    var outcome: SwitchOutcome
    var stoppedReason: String?

    var didStop: Bool { stoppedReason != nil }
}

/// Runs a workflow: one piece of text, carried through a list of steps.
///
/// Every side effect goes through the same collaborators the rest of the app
/// uses — the pasteboard, `NSWorkspace.open`, `ApplicationSwitcher` — so a
/// workflow can do exactly what a chord could already do, in sequence, and
/// nothing more.
final class WorkflowRunner {
    /// How a `delay` step waits. The app schedules on the main queue so the UI
    /// keeps running; the command line sleeps, because it is about to exit.
    typealias Scheduler = (Int, @escaping () -> Void) -> Void

    static func mainQueueScheduler(_ milliseconds: Int, _ work: @escaping () -> Void) {
        // The runner is a main-thread-only object, so the rest of the workflow
        // is safe to hand back to the main queue — which insists on a
        // `@Sendable` closure it cannot prove this one to be.
        let rest = MainThreadOnly(work)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) {
            rest.value()
        }
    }

    /// Sleeps in place. `--run-action` has no run loop to come back to and is
    /// about to exit anyway.
    static func blockingScheduler(_ milliseconds: Int, _ work: @escaping () -> Void) {
        Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
        work()
    }

    /// Runs the rest of the workflow immediately. Used by the self-tests.
    static func immediateScheduler(_ milliseconds: Int, _ work: @escaping () -> Void) {
        work()
    }

    private struct MainThreadOnly<Value>: @unchecked Sendable {
        let value: Value

        init(_ value: Value) {
            self.value = value
        }
    }

    private let pasteboard: PasteboardAccess
    private let opener: URLOpening
    private let switcher: ApplicationSwitcher
    private let reporter: ActionReporting
    private let prompt: TextPrompting
    private let schedule: Scheduler

    init(
        pasteboard: PasteboardAccess = SystemPasteboard(),
        opener: URLOpening = SystemURLOpener(),
        switcher: ApplicationSwitcher = ApplicationSwitcher(),
        reporter: ActionReporting = BeepReporter(),
        prompt: TextPrompting = PanelTextPrompt(),
        schedule: @escaping Scheduler = WorkflowRunner.mainQueueScheduler
    ) {
        self.pasteboard = pasteboard
        self.opener = opener
        self.switcher = switcher
        self.reporter = reporter
        self.prompt = prompt
        self.schedule = schedule
    }

    private enum Mode {
        /// Do it.
        case run
        /// Describe it. Nothing is opened, copied or activated, and a step that
        /// would ask for text says so instead of asking.
        case plan
    }

    private enum StepResult {
        case proceed
        case stop(String)
    }

    private final class State {
        var text: String
        /// A Services selection, until a capture step consumes it. The user
        /// picked this workflow from a menu with text selected, which is a
        /// stronger signal than whatever happens to be on the clipboard — so
        /// the first clipboard step yields to it rather than overwriting it.
        var unconsumedSelection: String?
        var lines: [String] = []
        var outcome: SwitchOutcome = .ignored

        init(text: String, selection: String?) {
            self.text = text
            unconsumedSelection = selection
        }
    }

    /// Runs `workflow`, calling `completion` when the last step finishes — which
    /// in the app is never before this returns.
    ///
    /// The first step is handed to the scheduler rather than run inline: a chord
    /// press arrives inside a Carbon event handler, which is no place to open the
    /// modal panel an `ask` step needs or to sit through a wait. The command line
    /// and the self-tests inject schedulers that run inline, so both stay
    /// synchronous.
    func run(
        _ workflow: Workflow,
        for shortcut: ShortcutDefinition,
        providedText: String? = nil,
        completion: ((WorkflowReport) -> Void)? = nil
    ) {
        let selection = Self.seed(providedText)
        let state = State(text: selection ?? "", selection: selection)
        let steps = workflow.steps[...]
        schedule(0) { [weak self] in
            self?.advance(
                steps,
                state: state,
                shortcut: shortcut,
                mode: .run,
                completion: completion
            )
        }
    }

    /// Resolves the workflow without doing any of it. Backs both the editor's
    /// preview and `--run-action --dry-run`.
    func plan(
        _ workflow: Workflow,
        for shortcut: ShortcutDefinition,
        providedText: String? = nil
    ) -> WorkflowReport {
        let selection = Self.seed(providedText)
        let state = State(text: selection ?? "", selection: selection)
        var report: WorkflowReport?
        advance(
            workflow.steps[...],
            state: state,
            shortcut: shortcut,
            mode: .plan,
            completion: { report = $0 }
        )
        // A plan never reaches the scheduler, so the completion has already run.
        return report ?? WorkflowReport(
            lines: state.lines,
            text: state.text,
            outcome: state.outcome,
            stoppedReason: nil
        )
    }

    /// A Services selection arrives with whatever whitespace surrounded it;
    /// trimming here keeps a stray newline out of every later step.
    private static func seed(_ providedText: String?) -> String? {
        guard let trimmed = providedText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return String(trimmed.prefix(WorkflowLimits.maximumTextLength))
    }

    private func advance(
        _ steps: ArraySlice<WorkflowStep>,
        state: State,
        shortcut: ShortcutDefinition,
        mode: Mode,
        completion: ((WorkflowReport) -> Void)?
    ) {
        var remaining = steps
        while let step = remaining.first {
            remaining = remaining.dropFirst()

            if case .delay(let milliseconds) = step {
                let capped = min(max(milliseconds, 0), WorkflowLimits.maximumDelayMilliseconds)
                state.lines.append("Wait \(capped) ms")
                guard mode == .run, capped > 0 else { continue }
                let rest = remaining
                schedule(capped) { [weak self] in
                    self?.advance(
                        rest,
                        state: state,
                        shortcut: shortcut,
                        mode: mode,
                        completion: completion
                    )
                }
                return
            }

            if case .stop(let reason) = execute(step, state: state, mode: mode) {
                if mode == .run {
                    reporter.report("\(shortcut.name): \(reason)")
                }
                state.lines.append("Stopped — \(reason)")
                completion?(
                    WorkflowReport(
                        lines: state.lines,
                        text: state.text,
                        outcome: state.outcome,
                        stoppedReason: reason
                    )
                )
                return
            }
        }

        completion?(
            WorkflowReport(
                lines: state.lines,
                text: state.text,
                outcome: state.outcome,
                stoppedReason: nil
            )
        )
    }

    private func execute(_ step: WorkflowStep, state: State, mode: Mode) -> StepResult {
        switch step {
        case .clipboard(let required):
            if let selection = state.unconsumedSelection {
                state.unconsumedSelection = nil
                state.text = selection
                state.lines.append("Used the selection → \(Self.excerpt(state.text))")
                return .proceed
            }
            let clipboard = pasteboard.readString()?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if clipboard.isEmpty {
                guard !required else {
                    return .stop("there was nothing on the clipboard to use.")
                }
                state.lines.append("Read the clipboard — it was empty")
                return .proceed
            }
            state.text = String(clipboard.prefix(WorkflowLimits.maximumTextLength))
            state.lines.append("Read the clipboard → \(Self.excerpt(state.text))")
            return .proceed

        case .ask(let question, let prefill):
            guard mode == .run else {
                state.lines.append("Ask \"\(question)\" → you type this")
                if !prefill { state.text = "(your text)" }
                return .proceed
            }
            guard let answer = prompt.requestText(
                prompt: question,
                defaultText: prefill ? state.text : ""
            ) else {
                return .stop("no text was entered.")
            }
            let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .stop("no text was entered.")
            }
            state.text = String(trimmed.prefix(WorkflowLimits.maximumTextLength))
            state.lines.append("Asked \"\(question)\" → \(Self.excerpt(state.text))")
            return .proceed

        case .template(let template):
            state.text = String(
                ActionTemplate.render(template, text: state.text)
                    .prefix(WorkflowLimits.maximumTextLength)
            )
            state.lines.append("Wrote the text → \(Self.excerpt(state.text))")
            return .proceed

        case .transform(let transform):
            state.text = transform.apply(to: state.text)
            state.lines.append("\(transform.title) → \(Self.excerpt(state.text))")
            return .proceed

        case .copy:
            guard !state.text.isEmpty else {
                return .stop("there was no text to copy.")
            }
            if mode == .run {
                pasteboard.write(state.text)
                state.outcome = .sent
            }
            state.lines.append("Copied to the clipboard → \(Self.excerpt(state.text))")
            return .proceed

        case .openURL(let template, let maximumLength, let whenTooLong):
            var text = state.text
            if text.count > maximumLength {
                switch whenTooLong {
                case .stop:
                    return .stop(
                        "the text is \(text.count) characters, over the "
                            + "\(maximumLength) this URL step allows."
                    )
                case .truncate:
                    text = ActionTemplate.truncate(text, to: maximumLength)
                }
            }
            guard let url = ActionTemplate.renderURL(template, text: text) else {
                return .stop("its URL template did not resolve to a valid URL.")
            }
            // Checked again here even though the validator already checked it
            // at load: the config file is hand-editable, and opening a URL is
            // the one thing in this app that acts on someone else's intent.
            guard let scheme = url.scheme?.lowercased(),
                  ActionDestination.allowedSchemes.contains(scheme) else {
                return .stop("its URL uses a scheme KeyChord will not open.")
            }
            if mode == .run {
                NSLog("KeyChord workflow opening %@", url.scheme ?? "url")
                opener.open(url)
                state.outcome = .sent
            }
            state.lines.append("Opened \(Self.excerpt(url.absoluteString, limit: 72))")
            return .proceed

        case .app(let bundleIdentifier, let appMode):
            guard !bundleIdentifier.isEmpty else {
                return .stop("one of its steps has no application set.")
            }
            if mode == .run {
                let outcome = switcher.perform(
                    bundleIdentifier: bundleIdentifier,
                    name: WorkflowStep.appName(for: bundleIdentifier),
                    mode: appMode,
                    launchIfNeeded: true,
                    activateAllWindows: true
                )
                if state.outcome != .sent, outcome.countsAsSwitch {
                    state.outcome = outcome
                }
            }
            state.lines.append("\(appMode.shortTitle) \(bundleIdentifier)")
            return .proceed

        case .delay:
            // Handled by `advance`, which owns the scheduling.
            return .proceed
        }
    }

    /// One line of a preview: no newlines, no runaway length.
    private static func excerpt(_ text: String, limit: Int = 48) -> String {
        let flattened = text
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ⏎ ")
        guard flattened.count > limit else { return "\"\(flattened)\"" }
        return "\"\(flattened.prefix(limit))…\""
    }
}
