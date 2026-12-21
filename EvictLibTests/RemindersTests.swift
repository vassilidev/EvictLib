import Foundation
import Testing
@testable import EvictLib

@Test func remindersCountFromTheLastVisit() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Paris")!
    let visit = cal.date(from: DateComponents(year: 2026, month: 3, day: 27, hour: 22, minute: 30))!   // DST starts on the 29th
    let weekly = Reminders.dates(after: visit, every: 7, at: 10 * 60, count: 4, calendar: cal)
    #expect(weekly.map { cal.component(.day, from: $0) } == [3, 10, 17, 24])
    #expect(weekly.allSatisfy { cal.component(.hour, from: $0) == 10 && cal.component(.minute, from: $0) == 0 })
    let daily = Reminders.dates(after: visit, every: 1, at: 8 * 60 + 15, count: 2, calendar: cal)
    #expect(daily.map { cal.dateComponents([.day, .hour, .minute], from: $0) }
            == [DateComponents(day: 28, hour: 8, minute: 15), DateComponents(day: 29, hour: 8, minute: 15)])
}

@Test func pitchLeadsWithTheBiggestWin() {
    #expect(Reminders.pitch(duplicates: 2_000_000_000, bursts: 3_000_000_000, live: 0, largest: 9_000_000_000)
            == "\(Int64(3_000_000_000).fileSize) can be freed from bursts.")
    #expect(Reminders.pitch(duplicates: 50_000_000, bursts: 0, live: 0, largest: 9_000_000_000).hasPrefix("Your 50 largest items"))
    #expect(Reminders.pitch(duplicates: 0, bursts: 0, live: 0, largest: 0) == "A few swipes are enough to free some space.")
}
