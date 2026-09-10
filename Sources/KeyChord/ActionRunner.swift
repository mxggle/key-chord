import AppKit
import Foundation

/// Text substitution for actions.
///
/// One placeholder, `{{text}}`, substituted in two stages: the captured text
/// goes into the action's template to build a message, and the message goes
/// into the destination's URL template. Only the *substituted* value is
/// percent-encoded — the template's own `?`, `&` and `/` are the author's and
/// have to survive intact.
enum ActionTemplate {
    static let placeholder = "{{text}}"

    /// Characters that never need encoding in a URL, per RFC 3986. Deliberately
    /// stricter than `.urlQueryAllowed`, which lets `&`, `+` and `=` through and
    /// would let a pasted string rewrite the query it lands in.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func render(_ template: String, text: String) -> String {
        template.replacingOccurrences(of: placeholder, with: text)
    }

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    static func renderURL(_ template: String, text: String) -> URL? {
        let rendered = render(template, text: encode(text))
        guard let url = URL(string: rendered), url.scheme != nil else { return nil }
        return url
    }

    /// Truncates on a character boundary and marks the cut, so a clipped prompt
    /// is visibly clipped rather than quietly wrong.
    static func truncate(_ text: String, to limit: Int) -> String {
        guard limit > 0, text.count > limit else { return text }
        return String(text.prefix(max(limit - 1, 0))) + "…"
    }
}

protocol PasteboardAccess: AnyObject {
    func readString() -> String?
    func write(_ text: String)
}

protocol URLOpening: AnyObject {
    func open(_ url: URL)
}

/// How the runner tells the user something went nowhere.
///
/// Intentionally not `UNUserNotificationCenter`: notification authorization is
/// a prompt, and KeyChord's whole claim is that it never shows one. A beep and
/// a log line are what a zero-permission app gets.
protocol ActionReporting: AnyObject {
    func report(_ message: String)
}

final class SystemPasteboard: PasteboardAccess {
    func readString() -> String? {
        NSPasteboard.general.string(forType: .string)
    }

    func write(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// A pasteboard that re-reads only when the clipboard has actually changed.
///
/// The workflow editor resolves its preview on every keystroke; without this,
/// that is a pasteboard round trip — and a copy of however much text is on the
/// clipboard — per character typed.
final class CachingPasteboard: PasteboardAccess {
    private let pasteboard = SystemPasteboard()
    private var cachedChangeCount = -1
    private var cachedContents: String?

    func readString() -> String? {
        let changeCount = NSPasteboard.general.changeCount
        if changeCount != cachedChangeCount {
            cachedChangeCount = changeCount
            cachedContents = pasteboard.readString()
        }
        return cachedContents
    }

    func write(_ text: String) {
        pasteboard.write(text)
        cachedChangeCount = NSPasteboard.general.changeCount
        cachedContents = text
    }
}

final class SystemURLOpener: URLOpening {
    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

final class BeepReporter: ActionReporting {
    func report(_ message: String) {
        NSLog("KeyChord action: %@", message)
        NSSound.beep()
    }
}

/// Runs `sendText` actions: capture, template, deliver.
///
/// Every input it can capture is one macOS hands over without a permission
/// prompt — the clipboard, or a Services selection passed in as `providedText`.
/// Nothing here reads another app's state.
final class ActionRunner {
    private let pasteboard: PasteboardAccess
    private let opener: URLOpening
    private let workspace: WorkspaceControlling
    private let reporter: ActionReporting

    init(
        pasteboard: PasteboardAccess = SystemPasteboard(),
        opener: URLOpening = SystemURLOpener(),
        workspace: WorkspaceControlling = SystemWorkspace(),
        reporter: ActionReporting = BeepReporter()
    ) {
        self.pasteboard = pasteboard
        self.opener = opener
        self.workspace = workspace
        self.reporter = reporter
    }

    /// The delivery a run resolved to, before anything is opened. Split out so
    /// `--run-action --dry-run` and the self-tests can inspect the decision
    /// without launching anything.
    enum Delivery: Equatable {
        case url(URL)
        case handOff(bundleIdentifier: String, text: String)
        case nothing(reason: String)
    }

    @discardableResult
    func run(
        _ action: SendTextAction,
        for shortcut: ShortcutDefinition,
        providedText: String? = nil
    ) -> SwitchOutcome {
        deliver(
            resolve(action, for: shortcut, providedText: providedText),
            for: shortcut
        )
    }

    /// Carries out an already-resolved delivery. Split from `run` so a caller
    /// that has shown the user what will happen — `--run-action` — acts on that
    /// exact decision instead of reading the clipboard a second time.
    @discardableResult
    func deliver(_ delivery: Delivery, for shortcut: ShortcutDefinition) -> SwitchOutcome {
        switch delivery {
        case .url(let url):
            NSLog("KeyChord opening action URL for %@", shortcut.name)
            opener.open(url)
            return .sent
        case .handOff(let bundleIdentifier, let text):
            NSLog("KeyChord handing text to %@ for %@", bundleIdentifier, shortcut.name)
            pasteboard.write(text)
            workspace.openApplication(bundleIdentifier: bundleIdentifier)
            return .sent
        case .nothing(let reason):
            reporter.report("\(shortcut.name): \(reason)")
            return .ignored
        }
    }

    func resolve(
        _ action: SendTextAction,
        for shortcut: ShortcutDefinition,
        providedText: String? = nil
    ) -> Delivery {
        guard var captured = capture(action, providedText: providedText) else {
            return .nothing(reason: "there was nothing on the clipboard to send.")
        }

        // Over-long text is never cut just to fit a URL. A hand-off delivers it
        // whole, and truncation is the last resort when no app is configured.
        var destination = action.destination
        if captured.count > action.maximumLength {
            if case .url = destination, !shortcut.bundleIdentifier.isEmpty {
                destination = .handOff(bundleIdentifier: shortcut.bundleIdentifier)
            } else if case .url = destination {
                captured = ActionTemplate.truncate(captured, to: action.maximumLength)
            }
        }

        let message = ActionTemplate.render(action.template, text: captured)
        switch destination {
        case .handOff(let bundleIdentifier):
            return .handOff(bundleIdentifier: bundleIdentifier, text: message)
        case .url(let template):
            guard let url = ActionTemplate.renderURL(template, text: message) else {
                return .nothing(reason: "its URL template did not resolve to a valid URL.")
            }
            guard let scheme = url.scheme?.lowercased(),
                  ActionDestination.allowedSchemes.contains(scheme) else {
                return .nothing(reason: "its URL uses a scheme KeyChord will not open.")
            }
            return .url(url)
        }
    }

    private func capture(_ action: SendTextAction, providedText: String?) -> String? {
        // A Services selection wins over the configured source: the user picked
        // this action from a menu while text was selected, and that is a
        // stronger signal than whatever happens to be on the clipboard.
        if let providedText {
            let trimmed = providedText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        switch action.source {
        case .none:
            return ""
        case .clipboard:
            let trimmed = pasteboard.readString()?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
    }
}
