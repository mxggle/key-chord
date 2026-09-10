import Foundation

/// Ready-made workflows.
///
/// The presets are the on-ramp; the step editor is the point. Each one is a
/// normal workflow with nothing special about it — open any preset, change a
/// step, and it is yours. Every destination here exists on a stock Mac (a web
/// URL, or an app the workflow only ever activates), so a preset does something
/// sensible whether or not the desktop app is installed.
struct WorkflowPreset: Identifiable, Sendable {
    let id: String
    let name: String
    let summary: String
    let symbol: String
    /// Only used for the row icon; a workflow's own app step wins over it.
    let bundleIdentifier: String
    let steps: [WorkflowStep]

    var workflow: Workflow {
        Workflow(steps: steps)
    }

    /// Builds a shortcut with no chord recorded, matching how `addApplication`
    /// leaves a newly added app: present, disabled, waiting for a chord.
    func makeShortcut(id: String) -> ShortcutDefinition {
        ShortcutDefinition(
            id: id,
            name: name,
            bundleIdentifier: bundleIdentifier,
            key: "",
            modifiers: [],
            enabled: false,
            launchIfNeeded: true,
            action: .workflow(workflow)
        )
    }

    /// The starting point for a workflow built from scratch. One step, because
    /// a workflow with none of them cannot be saved.
    static let blank = WorkflowPreset(
        id: "workflow",
        name: "New Workflow",
        summary: "Start from an empty list of steps.",
        symbol: "square.dashed",
        bundleIdentifier: "",
        steps: [.clipboard(required: true)]
    )

    private static let chatGPT = "com.openai.chat"
    private static let claude = "com.anthropic.claudefordesktop"

    static let all: [WorkflowPreset] = [
        WorkflowPreset(
            id: "ask-chatgpt",
            name: "Ask ChatGPT",
            summary: "Sends the clipboard to ChatGPT as a new chat.",
            symbol: "bubble.left.and.text.bubble.right",
            bundleIdentifier: chatGPT,
            steps: [
                .clipboard(required: true),
                .openURL(
                    template: "https://chatgpt.com/?q={{text}}",
                    maximumLength: WorkflowLimits.defaultTextLimit,
                    whenTooLong: .stop
                )
            ]
        ),
        WorkflowPreset(
            id: "explain-code",
            name: "Explain This Code",
            summary: "Asks ChatGPT to explain the clipboard and flag anything risky.",
            symbol: "curlybraces",
            bundleIdentifier: chatGPT,
            steps: [
                .clipboard(required: true),
                .template(
                    """
                    Explain what this code does, then point out anything risky:

                    {{text}}
                    """
                ),
                .openURL(
                    template: "https://chatgpt.com/?q={{text}}",
                    maximumLength: WorkflowLimits.defaultTextLimit,
                    whenTooLong: .stop
                )
            ]
        ),
        WorkflowPreset(
            id: "translate-english",
            name: "Translate to English",
            summary: "Translates the clipboard, keeping the original formatting.",
            symbol: "character.book.closed",
            bundleIdentifier: chatGPT,
            steps: [
                .clipboard(required: true),
                .template(
                    """
                    Translate the following into English. Keep the formatting \
                    and reply with the translation only:

                    {{text}}
                    """
                ),
                .openURL(
                    template: "https://chatgpt.com/?q={{text}}",
                    maximumLength: WorkflowLimits.defaultTextLimit,
                    whenTooLong: .stop
                )
            ]
        ),
        WorkflowPreset(
            id: "ask-claude",
            name: "Ask Claude",
            summary: "Sends the clipboard to Claude as a new chat.",
            symbol: "sparkles",
            bundleIdentifier: claude,
            steps: [
                .clipboard(required: true),
                .openURL(
                    template: "https://claude.ai/new?q={{text}}",
                    maximumLength: WorkflowLimits.defaultTextLimit,
                    whenTooLong: .stop
                )
            ]
        ),
        WorkflowPreset(
            id: "hand-off-claude",
            name: "Hand Off to Claude",
            summary: "Copies the clipboard into the Claude app, ready to paste.",
            symbol: "arrow.up.forward.app",
            bundleIdentifier: claude,
            steps: [
                .clipboard(required: true),
                .copy,
                .app(bundleIdentifier: claude, mode: .activate)
            ]
        ),
        WorkflowPreset(
            id: "search-the-web",
            name: "Search the Web",
            summary: "Asks what you are looking for, then searches for it.",
            symbol: "magnifyingglass",
            bundleIdentifier: "",
            steps: [
                .ask(prompt: "Search for what?", prefill: false),
                .openURL(
                    template: "https://www.google.com/search?q={{text}}",
                    maximumLength: 400,
                    whenTooLong: .truncate
                )
            ]
        ),
        WorkflowPreset(
            id: "tidy-clipboard",
            name: "Tidy the Clipboard",
            summary: "Joins the clipboard into one clean line and copies it back.",
            symbol: "wand.and.rays",
            bundleIdentifier: "",
            steps: [
                .clipboard(required: true),
                .transform(.singleLine),
                .transform(.trim),
                .copy
            ]
        ),
        WorkflowPreset(
            id: "quick-note",
            name: "Quick Note in Obsidian",
            summary: "Asks for a note and files it in your default Obsidian vault.",
            symbol: "square.and.pencil",
            bundleIdentifier: "md.obsidian",
            steps: [
                .ask(prompt: "What do you want to note?", prefill: false),
                .openURL(
                    template: "obsidian://new?content={{text}}",
                    maximumLength: 2000,
                    whenTooLong: .truncate
                )
            ]
        )
    ]
}
