import AppKit
import Foundation

// Workspace integration checks act only on the disposable fixture application.
// "Hide other apps" stays off so nothing else on the desktop is touched.
let application = NSApplication.shared
application.setActivationPolicy(.accessory)

struct Failure: Error, CustomStringConvertible {
    let description: String
}

Task { @MainActor in
    let service = WindowShortcutService.shared
    guard service.isTrusted else {
        print("SKIP: test process needs Accessibility permission; no prompt was requested.")
        exit(77)
    }
    let bundle = "com.harry.keychord.window-fixture"
    func command(_ name: String) async {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("KeyChordFixtureCommand"), object: name, userInfo: nil, deliverImmediately: true
        )
        try? await Task.sleep(for: .milliseconds(400))
    }
    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(description: message) }
        print("PASS: \(message)")
    }
    func frame(_ placement: WindowPlacement) -> CGRect {
        CGRect(x: placement.x, y: placement.y, width: placement.width, height: placement.height)
    }
    func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }
    func landed(_ placements: [WindowPlacement], in live: [String: CGRect]) -> Bool {
        placements.allSatisfy { placement in
            live[placement.title].map { close($0, frame(placement)) } ?? false
        }
    }
    var workspace = WorkspaceDefinition(
        id: "fixture", name: "Fixture", applications: [bundle], hideOtherApplications: false
    )
    func liveFrames() async throws -> [String: CGRect] {
        let windows = try await WorkspaceSwitcher.capture(workspace).layout.windows
        return Dictionary(windows.map { ($0.title, frame($0)) }, uniquingKeysWith: { first, _ in first })
    }

    do {
        await command("reset")
        let displays = WorkspaceSwitcher.currentDisplays()

        // Capture
        let (captured, unreadable) = try await WorkspaceSwitcher.capture(workspace)
        try check(unreadable == 0, "fixture responds to layout capture")
        try check(captured.displayKey == displays.key, "layout is keyed to the current display setup")
        try check(Set(captured.windows.map(\.title)) == ["Fixture A", "Fixture B"],
                  "capture reads both fixture windows and their titles")
        let original = captured.windows
        let originalFrames = Dictionary(original.map { ($0.title, frame($0)) }, uniquingKeysWith: { a, _ in a })

        // Restore by unique title, with saved order reversed relative to AX order.
        let moved = original.reversed().map { placement -> WindowPlacement in
            var placement = placement
            placement.x += 60; placement.y += 40; placement.width += 50; placement.height += 30
            return placement
        }
        var report = await service.restoreLayout(moved, screens: displays.screens, waiting: [:])
        try check(report.issue == nil && report.placed == 2 && report.unmatched == 0,
                  "restore places both windows (placed \(report.placed), unmatched \(report.unmatched))")
        var live = try await liveFrames()
        try check(landed(moved, in: live),
                  "each window lands on the frame saved under its own title")

        // Off-screen frames are skipped, not applied.
        var stranded = original.first { $0.title == "Fixture A" }!
        stranded.x = -50_000
        report = await service.restoreLayout([stranded], screens: displays.screens, waiting: [:])
        live = try await liveFrames()
        let movedA = frame(moved.first { $0.title == "Fixture A" }!)
        try check(report.offscreen == 1 && report.placed == 0 && close(live["Fixture A"]!, movedA),
                  "window saved on a missing display is left where it is")

        // Duplicate titles fall back to window order; both saved frames are used.
        await command("duplicates")
        report = await service.restoreLayout(original, screens: displays.screens, waiting: [:])
        let duplicateWindows = try await WorkspaceSwitcher.capture(workspace).layout.windows
        let restoredFrames = duplicateWindows.map(frame)
        try check(report.placed == 2 && originalFrames.values.allSatisfy { saved in
            restoredFrames.contains { close($0, saved) }
        }, "titles that no longer match are paired by window order")
        await command("reset")

        // Full switch: unhide the app, bring it forward, place its windows.
        workspace.layouts = [WorkspaceLayout(displayKey: displays.key, windows: moved)]
        await command("hide")
        var result = await WorkspaceSwitcher.perform(workspace)
        try await Task.sleep(for: .milliseconds(400))
        let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
        live = try await liveFrames()
        try check(result.outcome == .activated && result.issue == nil && result.placedWindows == 2,
                  "switch to a running workspace reports success (\(result.outcome.rawValue), \(result.placedWindows) placed)")
        try check(fixture?.isHidden == false && fixture?.isActive == true,
                  "hidden workspace app is shown and brought to the front")
        try check(landed(moved, in: live),
                  "switch restores the saved layout")

        // Launch path: quit the app, switch, and wait for its windows.
        fixture?.terminate()
        let quitDeadline = Date().addingTimeInterval(5)
        while !(fixture?.isTerminated ?? true), Date() < quitDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(fixture?.isTerminated ?? true, "fixture quit before the launch test")
        result = await WorkspaceSwitcher.perform(workspace)
        live = try await liveFrames()
        try check(result.outcome == .launched && result.issue == nil && result.placedWindows == 2,
                  "switch launches a closed app and places its windows once they appear (\(result.placedWindows) placed)")
        try check(landed(moved, in: live),
                  "launched app's windows match the saved layout")

        // A workspace app that is not installed is reported without blocking the rest.
        var missing = workspace
        missing.applications.append("com.example.keychord.not-installed")
        missing.layouts = [WorkspaceLayout(displayKey: displays.key, windows: original)]
        result = await WorkspaceSwitcher.perform(missing)
        try check(result.placedWindows == 2 && result.issue?.contains("not installed") == true,
                  "missing app is reported while installed apps still switch")

        print("All live workspace integration checks passed.")
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.terminate()
        exit(0)
    } catch {
        print("FAIL: \(error)")
        exit(1)
    }
}
application.run()
