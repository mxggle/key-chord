# KeyChord

A native macOS menu-bar app that maps key chords (`⌥Z`, `⌥⇧E`, …) to applications:
press a chord to activate an app, press it again to hide it.

## Commands

```bash
swift run KeyChord              # launch
swift run KeyChord --self-test  # run the test suite
./scripts/package-app.sh        # build .app + .zip + .dmg into .build/
```

**`swift test` does not run the self-tests.** `Package.swift` declares no test
target — `SelfTest.swift`, run via `--self-test`, is the actual test suite. `Tests/`
contains the disposable window integration fixture and runner. Add unit cases to
the self-tests rather than XCTest unless you also wire up a test target.

Other CLI flags: `--version`, `--show-settings`, `--probe-hotkeys`,
`--validate-config <PATH>`, `--print-default-config`.

## Architecture

| File | Role |
| :-- | :-- |
| `main.swift` | entry point, CLI argument parsing |
| `HotKeyManager.swift` | Carbon `RegisterEventHotKey` registration + event handler |
| `ApplicationSwitcher.swift` | activate / hide / launch logic against `NSRunningApplication` |
| `ConfigurationStore.swift` | JSON persistence **and the shipped default shortcuts** |
| `Models.swift` | data models, `ConfigurationValidator`, `AppInfo.version` |
| `UsageStatistics.swift` | switch counters, retention/pruning, `UsageSummary` |
| `SettingsView*.swift`, `ShortcutRecorder.swift` | SwiftUI settings window |
| `AppDelegate.swift` | lifecycle, menu-bar item, Keyboard Maestro conflict detection |
| `WorkspaceSwitcher.swift` | workspace switching, layout capture/restore, display keys, window matching |
| `WorkspaceSettingsView.swift` | Workspaces pane and the app-list sheet |

Config lives at `~/Library/Application Support/KeyChord/config.json` (0600), is validated
before any hot key registers, and **fails closed** — malformed input leaves shortcuts
unregistered instead of crashing.

## Usage statistics

`usage.json` (0600, same directory) counts **only chords KeyChord itself handled** — it
never records window titles or content. Window shortcuts use Accessibility only
for explicit setup and switching, independently of the statistics feature. Counters are keyed by bundle identifier, kept for `UsageLog.retainedDays` (30) and
pruned on every write. Deliberately a separate file from `config.json`: the config is
hand-editable and validated fails-closed, and runtime counters must never be able to make
it unreadable. Every failure here is silent by design — statistics must not interfere with
activating an app. Off switch: `settings.recordUsageStatistics`.

## Permission boundaries

Application shortcuts remain permission-free through Carbon hotkeys and AppKit.
The user authorized optional per-window shortcuts using Accessibility. Request that
access only during explicit window setup, never at launch or for app shortcuts.
Do not add Input Monitoring, Screen Recording, Apple Events, event taps, or desktop
polling. Keep AX calls on the window service's serial queue with bounded IPC timeouts.

`WindowSwitcher.swift` owns live AX window bindings; `WindowSetupView.swift` owns
an unsaved wizard draft.

Workspaces (`config.workspaces`, schema 3) switch a set of apps with one chord: launch the
missing ones, unhide them, bring the first to the front, hide other regular apps (optional),
then restore window frames. The app part needs no permission. New Workspace picks the apps
that own an ordinary window on the current Space (`WorkspaceWindowFilter`) with a single
`CGWindowListCopyWindowInfo` read on that click — owner PID, layer, alpha and bounds only,
never titles, so it needs no Screen Recording; do not turn it into a recurring read. Window frames need
Accessibility and are read only from the explicit Save/Update Layout action in Settings,
never at launch or on a timer. Restores touch only the workspace's own apps; for apps the
switch just launched (8 s) or unhid (2 s) they wait, bounded, for those apps' windows to
appear — a hidden app can report no windows until the unhide lands. That is the only
waiting allowed, and it is not desktop polling. Layouts are kept per display
arrangement (`WorkspaceGeometry.displayKey`) and windows whose title bar would land off
every current screen are skipped. Layout matching is the one place that may infer: unique
titles first, then window order. That is acceptable only because a mismatch just moves a
window — never focus, close, or hide a window because of a layout match. Workspaces share
the chord and identifier namespace with shortcuts, are not counted in usage statistics, and
do not restore browser tabs or documents (that would need Apple Events). Missing `windowTarget` means legacy application mode. Window configs use schema 2
so older builds reject them instead of silently invoking whole-app switching.
Do not infer a different window when a binding disappears. Exact-title reconnect
is explicitly opt-in and must reject zero or multiple matches. Check action results
before recording statistics. Window titles stay in private config, out of logs.

Use `--preview-settings` for isolated UI QA and `scripts/build-window-fixture.sh`
for disposable windows. `WindowSelfTest.swift` and `WorkspaceSelfTest.swift` are included in `--self-test`.
With the fixture open, `scripts/test-window-integration.sh` and
`scripts/test-workspace-integration.sh` run live AX checks against it only; the workspace
runner keeps "hide other apps" off so the rest of the desktop is untouched.
The landing page is prepared for v1.3.0, including window support and optional
Accessibility access in all three languages. Publish matching release assets
before deploying a page that links to that version.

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
download size (actual DMG size), `100` max shortcuts
(`ConfigurationValidator`), `15` default apps (`ConfigurationStore.defaultConfiguration`),
native Swift, `macOS 14+`.

`scripts/package-app.sh` builds arm64 and x86_64 separately with Command Line Tools,
combines them with `lipo`, checks executable/plist version agreement, runs the
packaged self-tests, verifies signing and DMG integrity, and writes versioned
SHA-256 checksums. Intel execution on Apple Silicon additionally needs Rosetta;
do not treat architecture presence alone as a runtime test.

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
