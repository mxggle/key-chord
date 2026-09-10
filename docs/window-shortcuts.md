# Individual-window shortcuts

Implemented in the working tree on 2026-09-10; packaged locally as v1.3.0 (build 6).
The package does not replace the installed application. The landing page targets
v1.3.0; publish the release assets before deploying its links.

## Setup

Use **Add Window** (⇧⌘N), allow Accessibility when prompted, choose an application
and open window, give the shortcut a name, record its key combination, and save.
The window picker uses actual window titles. **Show Window** helps distinguish
similar titles; return to KeyChord to finish. The draft is discarded on Cancel.
Conflicting combinations offer **Replace Shortcut…**, followed by a confirmation naming the previous owners and new target. **Replace and Save** clears and disables all previous KeyChord assignments, including disabled duplicates, and saves the new assignment atomically. Cancel leaves assignments unchanged. App rows offer **Replace Shortcut**, applied with Save Changes. Shortcuts registered by other processes or reserved by macOS cannot be forcibly reclaimed; change them in the owning app or system settings. Recording temporarily
releases KeyChord's own global hotkeys so they do not steal the combination.

The shortcut focuses its window, then minimizes only that window on the next
press. Disable the minimize option for focus-only behavior. If the entire app was
hidden, un-hiding it can also reveal its other windows; KeyChord never hides the
entire app in response to a window shortcut.

A live binding survives title changes. It expires when the window closes or
KeyChord restarts. Use **Choose Window…** in the shortcut row to reconnect.
Optional exact-title reconnection is off by default, rejects ambiguity, and can
match a different window that reuses the same title. Labels name shortcuts, not
external windows. There is no universal durable window identifier.

## Architecture and compatibility

- `WindowSwitcher.swift`: separate engine, serialized Accessibility adapter,
  bounded discovery and action timeouts, live window identity, optional exact-title
  resolution, and verified focus/minimize outcomes. No private window-server APIs,
  Apple Events, Screen Recording, Input Monitoring, or desktop polling.
- `WindowSetupView.swift`: permission explanation, app/window selection, local
  draft, name/chord recording, preview action, and optional reconnection settings.
- `HotKeyManager.swift`: app mode stays synchronous; window operations run outside
  the Carbon callback. In-flight window presses are coalesced rather than queued.
- `Models.swift`: app-only schema 1 remains supported. Saving a window shortcut
  upgrades to schema 2 so older binaries reject it instead of hiding the whole app.
- `SettingsViewModel.swift`: validates and saves the completed wizard draft atomically.
  The Save All Changes label explicitly covers any pending settings changes.
- Statistics remain aggregated by app, with unique app rows and no window titles.
  Selected titles live only in the existing private configuration file.

Accessibility permission is requested only during explicit setup. A denied or
revoked permission does not affect ordinary application shortcuts. Runtime window
failures open Settings with the affected shortcut and recovery action visible.

The implementation follows Apple's guidance on [contextual permission requests](https://developer.apple.com/design/human-interface-guidelines/privacy/)
and [keyboard interaction](https://developer.apple.com/design/human-interface-guidelines/keyboards/).

## Validation

- Existing and new self-tests pass (`swift run KeyChord --self-test`). New cases
  cover focus/minimize routing, sibling focus, missing targets, permission denial,
  unsupported actions, exact-title ambiguity, legacy decoding, schema migration,
  multiple windows per app, duplicate chords, and atomic wizard save/reselection.
- Native UI observed in the isolated preview: permission explanation, real app and
  window picker (including multiple Chrome windows), shortcut recording, saved shortcut rows, and
  duplicate-shortcut validation. No browser automation or browser-specific integration is required.
- Eleven cross-process integration checks passed against two disposable AppKit
  windows: focus A from B, minimize A, preserve B, restore A, focus B independently,
  reject missing binding, reconnect by unique title, survive changed title,
  restore from a hidden application, reject duplicate titles, and reject a closed target.
- Live tests exposed and fixed two timing/activation issues: minimize/restore
  completion can lag an accepted AX write, and `unhide()` can return false even
  when subsequent activation succeeds. Success is verified from final window state.

Reproduce the live tests from a terminal with Accessibility access:

```sh
./scripts/build-window-fixture.sh
open ".build/KeyChord Window Fixture.app"
./scripts/test-window-integration.sh
```

The fixture contains no user data. Tests target only its fixed bundle identifier.
The integration test exits 77 (SKIP) when its process lacks Accessibility access;
that is not a passing result. It never requests access itself.

The optional `./scripts/test-window-integration.sh --with-hotkeys` test registers
Control-Option-Command-F18 and waits for three physical presses (focus, minimize,
restore). Automated UI key injection did not reach Carbon's global handler in this
session, so this optional test timed out and is **not verified**, rather than a
passing keyboard test. The 11 direct window-controller checks above passed.

The release build and its self-tests passed, and `scripts/package-app.sh` produced
an app bundle that passed strict code-signature verification. Artifacts are under
`.build/`. Those initial preview artifacts retained v1.2.0 metadata; the new
v1.3.0 package verification is recorded below.

`KeyChord --preview-settings` starts with a temporary empty configuration. Only
shortcuts created in that preview are registered, leaving the normal configuration
untouched. App permissions belong to the executing bundle, so a separately named
preview may need its own Accessibility entry.

Not yet verified: full-screen/Spaces/Stage Manager combinations and every third-party
application's Accessibility implementation. Full-screen minimization is explicitly
rejected with instructions to exit full screen. Unsupported windows fail with a
visible explanation; window recreation is outside this feature's scope.

### Shortcut replacement verification (2026-09-10)

`--self-test` covers app/window replacement, disabled duplicate owners, cancellation,
revert, stale confirmation, persistence, and filesystem failure without partial changes.
Native preview UI verified recording the same combination for Calculator and Notes,
Cancel preserving Calculator, Replace Shortcut clearing Calculator and enabling Notes,
and Save Changes succeeding. The rebuilt preview needs Accessibility approval again,
so the window wizard confirmation was compiled and model-tested but not rechecked
through live window setup in this pass.

### v1.3.0 package verification (2026-09-10)

- Bumped the minor version from 1.2.0 to **1.3.0**, build **6**. App metadata,
  README, terminal example, and all three landing-page languages agree.
- Built arm64 and x86_64 using separate SwiftPM scratch directories and combined
  them into one universal app. Both slices declare a macOS 14.0 minimum.
- Packaged self-tests passed natively on Apple Silicon and under Rosetta for the
  Intel slice. Rosetta is not a physical Intel Mac test.
- Strict code-signature verification passed for the built app, extracted ZIP app,
  and read-only mounted DMG app. Both archives contain the same executable, report
  v1.3.0 (build 6), and the DMG includes the correct `/Applications` link.
- DMG integrity and both SHA-256 checksums passed. DMG: 4,475,300 bytes; ZIP:
  4,082,880 bytes. The landing page rounds the DMG to 4.5 MB.
- Signing used the existing local development identity; these packages are not
  notarized. No permissions were changed, and the live window-wizard replacement
  recheck remains unverified as described above.
- Release notes: `docs/releases/v1.3.0.md`. Packages and checksums are under
  `.build/KeyChord-v1.3.0*`. See the v1.3.0 Git tag for the release source.
