import Carbon
import Foundation

enum AppInfo {
    static let name = "KeyChord"
    static let version = "1.2.0"
    static let buildNumber = "5"
}

enum ShortcutModifier: String, Codable, CaseIterable, Sendable {
    case command
    case control
    case option
    case shift

    var carbonMask: UInt32 {
        switch self {
        case .command: UInt32(cmdKey)
        case .control: UInt32(controlKey)
        case .option: UInt32(optionKey)
        case .shift: UInt32(shiftKey)
        }
    }

    var symbol: String {
        switch self {
        case .command: "⌘"
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        }
    }
}


/// Where a text action gets the text it sends.
///
/// Deliberately short: KeyChord can only capture text macOS hands it without a
/// permission prompt. Reading the frontmost app's selection directly would need
/// Accessibility, so the selection arrives through the Services menu instead
/// (see `SendTextAction.acceptsSelection`) rather than through a source here.
enum TextSource: String, Codable, CaseIterable, Sendable {
    /// The current clipboard contents.
    case clipboard
    /// Nothing — the template is sent as written.
    case none
}

/// Where the rendered text goes.
enum ActionDestination: Codable, Equatable, Sendable {
    /// A URL template such as `https://chatgpt.com/?q={{text}}`.
    case url(String)
    /// Put the text on the clipboard and activate an app, leaving the paste to
    /// the user. The only way to reach an app that has neither a URL scheme nor
    /// a Service, and the fallback when a URL would be too long.
    case handOff(bundleIdentifier: String)

    /// Schemes a configuration file is allowed to open.
    ///
    /// `config.json` is hand-editable, so a URL in it is executable intent.
    /// An allow-list keeps a stray or hostile entry from reaching `file:`,
    /// `javascript:` or the `x-apple.systempreferences:` handlers.
    static let allowedSchemes: Set<String> = [
        "https", "chatgpt", "claude", "raycast", "shortcuts",
        "obsidian", "bear", "things", "readdle-spark", "x-devonthink"
    ]

    private enum CodingKeys: String, CodingKey {
        case kind
        case url
        case bundleIdentifier
    }

    private enum Kind: String, Codable {
        case url
        case handOff
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .url:
            self = .url(try container.decode(String.self, forKey: .url))
        case .handOff:
            self = .handOff(
                bundleIdentifier: try container.decode(String.self, forKey: .bundleIdentifier)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .url(let template):
            try container.encode(Kind.url, forKey: .kind)
            try container.encode(template, forKey: .url)
        case .handOff(let bundleIdentifier):
            try container.encode(Kind.handOff, forKey: .kind)
            try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
        }
    }
}

/// Capture some text, drop it into a template, send it somewhere.
struct SendTextAction: Codable, Equatable, Sendable {
    static let defaultMaximumLength = 4000
    static let maximumTemplateLength = 2000
    static let maximumAllowedLength = 20_000

    var source: TextSource
    /// Free text containing at most one `{{text}}` placeholder.
    var template: String
    var destination: ActionDestination
    /// Cap on the *captured* text, so the template's own instructions always
    /// survive. Text over the cap falls back to a hand-off where one is
    /// possible rather than being silently cut in half.
    var maximumLength: Int
    /// Whether this action can also be invoked from the Services menu, where
    /// macOS hands over the frontmost app's selection with no permission.
    var acceptsSelection: Bool

    init(
        source: TextSource,
        template: String,
        destination: ActionDestination,
        maximumLength: Int = SendTextAction.defaultMaximumLength,
        acceptsSelection: Bool = false
    ) {
        self.source = source
        self.template = template
        self.destination = destination
        self.maximumLength = maximumLength
        self.acceptsSelection = acceptsSelection
    }

    private enum CodingKeys: String, CodingKey {
        case source
        case template
        case destination
        case maximumLength
        case acceptsSelection
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decodeIfPresent(TextSource.self, forKey: .source) ?? .clipboard
        template = try container.decode(String.self, forKey: .template)
        destination = try container.decode(ActionDestination.self, forKey: .destination)
        maximumLength = try container.decodeIfPresent(
            Int.self,
            forKey: .maximumLength
        ) ?? Self.defaultMaximumLength
        acceptsSelection = try container.decodeIfPresent(
            Bool.self,
            forKey: .acceptsSelection
        ) ?? false
    }
}

/// What a chord does. Everything shipped before 1.3 is `.switchApp`, which is
/// why the field is optional in the file format and defaults to it on decode.
///
/// `.sendText` is the single-shot version of `.workflow` and stays in the
/// format so a configuration written against it keeps loading. New actions are
/// built as workflows, which can express the same thing in three steps.
enum ChordAction: Codable, Equatable, Sendable {
    case switchApp
    case sendText(SendTextAction)
    case workflow(Workflow)

    private enum CodingKeys: String, CodingKey {
        case kind
    }

    private enum Kind: String, Codable {
        case switchApp
        case sendText
        case workflow
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .switchApp:
            self = .switchApp
        case .sendText:
            // Decoded from the same keyed container so the JSON stays flat and
            // hand-editable, rather than nesting under a synthesized key.
            self = .sendText(try SendTextAction(from: decoder))
        case .workflow:
            self = .workflow(try Workflow(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .switchApp:
            try container.encode(Kind.switchApp, forKey: .kind)
        case .sendText(let action):
            try container.encode(Kind.sendText, forKey: .kind)
            try action.encode(to: encoder)
        case .workflow(let workflow):
            try container.encode(Kind.workflow, forKey: .kind)
            try workflow.encode(to: encoder)
        }
    }
}

struct ShortcutDefinition: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var bundleIdentifier: String
    var key: String
    var modifiers: [ShortcutModifier]
    var enabled: Bool
    var launchIfNeeded: Bool
    var hideWhenFrontmost: Bool
    var activateAllWindows: Bool
    var action: ChordAction

    init(
        id: String,
        name: String,
        bundleIdentifier: String,
        key: String,
        modifiers: [ShortcutModifier],
        enabled: Bool,
        launchIfNeeded: Bool,
        hideWhenFrontmost: Bool = true,
        activateAllWindows: Bool = true,
        action: ChordAction = .switchApp
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.key = key
        self.modifiers = modifiers
        self.enabled = enabled
        self.launchIfNeeded = launchIfNeeded
        self.hideWhenFrontmost = hideWhenFrontmost
        self.activateAllWindows = activateAllWindows
        self.action = action
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case bundleIdentifier
        case key
        case modifiers
        case enabled
        case launchIfNeeded
        case hideWhenFrontmost
        case activateAllWindows
        case action
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        key = try container.decode(String.self, forKey: .key)
        modifiers = try container.decode([ShortcutModifier].self, forKey: .modifiers)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        launchIfNeeded = try container.decode(Bool.self, forKey: .launchIfNeeded)
        hideWhenFrontmost = try container.decodeIfPresent(
            Bool.self,
            forKey: .hideWhenFrontmost
        ) ?? true
        activateAllWindows = try container.decodeIfPresent(
            Bool.self,
            forKey: .activateAllWindows
        ) ?? true
        action = try container.decodeIfPresent(ChordAction.self, forKey: .action) ?? .switchApp
    }

    /// Written by hand rather than synthesized so a plain app shortcut keeps
    /// round-tripping to exactly the JSON it had before actions existed.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encode(key, forKey: .key)
        try container.encode(modifiers, forKey: .modifiers)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(launchIfNeeded, forKey: .launchIfNeeded)
        try container.encode(hideWhenFrontmost, forKey: .hideWhenFrontmost)
        try container.encode(activateAllWindows, forKey: .activateAllWindows)
        if action != .switchApp {
            try container.encode(action, forKey: .action)
        }
    }

    var sendTextAction: SendTextAction? {
        switch action {
        case .switchApp, .workflow: nil
        case .sendText(let action): action
        }
    }

    var workflow: Workflow? {
        switch action {
        case .switchApp, .sendText: nil
        case .workflow(let workflow): workflow
        }
    }

    var isTextAction: Bool {
        sendTextAction != nil
    }

    var isWorkflow: Bool {
        workflow != nil
    }

    /// Whether the Services menu routes the frontmost app's selection here.
    /// Both action kinds can opt in; only one shortcut ever holds it, because
    /// macOS reads service entries from a static Info.plist.
    var acceptsSelection: Bool {
        switch action {
        case .switchApp: false
        case .sendText(let action): action.acceptsSelection
        case .workflow(let workflow): workflow.acceptsSelection
        }
    }

    /// The key this shortcut is counted under.
    ///
    /// App shortcuts keep using the bundle identifier, which outlives shortcut
    /// IDs. Actions and workflows have no single app to attribute a use to, so
    /// they are namespaced by shortcut ID — renaming one loses its history,
    /// which is the right trade for never colliding with a real bundle
    /// identifier.
    var statisticsKey: String {
        switch action {
        case .switchApp: bundleIdentifier
        case .sendText: "action:\(id)"
        case .workflow: "workflow:\(id)"
        }
    }

    /// The second line of a shortcut row: the bundle identifier for an app, a
    /// "where from → where to" summary for a text action, or the step chain
    /// for a workflow.
    var subtitle: String {
        if let workflow { return workflow.summary }
        guard let action = sendTextAction else { return bundleIdentifier }
        let origin = switch action.source {
        case .clipboard: "Clipboard"
        case .none: "Fixed text"
        }
        let target = switch action.destination {
        case .url(let template):
            ActionTemplate.renderURL(template, text: "keychord")?.host
                ?? ActionTemplate.renderURL(template, text: "keychord")?.scheme
                ?? "URL"
        case .handOff(let bundleIdentifier):
            bundleIdentifier
        }
        return "\(origin) → \(target)"
    }

    /// The app whose icon represents this shortcut, if any.
    var iconBundleIdentifier: String {
        if case .sendText(let action) = action,
           case .handOff(let bundleIdentifier) = action.destination {
            return bundleIdentifier
        }
        if let workflow, let identifier = workflow.iconBundleIdentifier {
            return identifier
        }
        return bundleIdentifier
    }

    var carbonModifiers: UInt32 {
        modifiers.reduce(0) { $0 | $1.carbonMask }
    }

    var displayShortcut: String {
        let order: [ShortcutModifier] = [.control, .option, .shift, .command]
        let symbols = order.filter(modifiers.contains).map(\.symbol).joined()
        return symbols + key.uppercased()
    }

    func usesHotKey(
        key candidateKey: String,
        modifiers candidateModifiers: [ShortcutModifier]
    ) -> Bool {
        !key.isEmpty
            && key.caseInsensitiveCompare(candidateKey) == .orderedSame
            && carbonModifiers == candidateModifiers.reduce(0) { $0 | $1.carbonMask }
    }
}

struct GeneralSettings: Codable, Equatable, Sendable {
    var showDockIcon: Bool
    var showMenuBarIcon: Bool
    var showShortcutsInMenu: Bool
    var recordUsageStatistics: Bool

    static let defaults = GeneralSettings(
        showDockIcon: true,
        showMenuBarIcon: true,
        showShortcutsInMenu: true,
        recordUsageStatistics: true
    )

    private enum CodingKeys: String, CodingKey {
        case showDockIcon
        case showMenuBarIcon
        case showShortcutsInMenu
        case recordUsageStatistics
    }

    init(
        showDockIcon: Bool,
        showMenuBarIcon: Bool = true,
        showShortcutsInMenu: Bool,
        recordUsageStatistics: Bool = true
    ) {
        self.showDockIcon = showDockIcon
        self.showMenuBarIcon = showMenuBarIcon
        self.showShortcutsInMenu = showShortcutsInMenu
        self.recordUsageStatistics = recordUsageStatistics
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showDockIcon = try container.decodeIfPresent(
            Bool.self,
            forKey: .showDockIcon
        ) ?? true
        showMenuBarIcon = try container.decodeIfPresent(
            Bool.self,
            forKey: .showMenuBarIcon
        ) ?? true
        showShortcutsInMenu = try container.decodeIfPresent(
            Bool.self,
            forKey: .showShortcutsInMenu
        ) ?? true
        recordUsageStatistics = try container.decodeIfPresent(
            Bool.self,
            forKey: .recordUsageStatistics
        ) ?? true
    }
}

struct SwitcherConfiguration: Codable, Equatable, Sendable {
    var version: Int
    var shortcuts: [ShortcutDefinition]
    var settings: GeneralSettings

    init(
        version: Int,
        shortcuts: [ShortcutDefinition],
        settings: GeneralSettings = .defaults
    ) {
        self.version = version
        self.shortcuts = shortcuts
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case shortcuts
        case settings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        shortcuts = try container.decode([ShortcutDefinition].self, forKey: .shortcuts)
        settings = try container.decodeIfPresent(
            GeneralSettings.self,
            forKey: .settings
        ) ?? .defaults
    }

    func shortcutUsing(
        key: String,
        modifiers: [ShortcutModifier],
        excludingID: String
    ) -> ShortcutDefinition? {
        shortcuts.first {
            $0.id != excludingID && $0.usesHotKey(key: key, modifiers: modifiers)
        }
    }
}

enum KeyCodeResolver {
    private static let keyCodes: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5,
        "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "l": 37, "j": 38, "'": 39, "k": 40,
        ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51,
        "escape": 53, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
        "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100,
        "f9": 101, "f11": 103, "f13": 105, "f16": 106, "f14": 107,
        "f10": 109, "f12": 111, "f15": 113, "home": 115,
        "pageup": 116, "forwarddelete": 117, "f4": 118, "end": 119,
        "f2": 120, "pagedown": 121, "f1": 122, "left": 123,
        "right": 124, "down": 125, "up": 126
    ]

    static func resolve(_ key: String) -> UInt32? {
        keyCodes[key.lowercased()]
    }

    static func key(for keyCode: UInt32) -> String? {
        keyCodes.first(where: { $0.value == keyCode })?.key
    }
}

enum ConfigurationError: LocalizedError, Equatable {
    case unsupportedVersion(Int)
    case tooManyShortcuts(Int)
    case invalidIdentifier(String)
    case duplicateIdentifier(String)
    case invalidName(String)
    case invalidBundleIdentifier(String)
    case missingHotKey(String)
    case unknownKey(String)
    case noModifiers(String)
    case duplicateHotKey(String)
    case invalidTemplate(String)
    case invalidActionURL(String)
    case unsupportedURLScheme(String)
    case invalidMaximumLength(String)
    case emptyWorkflow(String)
    case tooManySteps(String)
    case invalidWorkflowStep(workflow: String, step: Int, reason: String)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            "Unsupported configuration version: \(version)."
        case .tooManyShortcuts(let count):
            "Configuration contains \(count) shortcuts; the maximum is 100."
        case .invalidIdentifier(let id):
            "Invalid shortcut identifier: \(id)."
        case .duplicateIdentifier(let id):
            "Duplicate shortcut identifier: \(id)."
        case .invalidName(let name):
            "Invalid shortcut name: \(name)."
        case .invalidBundleIdentifier(let identifier):
            "Invalid bundle identifier: \(identifier)."
        case .missingHotKey(let name):
            "Set a keyboard shortcut for \(name) before enabling it."
        case .unknownKey(let key):
            "Unknown key: \(key)."
        case .noModifiers(let name):
            "Shortcut \(name) must use at least one modifier."
        case .duplicateHotKey(let shortcut):
            "Duplicate hot key: \(shortcut)."
        case .invalidTemplate(let name):
            "Action \(name) needs a template of 1 to \(SendTextAction.maximumTemplateLength) characters."
        case .invalidActionURL(let name):
            "Action \(name) does not produce a valid URL."
        case .unsupportedURLScheme(let scheme):
            "Unsupported URL scheme: \(scheme). Allowed: "
                + ActionDestination.allowedSchemes.sorted().joined(separator: ", ") + "."
        case .invalidMaximumLength(let name):
            "Action \(name) must cap its text between 1 and \(SendTextAction.maximumAllowedLength) characters."
        case .emptyWorkflow(let name):
            "Workflow \(name) has no steps yet."
        case .tooManySteps(let name):
            "Workflow \(name) has more than \(WorkflowLimits.maximumSteps) steps."
        case .invalidWorkflowStep(let workflow, let step, let reason):
            "\(workflow), step \(step): \(reason)"
        }
    }
}

enum ConfigurationValidator {
    private static let safeIdentifier = try! NSRegularExpression(
        pattern: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$"#
    )
    private static let safeBundleIdentifier = try! NSRegularExpression(
        pattern: #"^[A-Za-z0-9][A-Za-z0-9.-]{0,254}$"#
    )

    static func validate(_ configuration: SwitcherConfiguration) throws {
        guard configuration.version == 1 else {
            throw ConfigurationError.unsupportedVersion(configuration.version)
        }
        guard configuration.shortcuts.count <= 100 else {
            throw ConfigurationError.tooManyShortcuts(configuration.shortcuts.count)
        }

        var identifiers = Set<String>()
        var hotKeys = Set<String>()

        for shortcut in configuration.shortcuts {
            guard matches(shortcut.id, expression: safeIdentifier) else {
                throw ConfigurationError.invalidIdentifier(shortcut.id)
            }
            guard identifiers.insert(shortcut.id).inserted else {
                throw ConfigurationError.duplicateIdentifier(shortcut.id)
            }
            let containsControlCharacter = shortcut.name.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0)
            }
            guard !shortcut.name.isEmpty, shortcut.name.count <= 80,
                  !containsControlCharacter else {
                throw ConfigurationError.invalidName(shortcut.name)
            }
            switch shortcut.action {
            case .switchApp:
                guard matches(shortcut.bundleIdentifier, expression: safeBundleIdentifier) else {
                    throw ConfigurationError.invalidBundleIdentifier(shortcut.bundleIdentifier)
                }
            case .sendText(let action):
                // A URL action has no app of its own, so an empty bundle
                // identifier is legal here and only checked when it is set.
                if !shortcut.bundleIdentifier.isEmpty {
                    guard matches(shortcut.bundleIdentifier, expression: safeBundleIdentifier) else {
                        throw ConfigurationError.invalidBundleIdentifier(shortcut.bundleIdentifier)
                    }
                }
                try validate(action, named: shortcut.name)
            case .workflow(let workflow):
                if !shortcut.bundleIdentifier.isEmpty {
                    guard matches(shortcut.bundleIdentifier, expression: safeBundleIdentifier) else {
                        throw ConfigurationError.invalidBundleIdentifier(shortcut.bundleIdentifier)
                    }
                }
                try validate(workflow, named: shortcut.name)
            }
            if shortcut.key.isEmpty || shortcut.modifiers.isEmpty {
                guard !shortcut.enabled else {
                    throw ConfigurationError.missingHotKey(shortcut.name)
                }
                continue
            }
            guard KeyCodeResolver.resolve(shortcut.key) != nil else {
                throw ConfigurationError.unknownKey(shortcut.key)
            }

            let hotKey = "\(shortcut.carbonModifiers):\(shortcut.key.lowercased())"
            if shortcut.enabled, !hotKeys.insert(hotKey).inserted {
                throw ConfigurationError.duplicateHotKey(shortcut.displayShortcut)
            }
        }
    }

    static func validate(_ action: SendTextAction, named name: String) throws {
        guard !action.template.isEmpty,
              action.template.count <= SendTextAction.maximumTemplateLength else {
            throw ConfigurationError.invalidTemplate(name)
        }
        guard action.maximumLength >= 1,
              action.maximumLength <= SendTextAction.maximumAllowedLength else {
            throw ConfigurationError.invalidMaximumLength(name)
        }

        switch action.destination {
        case .handOff(let bundleIdentifier):
            guard matches(bundleIdentifier, expression: safeBundleIdentifier) else {
                throw ConfigurationError.invalidBundleIdentifier(bundleIdentifier)
            }
        case .url(let template):
            guard !template.isEmpty,
                  template.count <= SendTextAction.maximumTemplateLength else {
                throw ConfigurationError.invalidTemplate(name)
            }
            // Resolve the template against a harmless sample so a URL that is
            // only well formed when empty cannot slip through.
            guard let url = ActionTemplate.renderURL(template, text: "keychord") else {
                throw ConfigurationError.invalidActionURL(name)
            }
            let scheme = url.scheme?.lowercased() ?? ""
            guard ActionDestination.allowedSchemes.contains(scheme) else {
                throw ConfigurationError.unsupportedURLScheme(scheme.isEmpty ? "(none)" : scheme)
            }
        }
    }

    /// Checks every step before any hot key registers.
    ///
    /// The same fails-closed contract as the rest of the config: one bad step
    /// leaves the whole file unloaded rather than half a workflow running. The
    /// URL allow-list is enforced here *and* again in `WorkflowRunner`, because
    /// a hand-edited step that opens a URL is executable intent.
    static func validate(_ workflow: Workflow, named name: String) throws {
        guard !workflow.steps.isEmpty else {
            throw ConfigurationError.emptyWorkflow(name)
        }
        guard workflow.steps.count <= WorkflowLimits.maximumSteps else {
            throw ConfigurationError.tooManySteps(name)
        }

        for (offset, step) in workflow.steps.enumerated() {
            let number = offset + 1
            func fail(_ reason: String) -> ConfigurationError {
                .invalidWorkflowStep(workflow: name, step: number, reason: reason)
            }

            switch step {
            case .clipboard, .copy:
                continue
            case .ask(let prompt, _):
                guard !prompt.isEmpty,
                      prompt.count <= WorkflowLimits.maximumPromptLength else {
                    throw fail("the question must be 1 to \(WorkflowLimits.maximumPromptLength) characters.")
                }
            case .template(let template):
                guard !template.isEmpty,
                      template.count <= WorkflowLimits.maximumTemplateLength else {
                    throw fail("the text must be 1 to \(WorkflowLimits.maximumTemplateLength) characters.")
                }
            case .transform(let transform):
                switch transform {
                case .replace(let find, let replacement):
                    guard !find.isEmpty else {
                        throw fail("find and replace needs something to find.")
                    }
                    guard find.count <= WorkflowLimits.maximumTemplateLength,
                          replacement.count <= WorkflowLimits.maximumTemplateLength else {
                        throw fail("find and replace is longer than \(WorkflowLimits.maximumTemplateLength) characters.")
                    }
                case .truncate(let limit):
                    guard limit >= 1, limit <= WorkflowLimits.maximumTextLength else {
                        throw fail("the limit must be between 1 and \(WorkflowLimits.maximumTextLength).")
                    }
                default:
                    continue
                }
            case .openURL(let template, let maximumLength, _):
                guard !template.isEmpty,
                      template.count <= WorkflowLimits.maximumTemplateLength else {
                    throw fail("the URL must be 1 to \(WorkflowLimits.maximumTemplateLength) characters.")
                }
                guard maximumLength >= 1, maximumLength <= WorkflowLimits.maximumTextLength else {
                    throw fail("the length limit must be between 1 and \(WorkflowLimits.maximumTextLength).")
                }
                // Resolved against a harmless sample so a URL that is only well
                // formed when empty cannot slip through.
                guard let url = ActionTemplate.renderURL(template, text: "keychord") else {
                    throw ConfigurationError.invalidActionURL(name)
                }
                let scheme = url.scheme?.lowercased() ?? ""
                guard ActionDestination.allowedSchemes.contains(scheme) else {
                    throw ConfigurationError.unsupportedURLScheme(scheme.isEmpty ? "(none)" : scheme)
                }
            case .app(let bundleIdentifier, _):
                guard matches(bundleIdentifier, expression: safeBundleIdentifier) else {
                    throw ConfigurationError.invalidBundleIdentifier(bundleIdentifier)
                }
            case .delay(let milliseconds):
                guard milliseconds >= 0,
                      milliseconds <= WorkflowLimits.maximumDelayMilliseconds else {
                    throw fail("the wait must be between 0 and \(WorkflowLimits.maximumDelayMilliseconds) ms.")
                }
            }
        }
    }

    private static func matches(_ value: String, expression: NSRegularExpression) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return expression.firstMatch(in: value, range: range)?.range == range
    }
}
