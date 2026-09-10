import Foundation

/// Counters for one local calendar day, keyed by `ShortcutDefinition.statisticsKey`.
///
/// Bundle identifiers outlive shortcut IDs (an app can be renamed, removed and
/// re-added), so they are what the log remembers for app shortcuts. Text actions
/// have no app of their own and fall back to an `action:`-namespaced key.
/// Display names are resolved from the current configuration when a summary is
/// built.
struct UsageDay: Codable, Equatable, Sendable {
    var date: String
    var counts: [String: Int]

    var total: Int {
        counts.values.reduce(0, +)
    }
}

/// The persisted usage log.
///
/// Deliberately bounded: days older than `retainedDays` are dropped on every
/// write, so the file stays small and KeyChord never accumulates a long-term
/// record of what you were using months ago.
struct UsageLog: Codable, Equatable, Sendable {
    static let retainedDays = 30
    /// Backstop against a runaway file if a configuration ever churns through
    /// hundreds of bundle identifiers in a single day.
    static let maximumTrackedApps = 200

    var version: Int
    var days: [UsageDay]

    init(version: Int = 1, days: [UsageDay] = []) {
        self.version = version
        self.days = days
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case days
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        days = try container.decodeIfPresent([UsageDay].self, forKey: .days) ?? []
    }

    mutating func record(bundleIdentifier: String, on day: String) {
        guard !bundleIdentifier.isEmpty else { return }
        if let index = days.firstIndex(where: { $0.date == day }) {
            let isKnown = days[index].counts[bundleIdentifier] != nil
            guard isKnown || days[index].counts.count < Self.maximumTrackedApps else { return }
            days[index].counts[bundleIdentifier, default: 0] += 1
        } else {
            days.append(UsageDay(date: day, counts: [bundleIdentifier: 1]))
        }
    }

    /// Drops every day before `cutoff` (a `yyyy-MM-dd` key, which sorts
    /// lexicographically) and keeps the remainder in chronological order.
    mutating func prune(before cutoff: String) {
        days.removeAll { $0.date < cutoff }
        days.sort { $0.date < $1.date }
        if days.count > Self.retainedDays {
            days.removeFirst(days.count - Self.retainedDays)
        }
    }

    func counts(on day: String) -> [String: Int] {
        days.first { $0.date == day }?.counts ?? [:]
    }

    func totals(from cutoff: String) -> [String: Int] {
        var totals: [String: Int] = [:]
        for day in days where day.date >= cutoff {
            for (bundleIdentifier, count) in day.counts {
                totals[bundleIdentifier, default: 0] += count
            }
        }
        return totals
    }
}

enum UsageCalendar {
    /// Locale-independent, lexicographically sortable day key. Built from date
    /// components rather than a `DateFormatter` so it is cheap enough to call
    /// on the hot-key path.
    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    static func cutoffKey(
        for date: Date,
        retainedDays: Int = UsageLog.retainedDays,
        calendar: Calendar = .current
    ) -> String {
        let startOfDay = calendar.startOfDay(for: date)
        let cutoff = calendar.date(
            byAdding: .day,
            value: -(max(retainedDays, 1) - 1),
            to: startOfDay
        ) ?? startOfDay
        return dayKey(for: cutoff, calendar: calendar)
    }
}

/// A read-only view of the log, resolved against the current shortcut list.
struct UsageSummary: Equatable, Sendable {
    struct AppUsage: Identifiable, Equatable, Sendable {
        /// The log key, which is a bundle identifier for app shortcuts and an
        /// `action:` namespaced key for text actions.
        let bundleIdentifier: String
        /// The app whose icon represents this row, empty when there is none.
        let iconBundleIdentifier: String
        let name: String
        let shortcut: String
        let count: Int

        var id: String { bundleIdentifier }

        init(
            bundleIdentifier: String,
            iconBundleIdentifier: String? = nil,
            name: String,
            shortcut: String,
            count: Int
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.iconBundleIdentifier = iconBundleIdentifier ?? bundleIdentifier
            self.name = name
            self.shortcut = shortcut
            self.count = count
        }
    }

    struct DayBar: Identifiable, Equatable, Sendable {
        let key: String
        let label: String
        let count: Int
        let isToday: Bool

        var id: String { key }
    }

    let todayTotal: Int
    let windowTotal: Int
    let windowDays: Int
    /// Days in the window that saw at least one switch.
    let activeDays: Int
    let busiestDayTotal: Int
    let today: [AppUsage]
    let window: [AppUsage]
    let bars: [DayBar]
    /// Enabled shortcuts that never fired inside the window — chords you are
    /// paying for in muscle memory without getting anything back.
    let dormant: [AppUsage]
    let chordsUsed: Int
    let chordsEnabled: Int

    static let empty = UsageSummary(
        todayTotal: 0,
        windowTotal: 0,
        windowDays: UsageLog.retainedDays,
        activeDays: 0,
        busiestDayTotal: 0,
        today: [],
        window: [],
        bars: [],
        dormant: [],
        chordsUsed: 0,
        chordsEnabled: 0
    )

    /// Average switches per *active* day. Days you never touched the keyboard
    /// would only drag an average toward a number that means nothing.
    var dailyAverage: Int {
        guard activeDays > 0 else { return 0 }
        return Int((Double(windowTotal) / Double(activeDays)).rounded())
    }

    static func make(
        log: UsageLog,
        shortcuts: [ShortcutDefinition],
        reference: Date = Date(),
        barDays: Int = 14,
        windowDays: Int = UsageLog.retainedDays,
        calendar: Calendar = .current
    ) -> UsageSummary {
        let todayKey = dayKey(for: reference, calendar: calendar)
        let cutoff = UsageCalendar.cutoffKey(
            for: reference,
            retainedDays: windowDays,
            calendar: calendar
        )
        let shortcutsByKey = Dictionary(
            shortcuts.map { ($0.statisticsKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        func usage(_ counts: [String: Int]) -> [AppUsage] {
            counts
                .map { key, count in
                    let shortcut = shortcutsByKey[key]
                    return AppUsage(
                        bundleIdentifier: key,
                        iconBundleIdentifier: shortcut?.iconBundleIdentifier ?? key,
                        name: shortcut?.name ?? key,
                        shortcut: shortcut?.displayShortcut ?? "",
                        count: count
                    )
                }
                .sorted {
                    $0.count == $1.count
                        ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                        : $0.count > $1.count
                }
        }

        let windowTotals = log.totals(from: cutoff)
        let windowDaysWithUse = log.days.filter { $0.date >= cutoff && $0.total > 0 }
        let enabledShortcuts = shortcuts.filter { $0.enabled && !$0.key.isEmpty }
        let dormant = enabledShortcuts
            .filter { windowTotals[$0.statisticsKey, default: 0] == 0 }
            .map {
                AppUsage(
                    bundleIdentifier: $0.statisticsKey,
                    iconBundleIdentifier: $0.iconBundleIdentifier,
                    name: $0.name,
                    shortcut: $0.displayShortcut,
                    count: 0
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        var bars: [DayBar] = []
        let startOfToday = calendar.startOfDay(for: reference)
        for offset in stride(from: max(barDays, 1) - 1, through: 0, by: -1) {
            guard let date = calendar.date(
                byAdding: .day,
                value: -offset,
                to: startOfToday
            ) else { continue }
            let key = dayKey(for: date, calendar: calendar)
            bars.append(
                DayBar(
                    key: key,
                    label: date.formatted(.dateTime.weekday(.narrow)),
                    count: log.counts(on: key).values.reduce(0, +),
                    isToday: key == todayKey
                )
            )
        }

        return UsageSummary(
            todayTotal: log.counts(on: todayKey).values.reduce(0, +),
            windowTotal: windowTotals.values.reduce(0, +),
            windowDays: windowDays,
            activeDays: windowDaysWithUse.count,
            busiestDayTotal: windowDaysWithUse.map(\.total).max() ?? 0,
            today: usage(log.counts(on: todayKey)),
            window: usage(windowTotals),
            bars: bars,
            dormant: dormant,
            chordsUsed: enabledShortcuts.filter {
                windowTotals[$0.statisticsKey, default: 0] > 0
            }.count,
            chordsEnabled: enabledShortcuts.count
        )
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        UsageCalendar.dayKey(for: date, calendar: calendar)
    }
}

/// Counts switches and persists them next to the configuration file.
///
/// Every failure mode is silent: statistics are a nicety, and nothing here is
/// allowed to interfere with activating an app. Writes are coalesced so that a
/// burst of chords does not turn into a burst of disk writes.
///
/// Reachable both from the Carbon hot-key handler and from the settings window,
/// so its state is guarded by a lock rather than an actor.
final class UsageStatisticsStore: @unchecked Sendable {
    let fileURL: URL

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.harry.keychord.usage-statistics", qos: .utility)
    private let calendar: Calendar
    private var log = UsageLog()
    private var isEnabled = true
    private var isDirty = false
    private var flushScheduled = false

    init(fileURL: URL, calendar: Calendar = .current) {
        self.fileURL = fileURL
        self.calendar = calendar
        log = Self.load(from: fileURL)
    }

    func setEnabled(_ enabled: Bool) {
        lock.lock()
        isEnabled = enabled
        lock.unlock()
    }

    func record(
        _ shortcut: ShortcutDefinition,
        outcome: SwitchOutcome,
        at date: Date = Date()
    ) {
        guard outcome.countsAsSwitch else { return }
        let dayKey = UsageCalendar.dayKey(for: date, calendar: calendar)
        let cutoff = UsageCalendar.cutoffKey(for: date, calendar: calendar)

        lock.lock()
        guard isEnabled else {
            lock.unlock()
            return
        }
        log.record(bundleIdentifier: shortcut.statisticsKey, on: dayKey)
        log.prune(before: cutoff)
        isDirty = true
        let shouldSchedule = !flushScheduled
        flushScheduled = true
        lock.unlock()

        guard shouldSchedule else { return }
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.flush()
        }
    }

    func snapshot() -> UsageLog {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    func summary(for shortcuts: [ShortcutDefinition], reference: Date = Date()) -> UsageSummary {
        UsageSummary.make(
            log: snapshot(),
            shortcuts: shortcuts,
            reference: reference,
            calendar: calendar
        )
    }

    func reset() {
        lock.lock()
        log = UsageLog()
        isDirty = false
        lock.unlock()
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Writes any pending counts immediately. Called on quit, where the
    /// coalescing timer would otherwise lose the last few switches.
    func flush() {
        lock.lock()
        guard isDirty else {
            flushScheduled = false
            lock.unlock()
            return
        }
        let snapshot = log
        isDirty = false
        flushScheduled = false
        lock.unlock()
        Self.write(snapshot, to: fileURL)
    }

    private static func load(from fileURL: URL) -> UsageLog {
        guard let data = try? Data(contentsOf: fileURL), data.count <= 1_048_576 else {
            return UsageLog()
        }
        return (try? JSONDecoder().decode(UsageLog.self, from: data)) ?? UsageLog()
    }

    private static func write(_ log: UsageLog, to fileURL: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(log)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
        } catch {
            NSLog("KeyChord could not save usage statistics: %@", error.localizedDescription)
        }
    }
}
