import Carbon
import Foundation

struct HotKeyRegistration: Equatable {
    let shortcut: ShortcutDefinition
    let error: OSStatus?
    /// Set when the chord switches a workspace; `shortcut` is then its chord.
    var workspace: WorkspaceDefinition? = nil
}

private func carbonHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }
    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    // Carbon invokes this synchronously on the application event loop. The event
    // is borrowed only for this call and never crosses a queue or suspension.
    nonisolated(unsafe) let borrowedEvent = event
    return MainActor.assumeIsolated { manager.handle(event: borrowedEvent) }
}

@MainActor
final class HotKeyManager {
    private static let signature: OSType = 0x4B43_4844 // "KCHD"

    private let switcher: ApplicationSwitcher
    private let statistics: UsageStatisticsStore?
    private var eventHandler: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var shortcutsByID: [UInt32: HotKeyRegistration] = [:]
    private var pressGate = HotKeyPressGate()
    private var windowOperation: Task<Void, Never>?
    private var recordingObserver: NSObjectProtocol?
    private var configuredShortcuts: [ShortcutDefinition] = []
    private var configuredWorkspaces: [WorkspaceDefinition] = []
    private var isRecording = false
    var onRegistrationsChanged: (([HotKeyRegistration]) -> Void)?
    var onWindowResult: ((ShortcutDefinition, WindowSwitchResult) -> Void)?
    var onWorkspaceResult: ((WorkspaceDefinition, WorkspaceSwitchResult) -> Void)?

    init(
        switcher: ApplicationSwitcher = ApplicationSwitcher(),
        statistics: UsageStatisticsStore? = nil
    ) {
        self.switcher = switcher
        self.statistics = statistics
        recordingObserver = NotificationCenter.default.addObserver(
            forName: .shortcutRecordingChanged, object: nil, queue: .main
        ) { [weak self] notification in
            let recording = notification.object as? Bool ?? false
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isRecording = recording
                if recording {
                    self.removeHotKeys()
                } else {
                    let registrations = self.register(
                        self.configuredShortcuts,
                        workspaces: self.configuredWorkspaces
                    )
                    self.onRegistrationsChanged?(registrations)
                }
            }
        }
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            )
        ]
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyHandler,
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        if status != noErr {
            NSLog("KeyChord could not install its hot-key handler: %d", status)
        }
    }

    isolated deinit {
        if let recordingObserver { NotificationCenter.default.removeObserver(recordingObserver) }
        unregisterAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }

    func register(
        _ shortcuts: [ShortcutDefinition],
        workspaces: [WorkspaceDefinition] = []
    ) -> [HotKeyRegistration] {
        removeHotKeys()
        configuredShortcuts = shortcuts
        configuredWorkspaces = workspaces
        guard !isRecording else { return [] }
        var results: [HotKeyRegistration] = []
        let entries = shortcuts.filter(\.enabled).map { HotKeyRegistration(shortcut: $0, error: nil) }
            + workspaces.filter(\.enabled).map {
                HotKeyRegistration(shortcut: $0.chord, error: nil, workspace: $0)
            }

        for (offset, entry) in entries.enumerated() {
            let shortcut = entry.shortcut
            guard let keyCode = KeyCodeResolver.resolve(shortcut.key) else {
                results.append(.init(shortcut: shortcut, error: OSStatus(paramErr), workspace: entry.workspace))
                continue
            }

            let identifier = UInt32(offset + 1)
            var hotKeyReference: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(
                signature: Self.signature,
                id: identifier
            )
            let status = RegisterEventHotKey(
                keyCode,
                shortcut.carbonModifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                // Non-exclusive registration can return success even while an
                // exclusive registration in another process suppresses every
                // event. Claim ownership so "registered" always means this
                // handler will actually receive the shortcut.
                OptionBits(kEventHotKeyExclusive),
                &hotKeyReference
            )

            if status == noErr, let hotKeyReference {
                hotKeyRefs.append(hotKeyReference)
                shortcutsByID[identifier] = entry
                results.append(entry)
            } else {
                results.append(.init(shortcut: shortcut, error: status, workspace: entry.workspace))
            }
        }

        return results
    }

    func unregisterAll() {
        configuredShortcuts = []
        configuredWorkspaces = []
        removeHotKeys()
    }

    private func removeHotKeys() {
        for reference in hotKeyRefs {
            UnregisterEventHotKey(reference)
        }
        hotKeyRefs.removeAll()
        shortcutsByID.removeAll()
        pressGate.reset()
    }

    /// Performs the same activation flow a hot-key press would trigger.
    /// Used by menu-bar items so clicking an entry matches pressing its shortcut.
    func perform(_ shortcut: ShortcutDefinition) {
        // Keep slow Accessibility IPC out of the Carbon callback and coalesce
        // presses while a window action is in flight instead of queuing stale toggles.
        if shortcut.windowTarget != nil {
            guard windowOperation == nil else { return }
            windowOperation = Task { @MainActor [weak self] in
                let result = await WindowShortcutService.shared.perform(shortcut)
                guard let self else { return }
                self.windowOperation = nil
                self.statistics?.record(shortcut, outcome: result.outcome)
                self.onWindowResult?(shortcut, result)
            }
            return
        }
        let outcome = switcher.perform(shortcut)
        statistics?.record(shortcut, outcome: outcome)
    }

    /// Switches a workspace. Shares the in-flight guard with window shortcuts:
    /// both use the serial Accessibility queue, and a second press while a
    /// layout is still being restored would only queue a stale switch.
    /// Workspace switches are not counted in the per-app usage statistics.
    func perform(workspace: WorkspaceDefinition) {
        guard windowOperation == nil else { return }
        windowOperation = Task { @MainActor [weak self] in
            let result = await WorkspaceSwitcher.perform(workspace)
            guard let self else { return }
            self.windowOperation = nil
            self.onWorkspaceResult?(workspace, result)
        }
    }

    fileprivate func handle(event: EventRef) -> OSStatus {
        var hotKeyID = EventHotKeyID()
        let status = withUnsafeMutablePointer(to: &hotKeyID) { pointer in
            GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                pointer
            )
        }
        guard status == noErr,
              hotKeyID.signature == Self.signature,
              let registration = shortcutsByID[hotKeyID.id] else {
            return OSStatus(eventNotHandledErr)
        }

        let eventKind = GetEventKind(event)
        if eventKind == UInt32(kEventHotKeyReleased) {
            pressGate.release(hotKeyID.id)
            return noErr
        }
        if eventKind == UInt32(kEventHotKeyPressed),
           pressGate.acceptPress(hotKeyID.id) {
            if let workspace = registration.workspace {
                perform(workspace: workspace)
            } else {
                perform(registration.shortcut)
            }
        }
        return noErr
    }
}

struct HotKeyPressGate {
    private var heldHotKeyIDs = Set<UInt32>()

    mutating func acceptPress(_ id: UInt32) -> Bool {
        heldHotKeyIDs.insert(id).inserted
    }

    mutating func release(_ id: UInt32) {
        heldHotKeyIDs.remove(id)
    }

    mutating func reset() {
        heldHotKeyIDs.removeAll()
    }
}
