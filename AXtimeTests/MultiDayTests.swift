// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// Multi-day events (live L22): the combined results RM worked out, and the days together.
struct MultiDayTests {
    /// Day 2 of a weekend as live sends it: Ann and Bob drove both days, Dee only today, Cat
    /// only on day 1 (not back).
    private let snapshotJSON = #"""
    {
      "event": {"name": "Sunday", "date": "2027-04-12",
        "multiDay": {"name": "Spring Weekend", "dayNumber": 2, "dayCount": 2, "pointsFrom": "combined",
          "missingDay": "unranked", "days": [
            {"dayNumber": 1, "date": "2027-04-11", "name": "Saturday", "pathId": "2027-04-11-saturday"},
            {"dayNumber": 2, "date": "2027-04-12", "name": "Sunday", "pathId": "2027-04-12-sunday"}]}},
      "seq": 6,
      "participants": [
        {"id": 11, "firstName": "Ann", "carNumber": "1", "className": "SS", "bestMs": 45000,
         "combinedMs": 95000, "combinedPaxMs": 79135, "combinedDays": 2, "rankCombinedOverall": 1,
         "rankCombinedPax": 1, "rankCombinedClass": 1, "dayBestMs": [50000, 45000],
         "dayBestPaxMs": [41650, 37485], "previousDayId": 1},
        {"id": 12, "firstName": "Bob", "carNumber": "2", "className": "SS", "bestMs": 46000,
         "combinedMs": 97000, "combinedDays": 2, "rankCombinedOverall": 2, "diffCombinedOverallMs": 2000,
         "rankCombinedClass": 2, "dayBestMs": [51000, 46000], "dayBestPaxMs": [42483, 38318], "previousDayId": 2},
        {"id": 13, "firstName": "Dee", "carNumber": "3", "className": "STR", "bestMs": 47000,
         "combinedMs": 47000, "combinedDays": 1, "combinedFlags": 2, "dayBestMs": [0, 47000],
         "dayBestPaxMs": [0, 39151], "previousDayId": null}
      ],
      "runs": [],
      "stats": null,
      "notBack": [
        {"id": 3, "firstName": "Cat", "carNumber": "4", "className": "SS", "bestMs": 49000,
         "dayNumber": 1, "dayBestMs": [49000, 0], "dayBestPaxMs": [40817, 0], "pathId": "2027-04-11-saturday"}
      ]
    }
    """#

    private func snapshot() throws -> LiveEventSnapshot {
        try JSONDecoder().decode(LiveEventSnapshot.self, from: Data(snapshotJSON.utf8))
    }

    @Test func readsADayOfAMultiDayEvent() throws {
        let s = try snapshot()
        let days = try #require(s.event.multiDay)
        #expect(days.title == "Spring Weekend · Day 2 of 2")
        #expect(days.days.map(\.pathId) == ["2027-04-11-saturday", "2027-04-12-sunday"])
        #expect(days.missingDayRule == "A combined place needs a time on every day.")
        #expect(s.participants[0].dayBestMs == [50000, 45000])
        #expect(s.participants[2].previousDayId == nil)
        #expect(s.notBack.first?.lastDay == 1)
        #expect(s.notBack.first?.lastDayPathId == "2027-04-11-saturday")
        #expect(ResultsBoard.combinedDay(s.participants) == 2)
    }

    @Test func aOneDayEventAndOlderSnapshotsHaveNone() throws {
        let json = #"{"event": {"name": "Opener"}, "seq": 1, "participants": [{"id": 1}], "runs": []}"#
        let s = try JSONDecoder().decode(LiveEventSnapshot.self, from: Data(json.utf8))
        #expect(s.event.multiDay == nil)
        #expect(s.notBack.isEmpty)
        #expect(ResultsBoard.combinedDay(s.participants) == 0)
    }

    @Test func combinedOverallPlacesThenTheRest() throws {
        let s = try snapshot()
        let rows = ResultsBoard.combinedRows(today: s.participants, notBack: s.notBack, day: 2, view: .overall)
        #expect(rows.map(\.driver.firstName) == ["Ann", "Bob", "Dee", "Cat"])
        #expect(rows[0].timeMs == 95000)
        #expect(rows[1].gapMs == 2000)
        #expect(rows[2].rank == 0)
        #expect(rows[2].note == "No time on day 1")
        #expect(rows[3].note == "Day 1 only")
        #expect(rows[3].dayBests == [49000, 0])
        #expect(!rows[3].cameBack)
        #expect(rows[3].timeMs == 0)
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test func combinedClassAndPax() throws {
        let s = try snapshot()
        #expect(ResultsBoard.combinedClassGroups(today: s.participants, notBack: s.notBack) == ["SS", "STR"])
        let ss = ResultsBoard.combinedRows(today: s.participants, notBack: s.notBack, day: 2, view: .class, group: "SS")
        #expect(ss.map(\.driver.firstName) == ["Ann", "Bob", "Cat"])
        let pax = ResultsBoard.combinedRows(today: s.participants, notBack: s.notBack, day: 2, view: .pax)
        #expect(pax.first?.timeMs == 79135)
        #expect(pax.first?.dayBests == [41650, 37485])
    }

    @Test func aDriverWhoRegisteredLaterIsBack() throws {
        var s = try snapshot()
        var cat = ResultDriver(id: 14)
        cat.firstName = "Cat"
        cat.previousDayId = 3
        cat.dayBestMs = [49000, 0]
        s.participants.append(cat)
        let rows = ResultsBoard.combinedRows(today: s.participants, notBack: s.notBack, day: 2, view: .overall)
        #expect(rows.filter { $0.driver.firstName == "Cat" }.count == 1)
        #expect(rows.first { $0.driver.firstName == "Cat" }?.cameBack == true)
    }

    @Test func aChangedClassSaysWhyOnTheClassList() throws {
        var s = try snapshot()
        s.participants[1].combinedFlags = 1
        s.participants[1].rankCombinedClass = 0
        let ss = ResultsBoard.combinedRows(today: s.participants, notBack: s.notBack, day: 2, view: .class, group: "SS")
        #expect(ss.first { $0.driver.firstName == "Bob" }?.note == "Changed class, no combined place")
        let overall = ResultsBoard.combinedRows(today: s.participants, notBack: s.notBack, day: 2, view: .overall)
        #expect(overall.first { $0.driver.firstName == "Bob" }?.note == nil)
    }

    @Test func theDaysOfAnEventShareALine() throws {
        let json = #"""
        [{"pathId": "sun", "name": "Sunday", "date": "2027-04-12",
          "multiDay": {"name": "Spring Weekend", "dayNumber": 2, "dayCount": 2,
            "days": [{"dayNumber": 1, "date": "2027-04-11", "pathId": "sat"}, {"dayNumber": 2, "date": "2027-04-12", "pathId": "sun"}]},
          "combinedTop": {"firstName": "Ann", "lastName": "Driver", "carNumber": "1", "className": "SS", "ms": 95000}},
         {"pathId": "sat", "name": "Saturday", "date": "2027-04-11",
          "multiDay": {"name": "Spring Weekend", "dayNumber": 1, "dayCount": 2,
            "days": [{"dayNumber": 1, "date": "2027-04-11", "pathId": "sat"}, {"dayNumber": 2, "date": "2027-04-12", "pathId": "sun"}]},
          "combinedTop": null},
         {"pathId": "opener", "name": "Opener", "date": "2027-04-01", "locationName": "Packwood"}]
        """#
        let events = try JSONDecoder().decode([LiveEventSummary].self, from: Data(json.utf8))
        let items = EventListItem.group(events)
        #expect(items.map(\.event.pathId) == ["sun", "opener"])
        #expect(items[0].title == "Spring Weekend")
        #expect(items[0].subtitle == "2 days · 2027-04-11 – 2027-04-12")
        #expect(items[0].days.map(\.pathId) == ["sun", "sat"])
        #expect(items[0].event.combinedTop?.name == "Ann Driver")
        #expect(items[1].subtitle == "2027-04-01 · Packwood")
    }

    /// RM's `results:update` sends only the fields that changed: the combined ones stay.
    @MainActor @Test func aChangeFromRMKeepsTheCombinedFields() throws {
        var driver = ResultDriver(id: 11, carNumber: "1", className: "SS")
        driver.dayBestMs = [50000, 45000]
        driver.previousDayId = 1
        driver.combinedMs = 95000
        driver.rankCombinedOverall = 1
        driver.lastDay = 2
        let merged = try #require(LocalEventModel.merge(driver, with: ["id": .number(11), "rankCombinedOverall": .number(2)]))
        #expect(merged.rankCombinedOverall == 2)
        #expect(merged.dayBestMs == [50000, 45000])
        #expect(merged.previousDayId == 1)
        #expect(merged.combinedMs == 95000)
        #expect(merged.lastDay == 2)
    }
}
