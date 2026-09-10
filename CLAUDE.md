# KeyChord

A native macOS menu-bar app that maps key chords (`⌥Z`, `⌥⇧E`, …) to applications:
press a chord to activate an app, press it again to hide it.

## Commands

```bash
swift run KeyChord              # launch
swift run KeyChord --self-test  # run the test suite
./scripts/package-app.sh        # build .app + .zip + .dmg into .build/
```

**`swift test` does nothing.** `Tests/` is empty and `Package.swift` declares no test
target — `SelfTest.swift`, run via `--self-test`, is the actual test suite. Add cases
there rather than reaching for XCTest, unless you also wire up a test target.

Other CLI flags: `--version`, `--show-settings`, `--probe-hotkeys`,
`--validate-config <PATH>`, `--print-default-config`,
`--run-action <ID> [--config PATH] [--text TEXT] [--dry-run]` (actions and workflows
alike).

## Architecture

| File | Role |
| :-- | :-- |
| `main.swift` | entry point, CLI argument parsing |
| `HotKeyManager.swift` | Carbon `RegisterEventHotKey` registration + event handler |
| `ApplicationSwitcher.swift` | activate / hide / launch logic against `NSRunningApplication` |
| `ActionRunner.swift` | text actions: capture → template → deliver, plus `ActionTemplate` |
| `Workflow.swift` | the workflow model: `WorkflowStep`, `TextTransform`, limits |
| `WorkflowRunner.swift` | runs a workflow's steps, and plans one without running it |
| `WorkflowPresets.swift` | the shipped ready-made workflows offered in the Add menu |
| `ConfigurationStore.swift` | JSON persistence **and the shipped default shortcuts** |
| `Models.swift` | data models, `ConfigurationValidator`, `AppInfo.version` |
| `UsageStatistics.swift` | switch counters, retention/pruning, `UsageSummary` |
| `SettingsView*.swift`, `ShortcutRecorder.swift` | SwiftUI settings window |
| `SettingsWorkflowView.swift` | the Workflows page: list, step editor, live preview |
| `AppDelegate.swift` | lifecycle, menu-bar item, Keyboard Maestro conflict detection |

Config lives at `~/Library/Application Support/KeyChord/config.json` (0600), is validated
before any hot key registers, and **fails closed** — malformed input leaves shortcuts
unregistered instead of crashing.

## Text actions

A chord maps to a `ChordAction`: `.switchApp` (everything that shipped before 1.3, and
the decode default), `.sendText`, or `.workflow` (see below). `.sendText` captures text,
drops it into a template and delivers it to a URL or another app. `HotKeyManager.perform`
is the single dispatch point, so a chord press, a menu-bar click and a Services
invocation all take the same path.

**Nothing in the UI creates a `.sendText` any more** — the Add menu builds workflows,
and the Workflows page offers "Convert to Workflow" (`SendTextAction.asWorkflow`) for
actions already in a config. The kind stays in the format, the runner and the tests
because dropping it would leave an existing `config.json` undecodable, which under the
fails-closed contract means *every* hot key stops registering.

**The capture side is the whole design constraint.** Reading the frontmost app's
selection needs Accessibility, so KeyChord never does it. It can only use text macOS
hands over for free:

- **the clipboard** — `TextSource.clipboard`, read straight from `NSPasteboard.general`
- **a Services selection** — the frontmost app puts its selection on a pasteboard and
  macOS passes it in. Zero permission, and the only way to get a *real* selection.

The Services entry lives in `packaging/Info.plist` (`NSServices` → `sendSelectionToKeyChord`)
and is registered by `NSApp.servicesProvider` in `AppDelegate`. macOS reads service
entries from a **static** plist, so there is exactly one menu item, and it routes to the
first action with `acceptsSelection: true` — `SettingsViewModel.setAcceptsSelection`
enforces that only one action holds the flag. It only appears for a real `.app` bundle
known to Launch Services: **`swift run` will never show it**, and after editing the plist
you need `/System/Library/CoreServices/pbs -flush` or a log-out for macOS to re-scan.

Delivery is either `.url` (opened with `NSWorkspace.open`) or `.handOff` (write the
pasteboard, activate the app, let the user press ⌘V). Auto-pasting would need
`CGEvent`, so hand-off stops one keystroke short on purpose.

### Rules that are load-bearing

- **`config.json` can now open URLs, which makes it executable intent.**
  `ActionDestination.allowedSchemes` is an allow-list, enforced in
  `ConfigurationValidator` at load *and* again in `ActionRunner.resolve` before opening.
  Never build a URL through `Process`/`open(1)`.
- **Only substituted text is percent-encoded, never the template.** `ActionTemplate`
  uses the RFC 3986 unreserved set rather than `.urlQueryAllowed`, which lets `&`, `+`
  and `=` through and would let a pasted string rewrite the query it lands in.
- **Captured text over `maximumLength` is never cut to fit a URL.** It falls back to a
  hand-off when an app is configured; truncation, marked with `…`, is the last resort.
- **Failures beep and log — they never notify.** `UNUserNotificationCenter` needs
  authorization, which is a prompt, which is the thing this app does not do.
- The `action` field is absent from encoded JSON for `.switchApp`, so plain app
  shortcuts round-trip to exactly the bytes they had before actions existed. An unknown
  action kind throws during decode, which leaves every hot key unregistered — the same
  fails-closed contract as the rest of the config.

Testing without a GUI:

```bash
swift run KeyChord --run-action ask-chatgpt --config PATH --text "hello" --dry-run
```

prints the resolved delivery and opens nothing. The same flag runs a workflow, printing
its numbered step plan instead.

## Workflows

`.workflow` is the general form of an action and the only kind the UI creates: an
ordered list of `WorkflowStep`s carrying **one piece of text** from the first step to the
last. `WorkflowRunner` is the only thing that runs them.

The step palette is deliberately small — `clipboard`, `ask`, `template`, `transform`,
`copy`, `openURL`, `app`, `delay` — and every one of them is something macOS hands over
without a permission prompt. `ask` shows *KeyChord's own* `NSAlert`, which is why it is
allowed to exist: it is our window, not a read of anyone else's.

**Linear on purpose. No branches, no loops, no variables.** That is the line between a
workflow and a scripting language, and it is what keeps a workflow something you can read
off the screen and predict before pressing the chord. Adding conditionals is not a
small change — it is a different product.

### Rules that are load-bearing

- **The runner is the only description of what a workflow does.** The editor's
  "What Happens" panel and `--run-action --dry-run` both call `WorkflowRunner.plan`,
  which walks the same `execute` switch with side effects turned off. Never write a
  second summariser — a preview that can drift from the behaviour is worse than none.
- **The URL allow-list is enforced twice**, in `ConfigurationValidator.validate(_:named:)`
  at load and again in `WorkflowRunner` before `open`, for the same reason as text
  actions: a hand-edited step that opens a URL is executable intent.
- **A Services selection is consumed by the first capture step.** `State.unconsumedSelection`
  makes a `clipboard` step yield to it once: the user picked the workflow with text
  selected, which beats whatever is on the clipboard. A second `clipboard` step later
  reads the clipboard normally.
- **Overflow is a visible choice, not a silent one.** A URL step carries `maximumLength`
  and `whenTooLong` (`stop` by default, or `truncate`, which marks the cut with `…`).
  The old automatic hand-off has no equivalent, because a workflow can say
  "copy, then activate" out loud instead.
- **`delay` is the only step that leaves the call stack.** `advance` hands the rest of
  the list to the injected `Scheduler` — the main queue in the app, an inline sleep on
  the command line, immediate in tests — which is why outcomes reach
  `UsageStatisticsStore` through a completion rather than a return value.
- **No regular expressions in `transform`.** A pattern out of a hand-edited config would
  run on the main thread with no way to time it out, and one catastrophic backtrack
  would freeze every hot key.
- Steps are addressed by position, so both the step bindings in the editor and
  `SettingsViewModel.binding(forShortcutID:)` are written to survive the list changing
  underneath a row that is still on screen.

Limits live in `WorkflowLimits` (20 steps, 2,000-character templates, 5,000 ms waits) and
are enforced by the validator, not by the editor. Statistics are keyed `workflow:<id>`.

## Usage statistics

`usage.json` (0600, same directory) counts **only chords KeyChord itself handled** — it
never observes what you do in other apps, which is what keeps the zero-permission claim
true. Counters are keyed by `ShortcutDefinition.statisticsKey` — the bundle identifier for an
app shortcut, `action:<id>` for a text action, which is why renaming an action's ID loses
its history — kept for `UsageLog.retainedDays` (30) and pruned on every write. Deliberately a separate file from `config.json`: the config is
hand-editable and validated fails-closed, and runtime counters must never be able to make
it unreadable. Every failure here is silent by design — statistics must not interfere with
activating an app. Off switch: `settings.recordUsageStatistics`.

## The one constraint that matters

KeyChord requires **no macOS permissions** — not Accessibility, Input Monitoring, Screen
Recording, or Apple Events. That falls out of using Carbon global hot keys plus AppKit
activation, and it is the product's main differentiator against Keyboard Maestro, Raycast
and friends. It is now a public claim on the landing page.

**Do not introduce `CGEventTap`, `AXUIElement`, `NSAppleScript`, or anything else that
triggers a TCC prompt.** If a feature seems to need one, raise it rather than quietly
adding the dependency — it would invalidate the positioning of the whole product.

## Landing page (`docs/`)

Live at **https://mxggle.github.io/key-chord/**, served by GitHub Pages from the `main`
branch `/docs` folder. No build step, no framework, no external requests: `docs/index.html`
is one self-contained file with inline CSS/JS and inline SVG. `docs/.nojekyll` skips Jekyll
processing. Edit the file directly; open it over a local static server (not `file://`) so
the relative asset paths resolve.

### Release checklist

The version is hardcoded in several places. When shipping a new version, update **all** of:

- `Sources/KeyChord/Models.swift` — `AppInfo.version` / `buildNumber`
- `packaging/Info.plist`
- `README.md` — badge and the Versioning section
- `docs/index.html` — **3** download links (`KeyChord-vX.Y.Z.dmg` in nav, hero, and final
  CTA), the `cta-note` version line, and the `KeyChord vX.Y.Z (build N)` string printed by
  the fake terminal animation

Also verify these page claims still hold, since each is tied to something in the repo:
`3.4 MB` download (actual DMG size), `100` max shortcuts
(`ConfigurationValidator`), `15` default apps (`ConfigurationStore.defaultConfiguration`),
`~5,000 lines of Swift`, `Swift 6.2`, `macOS 14+`.

The `#insight` section mirrors the Statistics pane, so its numbers are tied to
`UsageStatistics.swift`: the `14`-day chart (`UsageSummary.make(barDays:)`), the `30`-day
window and retention (`UsageLog.retainedDays`), and the menu-bar mock's
`N of N shortcuts active` / `N switches today` lines (`AppDelegate.rebuildMenu`). Its
sample figures are internally consistent (14 bars sum to the 30-day total, 12 active days
× 41 average = 492) — keep them that way if you edit one.

### Deliberate choices — don't "fix" these

- **"Source available", not "open source."** There is no `LICENSE` file in the repo. If one
  is added, the wording in the permissions section and comparison table can be strengthened.
- **The FAQ admits the build is not notarized** and gives the right-click → Open workaround,
  because `package-app.sh` falls back to a local signing identity. If notarization is added
  to the packaging script, rewrite that FAQ answer.
- **`docs/assets/promo.mp4` and `promo-poster.jpg` are untracked on purpose.** The video
  section was removed from the page; the 7.9 MB file stays out of git history. The source
  video lives at `video/keychord-promo.mp4`.
- **`og:url`, `og:image` and `canonical` are absolute URLs** pointing at the
  `mxggle.github.io` host — scrapers don't resolve relative paths. Update all three if a
  custom domain is ever configured.
- **Competitor cells in the comparison table are qualitative** ("Required", "Large install")
  rather than invented numbers, with a footnote. Keep it that way unless you can verify
  specifics.
- The reveal animations are scoped to a `.js` class with an `IntersectionObserver` fallback,
  so the page stays readable with JavaScript disabled. Keep new sections inside that pattern
  rather than hiding content with a bare `opacity: 0`.
