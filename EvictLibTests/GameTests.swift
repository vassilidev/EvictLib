import Foundation
import Photos
import Testing
@testable import EvictLib

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Paris")!
    return c
}()

private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
}

private func photo(_ id: String, _ date: Date?, size: Int64 = 1, favorite: Bool = false) -> Item {
    Item(id: id, kind: .photo, size: size, date: date, isFavorite: favorite)
}

struct GameTests {
    @Test func onThisDayIsLastYearFirstThenShootingOrder() {
        let items = [
            photo("2022-evening", date(2022, 12, 20, 20)),
            photo("2024", date(2024, 12, 20)),
            photo("2022-morning", date(2022, 12, 20, 8)),
            photo("other-day", date(2024, 12, 21)),
            photo("today", date(2026, 12, 20, 9)),
            photo("undated", nil),
        ]
        let (memories, week) = Decks.onThisDay(items, today: date(2026, 12, 20), calendar: cal)
        #expect(!week)
        #expect(memories.map(\.id) == ["2024", "2022-morning", "2022-evening"])
        #expect(memories.map(\.yearsAgo) == [2, 4, 4])
    }

    @Test func onThisDayFallsBackToTheWeekAcrossNewYear() {
        let items = [
            photo("near", date(2025, 1, 1)),        // 2 days after Dec 30, 2024
            photo("far", date(2024, 12, 20)),
            photo("this-year", date(2025, 12, 31)),
        ]
        let (memories, week) = Decks.onThisDay(items, today: date(2025, 12, 30), calendar: cal)
        #expect(week)
        #expect(memories == [Memory(id: "near", yearsAgo: 1)])
    }

    @Test func dailyPickIsStableForADayAndChangesTheNext() {
        let pool = (0..<200).map { photo("p\($0)", nil) }
        let today = Decks.daily(pool, count: 10, day: date(2026, 12, 20), calendar: cal)
        #expect(today.count == 10)
        #expect(Set(today).count == 10)
        #expect(Decks.daily(pool.reversed(), count: 10, day: date(2026, 12, 20, 23), calendar: cal) == today)
        #expect(Decks.daily(pool, count: 10, day: date(2026, 12, 21), calendar: cal) != today)
        #expect(Decks.daily(Array(pool.prefix(3)), count: 10, day: date(2026, 12, 20), calendar: cal).count == 3)
    }

    @Test func streakCountsConsecutiveDaysOnly() {
        var s = Streak()
        s.complete(on: date(2026, 12, 18), calendar: cal)
        s.complete(on: date(2026, 12, 18, 22), calendar: cal)      // same day twice
        s.complete(on: date(2026, 12, 19), calendar: cal)
        #expect(s.count == 2)
        #expect(s.current(today: date(2026, 12, 20), calendar: cal) == 2)    // still alive until tonight
        #expect(s.current(today: date(2026, 12, 21), calendar: cal) == 0)
        s.complete(on: date(2026, 12, 22), calendar: cal)
        #expect(s.count == 1)
        #expect(s.best == 2)
    }

    @Test func duelKeepsTheWinnerOnTop() {
        var d = Duel([["a", "b", "c"], ["solo"], ["x", "y"]])
        #expect(d.groups.count == 2)                // a group of one has nothing to compare
        #expect(d.pair! == ("a", "b"))
        #expect(d.upcoming == ["c"])
        #expect(d.keep("b") == "a")
        #expect(d.pair! == ("b", "c"))
        #expect(d.upcoming == ["x", "y"])
        d.keepBoth()
        #expect(d.group == 1)
        #expect(d.keep("nope") == nil)
        d.skipGroup()
        #expect(d.pair == nil)
    }

    @Test func duelDeletesBoth() {
        var d = Duel([["a", "b", "c", "d", "e"], ["x", "y", "z"], ["m", "n"]])
        #expect(d.deleteBoth() == ["a", "b"])
        #expect(d.pair! == ("c", "d"))
        #expect(d.keep("d") == "c")
        #expect(d.pair! == ("d", "e"))
        #expect(d.deleteBoth() == ["d", "e"])       // the winner so far can go too
        #expect(d.pair! == ("x", "y"))
        #expect(d.deleteBoth() == ["x", "y"])       // z is left alone
        #expect(d.pair! == ("m", "n"))
        #expect(d.deleteBoth() == ["m", "n"])
        #expect(d.pair == nil)
        #expect(d.deleteBoth().isEmpty)
    }

    @Test func duelForgetsPhotosDeletedElsewhere() {
        var d = Duel([["a", "b", "c"], ["x", "y"], ["m", "n"]])
        #expect(d.keep("b") == "a")
        d.prune { $0 != "a" }                       // already judged: still b against c
        #expect(d.pair! == ("b", "c"))
        d.prune { !["a", "b", "x"].contains($0) }   // c and y are alone: nothing left to compare them with
        #expect(d.pair! == ("m", "n"))
        d.prune { _ in false }
        #expect(d.pair == nil)
    }

    @Test func interruptedCleanupForgetsPlainDeletes() {
        let left = Library.resumable(["plain": .delete, "replaced": .delete, "waiting": .still], replaced: ["replaced": Replacement(id: "new", size: 1, modified: nil)])
        #expect(left == ["replaced": .delete, "waiting": .still])
    }

    @Test func originalsOnlyGoWhileTheirNewVersionExists() {
        let t = Date(timeIntervalSince1970: 0)
        let replaced = ["ok": Replacement(id: "ok2", size: 1, modified: t), "orphan": Replacement(id: "gone", size: 1, modified: t),
                        "edited": Replacement(id: "edited2", size: 1, modified: t)]
        let safe = Library.replaceable(["ok", "orphan", "edited", "plain"], replaced, alive: ["ok2", "edited2"],
                                       modified: ["ok": t, "orphan": t, "edited": t.addingTimeInterval(9)])
        #expect(safe == ["ok", "plain"])
    }

    @Test func aGroupAlwaysKeepsOne() {
        let c = Cluster(id: "a", members: ["a", "b", "c"], keep: ["a"], similarity: 1)
        #expect(c.pruned(to: ["b": PHAsset(), "c": PHAsset()])?.keep == ["b"])
    }

    @Test func duelsSkipSortedItemsAndLeadWithTheBigStakes() {
        let small = Cluster(id: "s", members: ["s1", "s2"], keep: ["s2"], similarity: 0.9)
        let big = Cluster(id: "b", members: ["b1", "b2", "b3"], keep: ["b2"], similarity: 0.9)
        let gone = Cluster(id: "g", members: ["g1", "g2"], keep: ["g1"], similarity: 0.9)
        let sizes: [String: Int64] = ["s1": 1, "s2": 1, "b1": 50, "b2": 50, "b3": 50, "g1": 9, "g2": 9]
        let groups = Decks.duels([small, big, gone], open: { $0 != "g2" }, size: { sizes[$0]! })
        #expect(groups == [["b2", "b1", "b3"], ["s2", "s1"]])
    }
}
