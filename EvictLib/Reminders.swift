import Foundation
import Photos
import UserNotifications
import BackgroundTasks

/// Brings the user back: a regular reminder counted from the last visit, and a nudge when many new items arrive.
enum Reminders {
    static let refreshID = "com.vassilidev.evictlib.refresh"

    enum Key {
        static let every = "reminderDays"           // 0 = never
        static let time = "reminderTime"            // minutes after midnight
        static let newItems = "newItemsThreshold"   // 0 = never
        static let seen = "seenCount"               // library count when the app was last left
        static let nudged = "newItemsNudged"        // one nudge per absence
    }

    static let defaults: [String: Any] = [Key.every: 7, Key.time: 10 * 60, Key.newItems: 100]
    private static let reminderCount = 4
    private static let ids = (0..<reminderCount).map { "reminder.\($0)" } + ["newItems"]

    private static var settings: UserDefaults { .standard }
    private static var center: UNUserNotificationCenter { .current() }
    static var enabled: Bool { settings.integer(forKey: Key.every) > 0 || settings.integer(forKey: Key.newItems) > 0 }

    /// Asks in context, once: iOS never shows the prompt twice.
    @discardableResult static func authorize() async -> UNAuthorizationStatus {
        let status = await center.notificationSettings().authorizationStatus
        guard status == .notDetermined, enabled else { return status }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        return await center.notificationSettings().authorizationStatus
    }

    /// The user is back: whatever was planned or shown is out of date.
    static func visitStarted() {
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// The user leaves: reminders count from now, and the library as it is now is what they have seen.
    static func visitEnded(pitch: String) async {
        settings.set(libraryCount(), forKey: Key.seen)     // nil without full access: nothing to compare against later
        settings.set(false, forKey: Key.nudged)
        center.removePendingNotificationRequests(withIdentifiers: ids)
        scheduleRefresh()
        let every = settings.integer(forKey: Key.every)
        guard every > 0, [.authorized, .provisional].contains(await center.notificationSettings().authorizationStatus)
        else { return }
        let times = dates(after: .now, every: every, at: settings.integer(forKey: Key.time), count: reminderCount)
        for (n, date) in times.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = "Time for a quick cleanup"
            content.body = pitch
            content.sound = .default
            content.userInfo = ["route": "reminder"]
            let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: when, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "reminder.\(n)", content: content, trigger: trigger))
        }
        trace("reminders: every \(every) days, first on \(times.first?.formatted() ?? "-")")
    }

    /// The next few reminder times after a visit; past the last one, silence until the next visit.
    static func dates(after visit: Date, every days: Int, at minutes: Int, count: Int,
                      calendar: Calendar = .current) -> [Date] {
        let day = calendar.startOfDay(for: visit)
        return (1...count).compactMap { n in
            calendar.date(byAdding: .day, value: days * n, to: day)
                .flatMap { calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: $0) }
        }
    }

    /// The single biggest win right now, in one sentence.
    static func pitch(duplicates: Int64, bursts: Int64, live: Int64, largest: Int64) -> String {
        let wins: [(Int64, String)] = [(duplicates, "from duplicates"), (bursts, "from bursts"),
                                       (live, "by turning Live Photos into stills")]
        if let best = wins.max(by: { $0.0 < $1.0 }), best.0 >= 100_000_000 {
            return "\(best.0.fileSize) can be freed \(best.1)."
        }
        if largest > 0 { return "Your 50 largest items take \(largest.fileSize). Keep only the ones that matter." }
        return "A few swipes are enough to free some space."
    }

    // MARK: Background check

    static func scheduleRefresh() {
        guard settings.integer(forKey: Key.newItems) > 0 else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = .now.addingTimeInterval(6 * 3600)
        do { try BGTaskScheduler.shared.submit(request) } catch { trace("reminders: refresh not scheduled: \(error)") }
    }

    /// Runs whenever iOS allows it. Counting is cheap: nothing is scanned or measured here.
    static func checkNewItems() async {
        scheduleRefresh()
        let threshold = settings.integer(forKey: Key.newItems)
        guard threshold > 0, !settings.bool(forKey: Key.nudged),
              let seen = settings.object(forKey: Key.seen) as? Int, let count = libraryCount() else { return }
        let added = count - seen
        trace("reminders: \(added) new items since the last visit")
        guard added >= threshold else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(added) new photos and videos"
        content.body = "Sort them while you still remember which ones matter."
        content.sound = .default
        content.userInfo = ["route": "newItems"]
        do {
            try await center.add(UNNotificationRequest(identifier: "newItems", content: content, trigger: nil))
            settings.set(true, forKey: Key.nudged)
        } catch {
            trace("reminders: nudge failed: \(error)")
        }
    }

    private static func libraryCount() -> Int? {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return nil }
        return PHAsset.fetchAssets(with: nil).count
    }
}

extension Library {
    var reminderPitch: String {
        Reminders.pitch(duplicates: duplicates?.reduce(0) { $0 + gain($1) } ?? 0,
                        bursts: allBursts.reduce(0) { $0 + gain($1) },
                        live: items.reduce(0) { $0 + $1.liveGain },
                        largest: items.lazy.filter { !$0.isProtected }.prefix(50).reduce(0) { $0 + $1.size })
    }
}
