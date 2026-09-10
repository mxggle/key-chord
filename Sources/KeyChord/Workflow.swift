import Foundation

/// Limits every workflow is validated against before a hot key registers.
///
/// A workflow is hand-editable JSON that can open URLs and move text around,
/// so the caps are part of the file format rather than a UI convenience: the
/// validator enforces them at load, and the editor only mirrors them.
enum WorkflowLimits {
    /// Short on purpose. A chord that fires twenty steps is already past the
    /// point where a person can predict what it does.
    static let maximumSteps = 20
    static let maximumTemplateLength = 2000
    static let maximumTextLength = 20_000
    static let defaultTextLimit = 4000
    static let maximumDelayMilliseconds = 5000
    static let maximumPromptLength = 200
}

/// A rewrite applied to the workflow's text.
///
/// Literal only — there is deliberately no regular expression here. A pattern
/// from a hand-edited config would run on the main thread with no way to time
/// it out, and one catastrophic backtrack would freeze every hot key.
enum TextTransform: Codable, Equatable, Sendable {
    case trim
    case lowercase
    case uppercase
    case titleCase
    /// Newlines collapse to spaces — what a URL or a chat box usually wants.
    case singleLine
    case collapseWhitespace
    case replace(find: String, replacement: String)
    case truncate(limit: Int)

    enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case trim
        case lowercase
        case uppercase
        case titleCase
        case singleLine
        case collapseWhitespace
        case replace
        case truncate

        var id: String { rawValue }

        var title: String {
            switch self {
            case .trim: "Trim whitespace"
            case .lowercase: "Lowercase"
            case .uppercase: "Uppercase"
            case .titleCase: "Capitalize Words"
            case .singleLine: "Join into one line"
            case .collapseWhitespace: "Collapse spaces"
            case .replace: "Find and replace"
            case .truncate: "Shorten to a limit"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .trim: .trim
        case .lowercase: .lowercase
        case .uppercase: .uppercase
        case .titleCase: .titleCase
        case .singleLine: .singleLine
        case .collapseWhitespace: .collapseWhitespace
        case .replace: .replace
        case .truncate: .truncate
        }
    }

    /// A value of `kind` with sensible starting fields, for the step editor's
    /// kind picker.
    static func make(_ kind: Kind) -> TextTransform {
        switch kind {
        case .trim: .trim
        case .lowercase: .lowercase
        case .uppercase: .uppercase
        case .titleCase: .titleCase
        case .singleLine: .singleLine
        case .collapseWhitespace: .collapseWhitespace
        case .replace: .replace(find: "", replacement: "")
        case .truncate: .truncate(limit: WorkflowLimits.defaultTextLimit)
        }
    }

    var title: String {
        switch self {
        case .replace(let find, _) where !find.isEmpty:
            "Replace \"\(find)\""
        case .truncate(let limit):
            "Shorten to \(limit)"
        default:
            kind.title
        }
    }

    func apply(to text: String) -> String {
        switch self {
        case .trim:
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .lowercase:
            return text.lowercased()
        case .uppercase:
            return text.uppercased()
        case .titleCase:
            return text.capitalized
        case .singleLine:
            return text
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        case .collapseWhitespace:
            return text
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
        case .replace(let find, let replacement):
            guard !find.isEmpty else { return text }
            return text.replacingOccurrences(of: find, with: replacement)
        case .truncate(let limit):
            return ActionTemplate.truncate(text, to: limit)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case transform
        case find
        case replacement
        case limit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .transform) {
        case .trim: self = .trim
        case .lowercase: self = .lowercase
        case .uppercase: self = .uppercase
        case .titleCase: self = .titleCase
        case .singleLine: self = .singleLine
        case .collapseWhitespace: self = .collapseWhitespace
        case .replace:
            self = .replace(
                find: try container.decode(String.self, forKey: .find),
                replacement: try container.decodeIfPresent(
                    String.self,
                    forKey: .replacement
                ) ?? ""
            )
        case .truncate:
            self = .truncate(limit: try container.decode(Int.self, forKey: .limit))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .transform)
        switch self {
        case .replace(let find, let replacement):
            try container.encode(find, forKey: .find)
            try container.encode(replacement, forKey: .replacement)
        case .truncate(let limit):
            try container.encode(limit, forKey: .limit)
        default:
            break
        }
    }
}

/// What a workflow does with text that is longer than a URL step allows.
enum OverflowPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Beep, log, and go no further. The default: a URL built from half a
    /// document is worse than no URL at all.
    case stop
    /// Cut on a character boundary and mark the cut with `…`.
    case truncate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stop: "Stop the workflow"
        case .truncate: "Shorten the text"
        }
    }
}

/// How an app step treats the app it names.
///
/// `activate` and `toggle` launch the app when it is not running — that is what
/// a chord aimed at an app means. `hide` never launches anything.
enum AppStepMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case activate
    case toggle
    case hide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .activate: "Bring to front"
        case .toggle: "Bring to front, or hide if it is already"
        case .hide: "Hide"
        }
    }

    var shortTitle: String {
        switch self {
        case .activate: "Activate"
        case .toggle: "Toggle"
        case .hide: "Hide"
        }
    }
}

/// One step of a workflow.
///
/// Every case is something macOS hands over without a permission prompt: the
/// clipboard, KeyChord's own window, an allow-listed URL, and Launch Services
/// activation. There is no case that reads another app's state, and adding one
/// would cost the product its zero-permission claim.
enum WorkflowStep: Codable, Equatable, Sendable {
    /// Read the clipboard into the workflow's text.
    case clipboard(required: Bool)
    /// Ask for text in KeyChord's own panel — no permission, unlike reading a
    /// selection out of the frontmost app.
    case ask(prompt: String, prefill: Bool)
    /// Replace the text with a template, `{{text}}` standing for what is there.
    case template(String)
    case transform(TextTransform)
    /// Put the text on the clipboard.
    case copy
    /// Open a URL built from a template.
    case openURL(template: String, maximumLength: Int, whenTooLong: OverflowPolicy)
    case app(bundleIdentifier: String, mode: AppStepMode)
    /// Wait, so an app that was just asked to come forward has time to.
    case delay(milliseconds: Int)

    enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case clipboard
        case ask
        case template
        case transform
        case copy
        case openURL
        case app
        case delay

        var id: String { rawValue }

        var title: String {
            switch self {
            case .clipboard: "Read Clipboard"
            case .ask: "Ask Me for Text"
            case .template: "Write Text"
            case .transform: "Change the Text"
            case .copy: "Copy to Clipboard"
            case .openURL: "Open a URL"
            case .app: "Switch to an App"
            case .delay: "Wait"
            }
        }

        var summary: String {
            switch self {
            case .clipboard: "Start from whatever you last copied."
            case .ask: "Type the text in a small KeyChord panel."
            case .template: "Wrap the text in a prompt or a note of your own."
            case .transform: "Trim, case, join lines, find and replace, shorten."
            case .copy: "Leave the result on the clipboard, ready to paste."
            case .openURL: "Send the text to a site or an app's URL scheme."
            case .app: "Bring an app forward, or hide it."
            case .delay: "Give the app you just opened a moment."
            }
        }

        var symbol: String {
            switch self {
            case .clipboard: "doc.on.clipboard"
            case .ask: "questionmark.bubble"
            case .template: "text.quote"
            case .transform: "textformat"
            case .copy: "doc.on.doc"
            case .openURL: "globe"
            case .app: "macwindow"
            case .delay: "clock"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .clipboard: .clipboard
        case .ask: .ask
        case .template: .template
        case .transform: .transform
        case .copy: .copy
        case .openURL: .openURL
        case .app: .app
        case .delay: .delay
        }
    }

    /// A blank step of `kind`, for the Add Step menu.
    static func make(_ kind: Kind) -> WorkflowStep {
        switch kind {
        case .clipboard: .clipboard(required: true)
        case .ask: .ask(prompt: "What should KeyChord send?", prefill: false)
        case .template: .template("{{text}}")
        case .transform: .transform(.trim)
        case .copy: .copy
        case .openURL:
            .openURL(
                template: "https://www.google.com/search?q={{text}}",
                maximumLength: WorkflowLimits.defaultTextLimit,
                whenTooLong: .stop
            )
        case .app: .app(bundleIdentifier: "", mode: .activate)
        case .delay: .delay(milliseconds: 250)
        }
    }

    var symbol: String { kind.symbol }

    /// The one-line label a step shows in the editor and in a workflow summary.
    var title: String {
        switch self {
        case .clipboard(let required):
            return required ? "Read Clipboard" : "Read Clipboard (optional)"
        case .ask(let prompt, _):
            return prompt.isEmpty ? "Ask Me for Text" : "Ask: \(prompt)"
        case .template:
            return "Write Text"
        case .transform(let transform):
            return transform.title
        case .copy:
            return "Copy to Clipboard"
        case .openURL(let template, _, _):
            return "Open \(WorkflowStep.host(of: template))"
        case .app(let bundleIdentifier, let mode):
            let name = WorkflowStep.appName(for: bundleIdentifier)
            return "\(mode.shortTitle) \(name)"
        case .delay(let milliseconds):
            return "Wait \(milliseconds) ms"
        }
    }

    /// The compact form used in a shortcut row's subtitle.
    var badge: String {
        switch self {
        case .clipboard: "Clipboard"
        case .ask: "Ask"
        case .template: "Text"
        case .transform(let transform): transform.kind.title
        case .copy: "Copy"
        case .openURL(let template, _, _): WorkflowStep.host(of: template)
        case .app(let bundleIdentifier, let mode):
            "\(mode.shortTitle) \(WorkflowStep.appName(for: bundleIdentifier))"
        case .delay: "Wait"
        }
    }

    /// Steps that leave something behind: opening, copying, switching. Used to
    /// tell a workflow that did nothing from one that did.
    var hasSideEffect: Bool {
        switch self {
        case .copy, .openURL, .app: true
        case .clipboard, .ask, .template, .transform, .delay: false
        }
    }

    static func host(of template: String) -> String {
        guard let url = ActionTemplate.renderURL(template, text: "keychord") else {
            return "a URL"
        }
        return url.host ?? url.scheme ?? "a URL"
    }

    /// The trailing component of a bundle identifier, which is close enough to
    /// an app's name for a one-line label and needs no Launch Services lookup.
    static func appName(for bundleIdentifier: String) -> String {
        guard let last = bundleIdentifier.split(separator: ".").last,
              !last.isEmpty else {
            return "an app"
        }
        return String(last)
    }

    private enum CodingKeys: String, CodingKey {
        case step
        case required
        case prompt
        case prefill
        case text
        case url
        case maximumLength
        case whenTooLong
        case bundleIdentifier
        case mode
        case milliseconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .step) {
        case .clipboard:
            self = .clipboard(
                required: try container.decodeIfPresent(Bool.self, forKey: .required) ?? true
            )
        case .ask:
            self = .ask(
                prompt: try container.decode(String.self, forKey: .prompt),
                prefill: try container.decodeIfPresent(Bool.self, forKey: .prefill) ?? false
            )
        case .template:
            self = .template(try container.decode(String.self, forKey: .text))
        case .transform:
            // Decoded from the same container so a step stays one flat object
            // in the file rather than nesting under a synthesized key.
            self = .transform(try TextTransform(from: decoder))
        case .copy:
            self = .copy
        case .openURL:
            self = .openURL(
                template: try container.decode(String.self, forKey: .url),
                maximumLength: try container.decodeIfPresent(
                    Int.self,
                    forKey: .maximumLength
                ) ?? WorkflowLimits.defaultTextLimit,
                whenTooLong: try container.decodeIfPresent(
                    OverflowPolicy.self,
                    forKey: .whenTooLong
                ) ?? .stop
            )
        case .app:
            self = .app(
                bundleIdentifier: try container.decode(String.self, forKey: .bundleIdentifier),
                mode: try container.decodeIfPresent(AppStepMode.self, forKey: .mode) ?? .activate
            )
        case .delay:
            self = .delay(milliseconds: try container.decode(Int.self, forKey: .milliseconds))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .step)
        switch self {
        case .clipboard(let required):
            try container.encode(required, forKey: .required)
        case .ask(let prompt, let prefill):
            try container.encode(prompt, forKey: .prompt)
            try container.encode(prefill, forKey: .prefill)
        case .template(let text):
            try container.encode(text, forKey: .text)
        case .transform(let transform):
            try transform.encode(to: encoder)
        case .copy:
            break
        case .openURL(let template, let maximumLength, let whenTooLong):
            try container.encode(template, forKey: .url)
            try container.encode(maximumLength, forKey: .maximumLength)
            try container.encode(whenTooLong, forKey: .whenTooLong)
        case .app(let bundleIdentifier, let mode):
            try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
            try container.encode(mode, forKey: .mode)
        case .delay(let milliseconds):
            try container.encode(milliseconds, forKey: .milliseconds)
        }
    }
}

/// A chord that runs a short list of steps over one piece of text.
///
/// Linear on purpose: no branches, no loops, no variables beyond the single
/// text the steps pass along. That is the whole difference between this and a
/// scripting language, and it is what keeps a workflow something you can read
/// off the screen and predict before you press the chord.
struct Workflow: Codable, Equatable, Sendable {
    var steps: [WorkflowStep]
    /// Whether this workflow can also be invoked from the Services menu, where
    /// macOS hands over the frontmost app's selection with no permission. At
    /// most one shortcut in a configuration may hold it.
    var acceptsSelection: Bool

    init(steps: [WorkflowStep], acceptsSelection: Bool = false) {
        self.steps = steps
        self.acceptsSelection = acceptsSelection
    }

    private enum CodingKeys: String, CodingKey {
        case steps
        case acceptsSelection
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        steps = try container.decode([WorkflowStep].self, forKey: .steps)
        acceptsSelection = try container.decodeIfPresent(
            Bool.self,
            forKey: .acceptsSelection
        ) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(steps, forKey: .steps)
        if acceptsSelection {
            try container.encode(acceptsSelection, forKey: .acceptsSelection)
        }
    }

    /// "Clipboard → Text → chatgpt.com", for a one-line row subtitle.
    var summary: String {
        guard !steps.isEmpty else { return "No steps yet" }
        let badges = steps.map(\.badge)
        let shown = badges.prefix(3).joined(separator: " → ")
        return badges.count > 3 ? "\(shown) → …" : shown
    }

    /// The app a workflow row borrows its icon from: the first app it names,
    /// so a hand-off workflow looks like the app it hands to.
    var iconBundleIdentifier: String? {
        for step in steps {
            if case .app(let bundleIdentifier, _) = step, !bundleIdentifier.isEmpty {
                return bundleIdentifier
            }
        }
        return nil
    }

    /// Every app a workflow touches, for the editor's "apps used" hints.
    var bundleIdentifiers: [String] {
        steps.compactMap { step in
            guard case .app(let bundleIdentifier, _) = step,
                  !bundleIdentifier.isEmpty else { return nil }
            return bundleIdentifier
        }
    }
}

extension SendTextAction {
    /// The workflow that does what this action does.
    ///
    /// Text actions predate workflows and stay in the file format, but every
    /// one of them is expressible as three steps or fewer, which is what lets
    /// the editor take one over instead of growing a second editor for it.
    /// The one thing that does not carry over is the action's automatic
    /// hand-off on overflow: a workflow says what it does out loud, so the
    /// choice becomes a visible `whenTooLong` on the URL step.
    func asWorkflow() -> Workflow {
        var steps: [WorkflowStep] = []
        if source == .clipboard {
            steps.append(.clipboard(required: true))
        }
        if template != ActionTemplate.placeholder || source == .none {
            steps.append(.template(template))
        }
        switch destination {
        case .url(let urlTemplate):
            steps.append(
                .openURL(
                    template: urlTemplate,
                    maximumLength: maximumLength,
                    whenTooLong: .stop
                )
            )
        case .handOff(let bundleIdentifier):
            steps.append(.copy)
            steps.append(.app(bundleIdentifier: bundleIdentifier, mode: .activate))
        }
        return Workflow(steps: steps, acceptsSelection: acceptsSelection)
    }
}
