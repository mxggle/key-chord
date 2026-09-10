# Spike: shortcuts for individual windows

Date: 2026-09-10. Historical spike, followed by implementation in this checkout.
See [implementation and validation](../window-shortcuts.md) for the current result.
The proposal below records the investigation before implementation.

**Individual-window shortcuts are feasible through macOS Accessibility APIs, but
they are not supported by KeyChord's current permission-free app switcher.**
The requirement is to assign different shortcuts to different windows of the same
application, across applications. ChatGPT and browsers are examples, not scope
restrictions. The recommended direction is an optional Accessibility window mode;
compatibility depends on each application's exposed window controls.

## Desired behavior

For any supported application with windows A and B, assign one chord to A and
another chord to B. For example, this could be two editor projects, two terminal
windows, two Finder windows, or two browser windows. These are proposed test cases,
not a verified compatibility list.

| State when window A's shortcut is pressed | Expected result |
| --- | --- |
| Another app is active | Bring window A forward |
| Window B of the same app is active | Bring window A forward |
| Window A is already focused | Minimize only window A |
| Window A is minimized | Restore and focus it |
| The selected window has closed | Report that it is unavailable; do not toggle another window |
| Several windows match a saved rule | Ask for a selection; do not choose arbitrarily |

Minimizing is the proposed window-level equivalent of the current app hide toggle.
It is visibly different: the window enters the Dock. Returning to the previous
window is another possible toggle policy, but does not guarantee the target window disappears.
The app-level `hide()` operation cannot implement isolated window hiding.

## Findings in the current code

- `Sources/KeyChord/Models.swift`: `ShortcutDefinition` identifies a target only
  through `bundleIdentifier`. There is no window selector.
- `Sources/KeyChord/ApplicationSwitcher.swift`: the active-state check is on
  `NSRunningApplication`, followed by `hide()`. Thus any active window of the
  target application triggers hiding the whole application.
- `activateAllWindows = false` selects the app's front window; it does not select
  a particular selected window. The subsequent workspace reopen call also operates
  at app level.
- `Sources/KeyChord/SettingsViewModel.swift`: Add Application prevents a second
  shortcut for the same bundle identifier. Configuration validation itself checks
  duplicate shortcut IDs and hotkeys, not duplicate application identities.
- `Sources/KeyChord/HotKeyManager.swift`: the existing Carbon hotkey registration
  can dispatch multiple distinct chords; window selection belongs downstream.
- `Sources/KeyChord/UsageStatistics.swift`: statistics aggregate by bundle ID.
  Window shortcuts would share the application's totals unless a separate migration
  introduces counters by shortcut ID.
- `CLAUDE.md` explicitly preserves zero macOS permissions and says not to introduce
  `AXUIElement` or AppleScript. This spike changes no runtime code or permission
  requirements. Shipping an Accessibility mode would be a product-policy change.

## Options

| Approach | Arbitrary windows across apps | Additional KeyChord permission | Assessment |
| --- | --- | --- | --- |
| Existing AppKit app activation | No | None | Cannot select a specific external window |
| Accessibility window controller | Where the app exposes usable window attributes/actions | Accessibility | Recommended general-purpose candidate; validate per app |
| Application-specific scripting | Only apps with appropriate scripting support | Automation, potentially Accessibility for UI operations | Possible adapter for specific apps, not a universal solution |

A browser-installed web app gives a website a separate app identity, but does not
solve assigning distinct shortcuts to existing windows of the same application.
It is not the recommendation for this requirement.

## Proposed general window mode

This is a design proposal, not an implemented feature.

1. Add an optional window target to each shortcut. Missing target data continues
   to mean app mode, preserving existing version-1 configurations. Allow multiple
   entries for one app when their shortcut IDs and key chords differ.
2. Offer a window picker after the user opts into Accessibility. Check trust
   without prompting during ordinary app use. Request access only through the
   explicit window-mode setup action; denied access must leave app shortcuts usable.
3. Enumerate the selected application's Accessibility windows. Keep the chosen
   element in memory while it remains valid. A runtime window reference or window
   number is not a durable identity across close/reopen or process restart.
4. For later resolution, use an explicit saved rule or require reselection.
   A title rule can be useful but is not a reliable permanent window identity:
   titles can change with documents, projects, terminal commands, or selected tabs,
   and duplicates are possible. Use a document URL or other app-provided identifier
   only where it is exposed and tested; there is no assumed universal persistent
   window ID. A user label names the shortcut, not the external window.
5. Determine whether the target app is frontmost **and the selected window has
   focus**. Being the application's main window alone is insufficient.
6. If the target is focused, set its minimized attribute when supported. Otherwise,
   restore it, activate the app without the all-windows option, and raise/focus the
   selected window. Validate the ordering against each supported application.
7. Recheck invalid references and action results. Use bounded Accessibility calls
   outside the Carbon event callback so an unresponsive application cannot freeze
   shortcut handling. Report success only after the action succeeds.
8. Do not use the current unconditional workspace reopen fallback for window mode:
   it may open a new unrelated window. The first version should handle existing
   windows only; recreating a document, project, or session needs an app-specific adapter.

The installed macOS SDK declares `kAXWindowsAttribute`,
`kAXFocusedWindowAttribute`, `kAXRaiseAction`, and writable `kAXMinimizedAttribute`
for windows that can be minimized. It also notes that a main window need not have
keyboard focus. Accessibility calls can fail because an action is unsupported,
an element has become invalid, or the application does not respond. Check support
instead of assuming every window implements the same operations.

Sources: [Accessibility API](https://developer.apple.com/documentation/applicationservices/axuielement),
[performing actions and errors](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction),
[minimized attribute](https://developer.apple.com/documentation/applicationservices/kaxminimizedattribute),
[trust check](https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions).
Local SDK evidence: `AXAttributeConstants.h`, `AXActionConstants.h`, and
`AXUIElement.h` under `ApplicationServices.framework/Frameworks/HIServices.framework/Headers`
in the SDK reported by `xcrun --show-sdk-path`.

## Validation and remaining experiments

Verified in this spike:

- Traced the model, app switcher, application picker, hotkey dispatch, and statistics.
- Verified the relevant public APIs against Apple documentation and installed SDK headers.
- Built the existing executable and ran its self-tests: **All self-tests passed.**
  The first build was blocked by a module-cache write restriction. The following
  retry used temporary module caches and disabled SwiftPM's nested build sandbox
  (not the macOS app's permission controls):

  ```sh
  env CLANG_MODULE_CACHE_PATH=/private/tmp/keychord-spike-clang-cache \
      SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/keychord-spike-swift-cache \
      swift run --disable-sandbox KeyChord --self-test
  ```

Not verified: actual window targeting across applications,
Accessibility permission flows, window matching, and action latency. The existing
self-tests exercise app switching with fakes; they are not evidence of window-mode
support. No application installation, shortcut configuration, or TCC settings were changed.

Before calling window mode ready, run these live checks:

- Two windows each in Finder, an editor, a terminal, and a browser: bind A and B to
  different chords. Focus each from another app and from its sibling, then minimize
  and restore it without minimizing the sibling. Record results separately per app.
- Changed document/project/title, switched tab, duplicate titles, closed target,
  KeyChord restart, and target-app restart: preserve the selected live window or
  require a new selection safely. Do not silently bind to a different window.
- Target minimized, whole application hidden, modal dialog open, permission denied
  or revoked, unsupported minimize/raise actions, and application unresponsive:
  avoid incorrect targets and false success counts.
- Separate Spaces, multiple displays, full-screen windows, and Stage Manager:
  document supported behavior. Do not assume focus APIs override Space settings
  or can minimize a full-screen window without additional transitions.

## Recommendation

Prototype an optional **Window** target alongside the existing **Application**
target. The setup flow should be: choose an app, select one of its open windows,
assign a label and chord, then use that chord to focus or minimize/restore only
that window. Repeat to bind another window of the same app to a different chord.

Start with live window bindings. When a window closes or cannot be resolved after
restart, mark the binding unavailable and offer reselection. Persistent matching
rules can follow once app-specific identifiers and ambiguity handling are tested.

The primary engineering risks are durable window identification and differences
in applications' Accessibility support, especially focus and full-screen behavior.
The APIs establish feasibility, not universal compatibility. A prototype must
validate the representative applications above before shipping. This would also
require a deliberate change to KeyChord's current no-permissions positioning;
ordinary application shortcuts can retain their existing permission-free behavior.
