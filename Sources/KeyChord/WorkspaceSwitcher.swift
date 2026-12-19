import AppKit
@preconcurrency import ApplicationServices

// MARK: - Pure geometry and matching (covered by the self-tests)

enum WorkspaceGeometry {
    /// Converts Cocoa screen frames (bottom-left origin) to Accessibility
    /// coordinates (top-left origin of the primary display). The first frame
    /// must be the primary display, as `NSScreen.screens` guarantees.
    static func accessibilityFrames(cocoaFrames: [CGRect]) -> [CGRect] {
        guard let primary = cocoaFrames.first else { return [] }
        return cocoaFrames.map {
            CGRect(x: $0.minX, y: primary.maxY - $0.maxY, width: $0.width, height: $0.height)
        }
    }

    /// Identifies a display arrangement independently of screen order.
    static func displayKey(for screens: [CGRect]) -> String {
        screens.map { frame in
            "\(Int(frame.minX.rounded())),\(Int(frame.minY.rounded())),"
                + "\(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))"
        }
        .sorted()
        .joined(separator: "|")
    }

    /// A window is only moved when its title bar would land on a current screen,
    /// so a layout saved with an external display never strands a window.
    static func isReachable(_ placement: WindowPlacement, on screens: [CGRect]) -> Bool {
        let titleBar = CGRect(
            x: placement.x, y: placement.y,
            width: placement.width, height: min(placement.height, 40)
        )
        return screens.contains { screen in
            let overlap = screen.intersection(titleBar)
            return !overlap.isNull && overlap.width >= 40 && overlap.height >= 10
        }
    }
}

enum WorkspaceLayoutMatcher {
    /// Pairs one app's saved frames with its live windows: titles that are unique
    /// on both sides first, then the remaining windows in order. A wrong pairing
    /// only places a window somewhere else; nothing is focused, closed or hidden
    /// because of a match, which is why this may infer where shortcuts may not.
    static func match(saved: [WindowPlacement], live: [String]) -> [(saved: Int, live: Int)] {
        func counts(_ titles: [String]) -> [String: Int] {
            titles.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        let savedCounts = counts(saved.map(\.title))
        let liveCounts = counts(live)
        var pairs: [(saved: Int, live: Int)] = []
        var usedLive = Set<Int>()
        var usedSaved = Set<Int>()
        for (index, placement) in saved.enumerated() {
            let title = placement.title
            guard !title.isEmpty, savedCounts[title] == 1, liveCounts[title] == 1,
                  let liveIndex = live.firstIndex(of: title) else { continue }
            pairs.append((index, liveIndex))
            usedSaved.insert(index)
            usedLive.insert(liveIndex)
        }
        let remainingSaved = saved.indices.filter { !usedSaved.contains($0) }
        let remainingLive = live.indices.filter { !usedLive.contains($0) }
        pairs += zip(remainingSaved, remainingLive).map { ($0, $1) }
        return pairs.sorted { $0.saved < $1.saved }
    }
}

enum WorkspaceWindowFilter {
    /// Keeps the candidate apps that own at least one ordinary window, ordered by
    /// their frontmost window. `windowInfo` is front-to-back, as CGWindowList
    /// returns it. Menu-bar extras, panels above layer 0, invisible and tiny
    /// helper windows do not count as "on screen".
    static func applications(
        windowInfo: [[String: Any]],
        candidates: [(bundleIdentifier: String, processIdentifier: pid_t)]
    ) -> [String] {
        let bundleByProcess = Dictionary(
            candidates.map { ($0.processIdentifier, $0.bundleIdentifier) },
            uniquingKeysWith: { first, _ in first }
        )
        var ordered: [String] = []
        for window in windowInfo {
            guard let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bundleIdentifier = bundleByProcess[owner],
                  !ordered.contains(bundleIdentifier),
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary),
                  bounds.width >= 50, bounds.height >= 50 else { continue }
            ordered.append(bundleIdentifier)
        }
        return ordered
    }
}

// MARK: - Accessibility (only ever called on WindowShortcutService.queue)

private enum LayoutAX {
    struct Window {
        let element: AXUIElement
        let title: String
        let frame: CGRect
    }

    /// Standard, visible windows of one process in AX order. Minimized and
    /// full-screen windows are skipped: they have no frame worth restoring.
    static func windows(of processIdentifier: pid_t, budget: TimeInterval = 1.5) throws -> [Window] {
        let deadline = Date().addingTimeInterval(budget)
        let app = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let elements: [AXUIElement] = try attribute(app, kAXWindowsAttribute) ?? []
        guard elements.count <= 100 else { throw WindowControlError.unsupported }
        var result: [Window] = []
        for element in elements {
            guard Date() < deadline else { throw WindowControlError.unresponsive }
            AXUIElementSetMessagingTimeout(element, 0.25)
            let role: String? = try attribute(element, kAXRoleAttribute)
            guard role == (kAXWindowRole as String) else { continue }
            let subrole: String? = try attribute(element, kAXSubroleAttribute)
            guard subrole == nil || subrole == (kAXStandardWindowSubrole as String) else { continue }
            let minimized: Bool = try attribute(element, kAXMinimizedAttribute) ?? false
            let fullScreen: Bool = try attribute(element, "AXFullScreen") ?? false
            guard !minimized, !fullScreen,
                  let position = try point(element, kAXPositionAttribute),
                  let size = try size(element, kAXSizeAttribute),
                  size.width >= 1, size.height >= 1 else { continue }
            let title: String = try attribute(element, kAXTitleAttribute) ?? ""
            result.append(.init(element: element, title: title, frame: CGRect(origin: position, size: size)))
        }
        return result
    }

    static func setFrame(_ element: AXUIElement, _ frame: CGRect) throws {
        AXUIElementSetMessagingTimeout(element, 1.0)
        var origin = frame.origin
        var size = frame.size
        guard let positionValue = AXValueCreate(.cgPoint, &origin),
              let sizeValue = AXValueCreate(.cgSize, &size) else {
            throw WindowControlError.unsupported
        }
        // Size, move, size: a window moving onto a larger display can be clamped
        // to its old screen before the move. Fixed-size windows only need the move.
        _ = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
        try check(AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, positionValue))
        _ = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) throws -> T? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if error == .attributeUnsupported || error == .noValue { return nil }
        try check(error)
        return value as? T
    }

    private static func axValue(_ element: AXUIElement, _ name: String) throws -> AXValue? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if error == .attributeUnsupported || error == .noValue { return nil }
        try check(error)
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    private static func point(_ element: AXUIElement, _ name: String) throws -> CGPoint? {
        guard let value = try axValue(element, name) else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    private static func size(_ element: AXUIElement, _ name: String) throws -> CGSize? {
        guard let value = try axValue(element, name) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }

    private static func check(_ error: AXError) throws {
        guard error != .success else { return }
        switch error {
        case .apiDisabled: throw WindowControlError.permission
        case .invalidUIElement: throw WindowControlError.unavailable
        case .cannotComplete: throw WindowControlError.unresponsive
        default: throw WindowControlError.unsupported
        }
    }
}

struct WorkspaceCapture: Sendable {
    var windows: [WindowPlacement]
    var unreadableApplications: Int
}

struct LayoutRestoreReport: Sendable {
    var placed = 0
    var unmatched = 0
    var offscreen = 0
    var issue: String?
}

extension WindowShortcutService {
    /// Reads the frames of the given processes' windows. Called only from an
    /// explicit "Save Layout" action in Settings.
    func captureLayout(
        _ targets: [(bundleIdentifier: String, processIdentifier: pid_t)]
    ) async throws -> WorkspaceCapture {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard AXIsProcessTrusted() else {
                    continuation.resume(throwing: WindowControlError.permission)
                    return
                }
                var capture = WorkspaceCapture(windows: [], unreadableApplications: 0)
                for target in targets {
                    do {
                        let windows = try LayoutAX.windows(of: target.processIdentifier)
                        capture.windows += windows.prefix(50).map {
                            WindowPlacement(
                                bundleIdentifier: target.bundleIdentifier,
                                title: String($0.title.prefix(1024)),
                                x: $0.frame.minX.rounded(), y: $0.frame.minY.rounded(),
                                width: $0.frame.width.rounded(), height: $0.frame.height.rounded()
                            )
                        }
                    } catch WindowControlError.permission {
                        continuation.resume(throwing: WindowControlError.permission)
                        return
                    } catch {
                        // One unresponsive app must not cost the whole layout.
                        capture.unreadableApplications += 1
                    }
                }
                capture.windows = Array(capture.windows.prefix(ConfigurationValidator.maximumWindowsPerLayout))
                continuation.resume(returning: capture)
            }
        }
    }

    /// Bounded waits for apps whose windows may not be readable yet. A launched
    /// app needs time to open its windows; an app this switch just unhid can
    /// report no windows to Accessibility until the unhide has gone through.
    static let launchWait: TimeInterval = 8
    static let unhideWait: TimeInterval = 2

    /// Moves live windows to their saved frames. Apps that were already visible
    /// are placed immediately; apps in `waiting` get up to their budget (seconds
    /// from the start of the restore) for their saved windows to appear. No
    /// other process is read.
    func restoreLayout(
        _ placements: [WindowPlacement],
        screens: [CGRect],
        waiting: [String: TimeInterval]
    ) async -> LayoutRestoreReport {
        await withCheckedContinuation { continuation in
            queue.async {
                var report = LayoutRestoreReport()
                guard AXIsProcessTrusted() else {
                    report.issue = "Allow Accessibility in System Settings to restore window positions."
                    continuation.resume(returning: report)
                    return
                }
                var order: [String] = []
                for placement in placements where !order.contains(placement.bundleIdentifier) {
                    order.append(placement.bundleIdentifier)
                }
                // Shortest wait first so a slow launch never delays the rest.
                order = order.enumerated()
                    .sorted { (waiting[$0.element] ?? 0, $0.offset) < (waiting[$1.element] ?? 0, $1.offset) }
                    .map(\.element)
                let start = Date()

                for bundleIdentifier in order {
                    let saved = placements.filter { $0.bundleIdentifier == bundleIdentifier }
                    let shouldWait = waiting[bundleIdentifier] != nil
                    let waitDeadline = start.addingTimeInterval(waiting[bundleIdentifier] ?? 0)
                    var live: [LayoutAX.Window] = []
                    repeat {
                        if let application = NSRunningApplication
                            .runningApplications(withBundleIdentifier: bundleIdentifier)
                            .first(where: { !$0.isTerminated }) {
                            live = (try? LayoutAX.windows(of: application.processIdentifier)) ?? []
                        }
                        if !shouldWait || live.count >= saved.count { break }
                        Thread.sleep(forTimeInterval: 0.2)
                    } while Date() < waitDeadline

                    let pairs = WorkspaceLayoutMatcher.match(saved: saved, live: live.map(\.title))
                    report.unmatched += saved.count - pairs.count
                    for pair in pairs {
                        let placement = saved[pair.saved]
                        guard WorkspaceGeometry.isReachable(placement, on: screens) else {
                            report.offscreen += 1
                            continue
                        }
                        let frame = CGRect(x: placement.x, y: placement.y, width: placement.width, height: placement.height)
                        if live[pair.live].frame == frame {
                            report.placed += 1
                        } else if (try? LayoutAX.setFrame(live[pair.live].element, frame)) != nil {
                            report.placed += 1
                        } else {
                            report.unmatched += 1
                        }
                    }
                }
                continuation.resume(returning: report)
            }
        }
    }
}

// MARK: - Switching

struct WorkspaceSwitchResult: Sendable {
    var outcome: SwitchOutcome = .ignored
    var placedWindows = 0
    var issue: String?
}

@MainActor
enum WorkspaceSwitcher {
    /// Current display arrangement in Accessibility coordinates.
    static func currentDisplays() -> (screens: [CGRect], key: String) {
        let screens = WorkspaceGeometry.accessibilityFrames(cocoaFrames: NSScreen.screens.map(\.frame))
        return (screens, WorkspaceGeometry.displayKey(for: screens))
    }

    /// Regular, unhidden apps that are not KeyChord, in launch order.
    static func visibleApplications() -> [String] {
        candidateApplications().map(\.bundleIdentifier)
    }

    /// Apps with a normal window on the current Space, frontmost first. Called
    /// once, only from the explicit New Workspace action. The window list is read
    /// for owner process, layer, bounds and alpha only: no titles, so it needs no
    /// Screen Recording permission, and nothing here runs on a timer.
    static func applicationsWithWindowsOnScreen() -> [String] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return WorkspaceWindowFilter.applications(
            windowInfo: info,
            candidates: candidateApplications()
        )
    }

    private static func candidateApplications() -> [(bundleIdentifier: String, processIdentifier: pid_t)] {
        NSWorkspace.shared.runningApplications.compactMap { application in
            guard application.activationPolicy == .regular,
                  !application.isHidden,
                  application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let bundleIdentifier = application.bundleIdentifier else { return nil }
            return (bundleIdentifier, application.processIdentifier)
        }
    }

    static func capture(_ workspace: WorkspaceDefinition) async throws -> (layout: WorkspaceLayout, unreadable: Int) {
        let targets = workspace.applications.compactMap { bundleIdentifier -> (String, pid_t)? in
            guard let application = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleIdentifier).first else { return nil }
            return (bundleIdentifier, application.processIdentifier)
        }
        let capture = try await WindowShortcutService.shared.captureLayout(
            targets.map { (bundleIdentifier: $0.0, processIdentifier: $0.1) }
        )
        let layout = WorkspaceLayout(displayKey: currentDisplays().key, windows: capture.windows)
        return (layout, capture.unreadableApplications)
    }

    static func perform(_ workspace: WorkspaceDefinition) async -> WorkspaceSwitchResult {
        NSLog("KeyChord switching to workspace %@ (%ld apps)", workspace.id, workspace.applications.count)
        let workspaceApplications = Set(workspace.applications)
        var launched = Set<String>()
        var unhidden = Set<String>()
        var missing = 0

        for (index, bundleIdentifier) in workspace.applications.enumerated() {
            if let application = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleIdentifier).first {
                if application.isHidden {
                    _ = application.unhide()
                    unhidden.insert(bundleIdentifier)
                }
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = index == 0
                configuration.addsToRecentItems = false
                NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                    if let error {
                        NSLog("KeyChord could not launch %@: %@", bundleIdentifier, error.localizedDescription)
                    }
                }
                launched.insert(bundleIdentifier)
            } else {
                missing += 1
            }
        }

        activatePrimary(of: workspace)
        if workspace.hideOtherApplications {
            for application in NSWorkspace.shared.runningApplications {
                guard application.activationPolicy == .regular,
                      !application.isHidden,
                      application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                      let bundleIdentifier = application.bundleIdentifier,
                      !workspaceApplications.contains(bundleIdentifier) else { continue }
                _ = application.hide()
            }
        }

        var result = WorkspaceSwitchResult(outcome: launched.isEmpty ? .activated : .launched)
        let displays = currentDisplays()
        // Prefer the layout saved for this exact arrangement; otherwise fall back
        // to the newest one and let the reachability check skip what won't fit.
        if let layout = workspace.layout(for: displays.key) ?? workspace.layouts.last,
           !layout.windows.isEmpty {
            let report = await WindowShortcutService.shared.restoreLayout(
                layout.windows, screens: displays.screens,
                waiting: Dictionary(
                    unhidden.map { ($0, WindowShortcutService.unhideWait) }
                        + launched.map { ($0, WindowShortcutService.launchWait) },
                    uniquingKeysWith: max
                )
            )
            result.placedWindows = report.placed
            result.issue = report.issue
            NSLog(
                "KeyChord workspace %@ placed %ld windows (%ld unmatched, %ld off-screen)",
                workspace.id, report.placed, report.unmatched, report.offscreen
            )
            // Moving windows can reorder them; bring the primary app back to front.
            activatePrimary(of: workspace)
        }
        if result.issue == nil, missing > 0 {
            result.issue = missing == 1
                ? "One app in “\(workspace.name)” is not installed."
                : "\(missing) apps in “\(workspace.name)” are not installed."
        }
        return result
    }

    private static func activatePrimary(of workspace: WorkspaceDefinition) {
        guard let primary = workspace.applications.first,
              let application = NSRunningApplication.runningApplications(withBundleIdentifier: primary).first else {
            return
        }
        _ = application.activate(options: [.activateAllWindows])
    }
}
