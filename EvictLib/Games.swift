import Foundation
import UserNotifications

/// Short themed sorting sessions, played from the Play tab.
enum Game: String, CaseIterable, Identifiable, Hashable {
    case daily, onThisDay, sprint, duel
    var id: Self { self }
}

extension Notification.Name {
    /// Posted once a day, when every photo of the daily game is sorted.
    static let dailyGameCompleted = Notification.Name("dailyGameCompleted")
}

extension Library {
    /// Still waiting for a decision: not marked, not kept, not a favorite or album item.
    func needsSorting(_ i: Item) -> Bool { !marked.contains(i.id) && !kept.contains(i.id) && !i.isProtected }

    /// Decided, protected or gone from the library.
    func isSorted(_ id: String) -> Bool { byID[id].map { !needsSorting($0) } ?? true }
}

/// A photo taken around today's date in an earlier year.
struct Memory: Equatable {
    let id: String
    let yearsAgo: Int
}

enum Decks {
    /// Items from today's month and day in earlier years: last year first, each day in shooting order.
    /// When no earlier year has anything on that day, the same week (3 days either side) is used.
    static func onThisDay(_ items: [Item], today: Date, calendar cal: Calendar = .current) -> (memories: [Memory], week: Bool) {
        let t = cal.dateComponents([.year, .month, .day], from: today)
        guard let year = t.year else { return ([], false) }
        let dated = items.compactMap { i in i.date.map { (item: i, date: $0, c: cal.dateComponents([.year, .month, .day], from: $0)) } }

        var found = dated.compactMap { d -> (Item, Date, Int)? in
            guard let y = d.c.year, y < year, d.c.month == t.month, d.c.day == t.day else { return nil }
            return (d.item, d.date, year - y)
        }
        let week = found.isEmpty
        if week {
            let start = cal.startOfDay(for: today)
            var anchors: [Int: Date] = [:]
            func anchor(_ k: Int) -> Date {
                if let a = anchors[k] { return a }
                let a = cal.date(byAdding: .year, value: -k, to: start)!
                anchors[k] = a
                return a
            }
            found = dated.compactMap { d in
                guard let y = d.c.year else { return nil }
                let day = cal.startOfDay(for: d.date)
                // Around New Year, the same week can fall in the next or previous calendar year.
                for k in max(1, year - y - 1)...max(1, year - y + 1) {
                    if let gap = cal.dateComponents([.day], from: anchor(k), to: day).day, abs(gap) <= 3 { return (d.item, d.date, k) }
                }
                return nil
            }
        }
        let memories = found
            .sorted { $0.2 != $1.2 ? $0.2 < $1.2 : $0.1 < $1.1 }
            .map { Memory(id: $0.0.id, yearsAgo: $0.2) }
        return (memories, week)
    }

    /// The same random pick all day long, whatever the order of the pool.
    static func daily(_ pool: [Item], count: Int, day: Date, calendar cal: Calendar = .current) -> [String] {
        var rng = SplitMix(seed: UInt64(cal.ordinality(of: .day, in: .era, for: day) ?? 0))
        return Array(pool.map(\.id).sorted().shuffled(using: &rng).prefix(count))
    }

    /// Look-alike groups to compare two by two: only items still to sort, the best one first,
    /// groups with the most space at stake first.
    static func duels(_ clusters: [Cluster], open: (String) -> Bool, size: (String) -> Int64) -> [[String]] {
        clusters
            .compactMap { c -> (ids: [String], stake: Int64)? in
                let ids = c.members.filter(open)
                guard ids.count > 1 else { return nil }
                let ordered = ids.filter(c.keep.contains) + ids.filter { !c.keep.contains($0) }
                let sizes = ordered.map(size)
                return (ordered, sizes.reduce(0, +) - (sizes.max() ?? 0))
            }
            .sorted { $0.stake > $1.stake }
            .map(\.ids)
    }
}

/// Deterministic generator, so a day's pick can be rebuilt from its date.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Days in a row with the daily game finished.
struct Streak: Codable, Equatable {
    var last: Date?
    var count = 0
    var best = 0

    mutating func complete(on day: Date, calendar cal: Calendar = .current) {
        if let last, cal.isDate(last, inSameDayAs: day) { return }
        let yesterday = cal.date(byAdding: .day, value: -1, to: day)!
        count = last.map { cal.isDate($0, inSameDayAs: yesterday) } == true ? count + 1 : 1
        last = cal.startOfDay(for: day)
        best = max(best, count)
    }

    /// A streak survives until the end of the day after the last finished game.
    func current(today: Date, calendar cal: Calendar = .current) -> Int {
        guard let last else { return 0 }
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        return cal.isDate(last, inSameDayAs: today) || cal.isDate(last, inSameDayAs: yesterday) ? count : 0
    }
}

/// "This or That": the photo you keep meets the next one of its group; the other is marked for deletion.
struct Duel: Equatable {
    private(set) var groups: [[String]]
    private(set) var group = 0
    private(set) var champion = 0
    private(set) var challenger = 1

    init(_ groups: [[String]]) { self.groups = groups.filter { $0.count > 1 } }

    var pair: (champion: String, challenger: String)? {
        group < groups.count ? (groups[group][champion], groups[group][challenger]) : nil
    }

    /// The next photos to show, to load them ahead.
    var upcoming: [String] {
        guard group < groups.count else { return [] }
        let rest = groups[group].dropFirst(challenger + 1)
        return Array(rest.prefix(2)) + (rest.isEmpty && group + 1 < groups.count ? Array(groups[group + 1].prefix(2)) : [])
    }

    /// Keeps one side of the pair and returns the other one, to delete.
    mutating func keep(_ id: String) -> String? {
        guard let (a, b) = pair, id == a || id == b else { return nil }
        if id == b { champion = challenger }
        advance()
        return id == a ? b : a
    }

    mutating func keepBoth() { if pair != nil { advance() } }

    /// Drops both sides. Two photos left meet each other; one left alone was never judged, so it stays unsorted.
    mutating func deleteBoth() -> [String] {
        guard let (a, b) = pair else { return [] }
        champion = challenger + 1
        challenger = champion + 1
        if challenger >= groups[group].count { skipGroup() }
        return [a, b]
    }

    /// Leaves out photos deleted elsewhere: keeping one of those would delete its only remaining copy.
    mutating func prune(_ exists: (String) -> Bool) {
        guard group < groups.count, !groups[group...].joined().allSatisfy(exists) else { return }
        let current = [groups[group][champion]] + groups[group][challenger...]
        groups = groups[..<group] + ([current] + groups[(group + 1)...]).map { $0.filter(exists) }.filter { $0.count > 1 }
        champion = 0
        challenger = 1
    }

    mutating func skipGroup() {
        guard group < groups.count else { return }
        group += 1
        champion = 0
        challenger = 1
    }

    private mutating func advance() {
        challenger += 1
        if challenger == groups[group].count { skipGroup() }
    }
}

@MainActor @Observable
final class Games {
    static let shared = Games()
    static let dailyCountKey = "dailyCount"
    static let defaultDailyCount = 10
    static let sprintLength: TimeInterval = 60

    /// The Play tab's navigation; `open(_:)` starts a game from anywhere, a notification included.
    var path: [Game] = []

    struct State: Codable {
        var day: Date?
        var daily: [String] = []
        var streak = Streak()
        var sprintBest: Int64 = 0
    }
    private(set) var state: State = Store.load("games.plist") ?? State() { didSet { Store.save(state, "games.plist") } }

    func open(_ game: Game) { path = [game] }

    var dailyCount: Int {
        let n = UserDefaults.standard.integer(forKey: Self.dailyCountKey)
        return n > 0 ? n : Self.defaultDailyCount
    }

    var streak: Int { state.streak.current(today: .now) }
    var dailyDoneToday: Bool { state.streak.last.map(Calendar.current.isDateInToday) ?? false }
    var sprintBest: Int64 { state.sprintBest }

    /// Today's pick, nil until it has been drawn.
    var todayDeck: [String]? { state.day.map(Calendar.current.isDateInToday) == true ? state.daily : nil }

    /// Draws today's photos once; a new count applies right away as long as none of them is sorted.
    func prepareDaily(_ library: Library) -> [String] {
        guard !library.items.isEmpty else { return [] }
        if let deck = todayDeck(library) { return deck }
        var s = state
        s.day = Calendar.current.startOfDay(for: .now)
        s.daily = Decks.daily(library.items.filter(library.needsSorting), count: dailyCount, day: .now)
        state = s
        return s.daily
    }

    /// Today's pick, unless it was never drawn or nothing in it is sorted yet and the count has changed since.
    func todayDeck(_ library: Library) -> [String]? {
        todayDeck.flatMap { $0.count == dailyCount || $0.contains(where: library.isSorted) ? $0 : nil }
    }

    /// Counts the day once every photo of today's pick is sorted.
    func checkDaily(_ library: Library) {
        guard !library.items.isEmpty, !dailyDoneToday, let deck = todayDeck, !deck.isEmpty,
              deck.allSatisfy(library.isSorted) else { return }
        state.streak.complete(on: .now)
        NotificationCenter.default.post(name: .dailyGameCompleted, object: nil)
        Task { await DailyReminder.reschedule() }      // nothing more today
    }

    /// Returns true for a new record.
    func recordSprint(_ bytes: Int64) -> Bool {
        guard bytes > state.sprintBest else { return false }
        state.sprintBest = bytes
        return true
    }
}

/// The daily game's reminder: one notification a day at the chosen time, for the next week,
/// skipping today once it is played. Rescheduled on every visit, so it never runs out.
enum DailyReminder {
    static let enabledKey = "dailyReminder"
    static let timeKey = "dailyReminderTime"        // minutes after midnight
    static let defaultTime = 19 * 60
    static let route = "daily"
    static let ids = (0..<7).map { "daily.\($0)" }

    @MainActor static func reschedule() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: enabledKey) else { return }
        let minutes = defaults.object(forKey: timeKey) as? Int ?? defaultTime
        let games = Games.shared
        let cal = Calendar.current
        var scheduled = 0
        for offset in 0..<8 where scheduled < ids.count {
            if offset == 0 && games.dailyDoneToday { continue }
            guard let day = cal.date(byAdding: .day, value: offset, to: .now),
                  let fire = cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day),
                  fire > .now else { continue }
            let content = UNMutableNotificationContent()
            content.title = "Your Daily \(games.dailyCount) Is Ready"
            content.body = scheduled == 0 && games.streak > 0
                ? "Sort them to keep your \(games.streak)-day streak going."
                : "\(games.dailyCount) random photos from your library. Keep the best, delete the rest."
            content.sound = .default
            content.userInfo = ["route": route]
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: ids[scheduled], content: content, trigger: trigger))
            scheduled += 1
        }
    }

    /// Asks for permission the first time; false when notifications are off for EvictLib.
    static func authorize() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .notDetermined: return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default: return false
        }
    }
}

/// Opens the game a notification is about. Must be the delegate before launch ends, so cold starts are routed too.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.userInfo["route"] as? String == DailyReminder.route else { return }
        await MainActor.run { Games.shared.open(.daily) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
