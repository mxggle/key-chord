import CoreGraphics
import Foundation

@MainActor
enum WorkspaceSelfTest {
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ value: Bool, _ message: String) {
            if !value { failures.append("Workspaces: " + message) }
        }
        func rejects(_ message: String, _ configuration: SwitcherConfiguration) {
            do {
                try ConfigurationValidator.validate(configuration)
                failures.append("Workspaces: accepted " + message)
            } catch { }
        }

        // Geometry: Cocoa (bottom-left) to AX (top-left of the primary display).
        let cocoa = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: 200, width: 2560, height: 1440)]
        let screens = WorkspaceGeometry.accessibilityFrames(cocoaFrames: cocoa)
        check(screens[0] == CGRect(x: 0, y: 0, width: 1512, height: 982), "primary display keeps its origin")
        check(screens[1] == CGRect(x: 1512, y: -658, width: 2560, height: 1440), "secondary display flips to AX coordinates")
        check(
            WorkspaceGeometry.displayKey(for: screens) == WorkspaceGeometry.displayKey(for: screens.reversed()),
            "display key ignores screen order"
        )
        check(
            WorkspaceGeometry.displayKey(for: [screens[0]]) != WorkspaceGeometry.displayKey(for: screens),
            "laptop-only and desk arrangements get different keys"
        )
        func placement(_ title: String, app: String = "com.example.editor", x: Double = 100, y: Double = 100) -> WindowPlacement {
            .init(bundleIdentifier: app, title: title, x: x, y: y, width: 800, height: 600)
        }
        check(WorkspaceGeometry.isReachable(placement("A"), on: screens), "on-screen window is placed")
        check(WorkspaceGeometry.isReachable(placement("A", x: 2000, y: -500), on: screens), "window on the external display is placed")
        check(!WorkspaceGeometry.isReachable(placement("A", x: 2000, y: -500), on: [screens[0]]), "window from a missing display is skipped")
        check(!WorkspaceGeometry.isReachable(placement("A", x: 1500, y: 100), on: [screens[0]]), "a sliver of title bar is not enough")

        // Matching: unique titles first, then the rest in window order.
        let saved = [placement("Notes"), placement("Project"), placement("Untitled"), placement("Untitled")]
        let pairs = WorkspaceLayoutMatcher.match(saved: saved, live: ["Untitled", "Project", "Untitled", "Notes"])
        check(pairs.count == 4, "every live window is paired")
        check(pairs.contains { $0.saved == 0 && $0.live == 3 }, "unique title follows its window to a new position")
        check(pairs.contains { $0.saved == 1 && $0.live == 1 }, "second unique title matches")
        check(pairs.contains { $0.saved == 2 && $0.live == 0 } && pairs.contains { $0.saved == 3 && $0.live == 2 },
              "duplicate titles fall back to window order")
        let fewer = WorkspaceLayoutMatcher.match(saved: saved, live: ["Notes"])
        check(fewer.count == 1 && fewer[0].saved == 0, "missing windows are left unmatched rather than guessed")
        check(WorkspaceLayoutMatcher.match(saved: [], live: ["A"]).isEmpty, "extra live windows are left alone")
        let renamed = WorkspaceLayoutMatcher.match(saved: [placement("Old title")], live: ["New title"])
        check(renamed.count == 1, "a renamed single window still gets its frame")

        // New Workspace only takes apps that own an ordinary on-screen window, frontmost first.
        func window(_ pid: pid_t, layer: Int = 0, alpha: Double = 1, width: Double = 800, height: Double = 600) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: NSNumber(value: pid),
                kCGWindowLayer as String: NSNumber(value: layer),
                kCGWindowAlpha as String: NSNumber(value: alpha),
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: width, height: height).dictionaryRepresentation
            ]
        }
        let candidates: [(bundleIdentifier: String, processIdentifier: pid_t)] = [
            ("com.example.editor", 10), ("com.example.terminal", 11), ("com.example.windowless", 12),
            ("com.example.menuextra", 13), ("com.example.invisible", 14), ("com.example.helper", 15)
        ]
        let onScreen = WorkspaceWindowFilter.applications(
            windowInfo: [
                window(13, layer: 25),
                window(11), window(14, alpha: 0), window(15, width: 1, height: 1),
                window(10), window(11), window(99)
            ],
            candidates: candidates
        )
        check(onScreen == ["com.example.terminal", "com.example.editor"],
              "only apps with ordinary windows are kept, frontmost first (got \(onScreen))")
        check(WorkspaceWindowFilter.applications(windowInfo: [["junk": 1]], candidates: candidates).isEmpty,
              "malformed window entries are ignored")

        // Validation and schema.
        let shortcut = ShortcutDefinition(
            id: "editor", name: "Editor", bundleIdentifier: "com.example.editor",
            key: "e", modifiers: [.option], enabled: true, launchIfNeeded: true
        )
        let workspace = WorkspaceDefinition(
            id: "coding", name: "Coding", applications: ["com.example.editor", "com.example.terminal"],
            key: "1", modifiers: [.control, .option], enabled: true,
            layouts: [.init(displayKey: WorkspaceGeometry.displayKey(for: screens), windows: [placement("Project")])]
        )
        let valid = SwitcherConfiguration(version: 3, shortcuts: [shortcut], workspaces: [workspace])
        do { try ConfigurationValidator.validate(valid) } catch {
            failures.append("Workspaces: valid workspace rejected: \(error.localizedDescription)")
        }
        rejects("workspaces under schema 2", .init(version: 2, shortcuts: [shortcut], workspaces: [workspace]))
        rejects("schema 4", .init(version: 4, shortcuts: [shortcut]))
        var clash = workspace
        clash.key = "e"
        clash.modifiers = [.option]
        rejects("a workspace chord that an app shortcut already uses", .init(version: 3, shortcuts: [shortcut], workspaces: [clash]))
        var sameID = workspace
        sameID.id = "editor"
        rejects("a workspace id that duplicates a shortcut id", .init(version: 3, shortcuts: [shortcut], workspaces: [sameID]))
        var empty = workspace
        empty.applications = []
        rejects("a workspace without apps", .init(version: 3, shortcuts: [], workspaces: [empty]))
        var stray = workspace
        stray.layouts[0].windows.append(placement("Elsewhere", app: "com.example.other"))
        rejects("a window from an app outside the workspace", .init(version: 3, shortcuts: [], workspaces: [stray]))
        var broken = workspace
        broken.layouts[0].windows[0].x = .nan
        rejects("a non-finite window frame", .init(version: 3, shortcuts: [], workspaces: [broken]))
        var twice = workspace
        twice.layouts.append(twice.layouts[0])
        rejects("two layouts for the same display setup", .init(version: 3, shortcuts: [], workspaces: [twice]))
        var unbound = workspace
        unbound.key = ""
        unbound.modifiers = []
        rejects("an enabled workspace without a chord", .init(version: 3, shortcuts: [], workspaces: [unbound]))

        do {
            let encoder = JSONEncoder()
            let plain = try encoder.encode(SwitcherConfiguration(version: 1, shortcuts: [shortcut]))
            check(!String(decoding: plain, as: UTF8.self).contains("workspaces"),
                  "configs without workspaces are written exactly as before")
            let decoded = try JSONDecoder().decode(SwitcherConfiguration.self, from: encoder.encode(valid))
            check(decoded == valid, "workspaces round-trip through JSON")
            check(decoded.allChords.count == 2, "workspace chords join the shared namespace")
        } catch { failures.append("Workspaces: encoding failed: \(error.localizedDescription)") }

        // Settings model: chord ownership, app edits, and schema downgrade on removal.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(fileURL: directory.appendingPathComponent("config.json"))
        let model = SettingsViewModel(configuration: valid, store: store, onApply: { _ in })
        model.assignWorkspaceChord(to: "coding", key: "e", modifiers: [.option])
        check(model.configuration.workspaces[0].key == "1", "workspace cannot take an app shortcut's chord")
        _ = model.assignShortcut(to: "editor", key: "1", modifiers: [.control, .option])
        check(model.configuration.shortcuts[0].key == "e", "app shortcut cannot take a workspace's chord")
        model.assignWorkspaceChord(to: "coding", key: "2", modifiers: [.control, .option])
        check(model.configuration.workspaces[0].key == "2" && model.configuration.workspaces[0].enabled,
              "free chord is assigned and enabled")
        model.setWorkspaceApplications(["com.example.terminal"], for: "coding")
        check(model.configuration.workspaces[0].layouts[0].windows.isEmpty,
              "frames of apps removed from a workspace are dropped")
        check(model.validationMessage == nil, "edited workspace still validates")
        model.removeWorkspace(id: "coding")
        check(model.configuration.version <= 2, "removing the last workspace drops the schema back")
        check(model.validationMessage == nil, "configuration stays valid after removal")
        return failures
    }
}
