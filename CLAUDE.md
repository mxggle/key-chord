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

Config lives at `~/Library/Application Support/KeyChord/config.json` (0600), is validated
before any hot key registers, and **fails closed** — malformed input leaves shortcuts
unregistered instead of crashing.

## Usage statistics

`usage.json` (0600, same directory) counts **only chords KeyChord itself handled** — it
never observes what you do in other apps, which is what keeps the zero-permission claim
true. Counters are keyed by bundle identifier, kept for `UsageLog.retainedDays` (30) and
pruned on every write. Deliberately a separate file from `config.json`: the config is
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
`~3,900 lines of Swift`, `Swift 6.2`, `macOS 14+`.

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
