import AppKit
import Foundation

// Integration tests act only on our disposable fixture application.
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
Task { @MainActor in
    let service = WindowShortcutService.shared
    guard service.isTrusted else {
        print("SKIP: test process needs Accessibility permission; no prompt was requested.")
        exit(77)
    }
    do {
        let bundle = "com.harry.keychord.window-fixture"
        func command(_ name: String) async {
            DistributedNotificationCenter.default().postNotificationName(
                NSNotification.Name("KeyChordFixtureCommand"), object: name, userInfo: nil, deliverImmediately: true
            )
            try? await Task.sleep(for: .milliseconds(300))
        }
        await command("reset")
        let windows = try await service.windows(for: bundle)
        guard let a = windows.first(where: { $0.title == "Fixture A" }),
              let b = windows.first(where: { $0.title == "Fixture B" }) else {
            print("FAIL: open the disposable Window Fixture before testing.")
            exit(1)
        }
        func shortcut(_ candidate: WindowCandidate) -> ShortcutDefinition {
            .init(id: candidate.id.uuidString, name: candidate.title, bundleIdentifier: bundle,
                  key: "a", modifiers: [.option], enabled: true, launchIfNeeded: false,
                  windowTarget: .init(bindingID: candidate.id, title: candidate.title, applicationName: "Window Fixture"))
        }
        func expect(_ result: WindowSwitchResult, _ outcome: SwitchOutcome, _ message: String) throws {
            guard result.outcome == outcome, result.issue == nil else {
                throw NSError(domain: "WindowIntegration", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "\(message): \(result.issue ?? result.outcome.rawValue)"])
            }
            print("PASS: \(message)")
        }
        // First select B without toggling, then focus A from its sibling window.
        var selectB = shortcut(b)
        selectB.hideWhenFrontmost = false
        _ = await service.perform(selectB)
        try expect(await service.perform(shortcut(a)), .activated, "focus A from sibling B")
        try expect(await service.perform(shortcut(a)), .minimized, "minimize A only")
        let afterMinimize = try await service.windows(for: bundle)
        guard afterMinimize.first(where: { $0.id == a.id })?.detail.contains("Minimized") == true,
              afterMinimize.first(where: { $0.id == b.id })?.detail.contains("Minimized") == false else {
            throw NSError(domain: "WindowIntegration", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "minimizing A changed sibling state"])
        }
        print("PASS: sibling B remains unminimized")
        try expect(await service.perform(shortcut(a)), .activated, "restore and focus A")
        try expect(await service.perform(shortcut(b)), .activated, "separate binding focuses B")
        var missing = shortcut(a)
        missing.windowTarget?.bindingID = UUID()
        let unavailable = await service.perform(missing)
        guard unavailable.outcome == .ignored, unavailable.issue != nil else {
            throw NSError(domain: "WindowIntegration", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "unbound target was not rejected"])
        }
        print("PASS: missing binding does not fall back to another window")
        var reconnect = missing
        reconnect.windowTarget?.reconnectByTitle = true
        try expect(await service.perform(reconnect), .activated, "explicit unique-title reconnection")
        await command("renameA")
        _ = await service.perform(selectB)
        try expect(await service.perform(shortcut(a)), .activated, "live binding survives a changed title")
        await command("hide")
        try expect(await service.perform(shortcut(b)), .activated, "restore selected window from hidden application")
        await command("duplicates")
        var duplicate = missing
        duplicate.windowTarget?.bindingID = UUID()
        duplicate.windowTarget?.title = "Duplicate Fixture"
        duplicate.windowTarget?.reconnectByTitle = true
        let ambiguous = await service.perform(duplicate)
        guard ambiguous.outcome == .ignored,
              ambiguous.issue == WindowControlError.ambiguous.localizedDescription else {
            throw NSError(domain: "WindowIntegration", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "duplicate titles were not rejected"])
        }
        print("PASS: ambiguous title rule fails closed")
        await command("closeA")
        let closed = await service.perform(shortcut(a))
        guard closed.outcome == .ignored, closed.issue == WindowControlError.unavailable.localizedDescription else {
            throw NSError(domain: "WindowIntegration", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "closed target was not rejected"])
        }
        print("PASS: closed window never falls back to its sibling")
        await command("reset")
        print("All live window integration checks passed.")
        if CommandLine.arguments.contains("--with-hotkeys") {
            var chord = shortcut(a)
            // Reset reopens the same fixture NSWindow, but obtain its current binding.
            let refreshed = try await service.windows(for: bundle)
            guard let selected = refreshed.first(where: { $0.title == "Fixture A" }),
                  let sibling = refreshed.first(where: { $0.title == "Fixture B" }) else { exit(1) }
            chord = shortcut(selected)
            chord.key = "f18"; chord.modifiers = [.control, .option, .command]
            var focusSibling = shortcut(sibling)
            focusSibling.hideWhenFrontmost = false
            _ = await service.perform(focusSibling)
            let manager = HotKeyManager()
            let registrations = manager.register([chord])
            guard registrations.first?.error == nil else {
                print("FAIL: integration chord is already registered by another app.")
                exit(1)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(90))
                print("FAIL: timed out waiting for manual integration chords")
                exit(1)
            }
            for expected in [SwitchOutcome.activated, .minimized, .activated] {
                let outcome = await withCheckedContinuation { continuation in
                    manager.onWindowResult = { _, result in
                        manager.onWindowResult = nil
                        continuation.resume(returning: result)
                    }
                    print("READY: press Control-Option-Command-F18; expected \(expected.rawValue)")
                    fflush(nil)
                }
                try expect(outcome, expected, "global hotkey performs \(expected.rawValue)")
            }
            manager.unregisterAll()
            print("All Carbon-to-window hotkey checks passed.")
        }
        exit(0)
    } catch {
        print("FAIL: \(error.localizedDescription)")
        exit(1)
    }
}
application.run()
