// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

struct FollowWatchTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var nowMs: Double { now.timeIntervalSince1970 * 1000 }
    /// After the first seconds of watching.
    var later: Date { now.addingTimeInterval(FollowWatch.settle + 1) }

    func run(_ id: Int, driver: Int = 7, number: Int = 1, ms: Int = 50_000, cones: Int = 0,
             agoSeconds: Double = 10) -> ResultRun {
        ResultRun(id: id, participantId: driver, runNumber: number, driverRunNumber: number,
                  rawMs: ms, cones: cones, totalMs: ms + cones * 2000,
                  finishedAt: nowMs - agoSeconds * 1000)
    }

    @Test func theFirstLookOnlyRemembers() {
        var watch = FollowWatch()
        #expect(watch.look(at: [run(1)], following: [7], now: now).isEmpty)
    }

    @Test func aNewFinishOfAFollowedCarIsAnnounced() {
        var watch = FollowWatch()
        _ = watch.look(at: [run(1)], following: [7], now: now)
        let notices = watch.look(at: [run(1), run(2, number: 2), run(3, driver: 9)], following: [7], now: later)
        #expect(notices.map(\.run.id) == [2])
        #expect(notices.first?.kind == .finished)
    }

    @Test func aConeChangeIsAnnouncedOnce() {
        var watch = FollowWatch()
        _ = watch.look(at: [run(1)], following: [7], now: now)
        let notices = watch.look(at: [run(1, cones: 1)], following: [7], now: later)
        #expect(notices.map(\.kind) == [.changed])
        #expect(watch.look(at: [run(1, cones: 1)], following: [7], now: later).isEmpty)
    }

    @Test func anOldRunReadLateIsNotNew() {
        var watch = FollowWatch()
        _ = watch.look(at: [run(9, driver: 3)], following: [7], now: now)
        #expect(watch.look(at: [run(9, driver: 3), run(1, agoSeconds: 600)], following: [7], now: later).isEmpty)
    }

    @Test func whatArrivesWhileSettlingIsOnlyRemembered() {
        var watch = FollowWatch()
        _ = watch.look(at: [], following: [7], now: now)
        // The fresh read replacing the saved copy, a few seconds in.
        #expect(watch.look(at: [run(1, cones: 1)], following: [7], now: now.addingTimeInterval(3)).isEmpty)
        #expect(watch.look(at: [run(1, cones: 1)], following: [7], now: later).isEmpty)
    }

    @Test func thePhonesClockDoesNotMatter() {
        var watch = FollowWatch()
        let farOff = later.addingTimeInterval(3600)
        _ = watch.look(at: [run(1)], following: [7], now: now)
        #expect(watch.look(at: [run(1), run(2, number: 2)], following: [7], now: farOff).count == 1)
    }

    @Test func theCombinedClassPlaceOnACombinedScreen() {
        var driver = ResultDriver(id: 7, carNumber: "42", className: "STR")
        driver.rankClass = 4
        driver.rankCombinedClass = 1
        let notice = FollowNotice(kind: .finished, run: run(1, ms: 48_512))
        #expect(notice.text(driver: driver, combined: true) == "#42 STR · Run 1 · 48.512 · 1st in class")
    }

    @Test func aNewlyFollowedCarsRunsAreNotAnnounced() {
        var watch = FollowWatch()
        _ = watch.look(at: [run(1)], following: [], now: now)
        #expect(watch.look(at: [run(1)], following: [7], now: later).isEmpty)
        #expect(watch.look(at: [run(1), run(2, number: 2)], following: [7], now: later).count == 1)
    }

    @Test func theNoticeSaysTimeConesAndPlace() {
        var driver = ResultDriver(id: 7, carNumber: "42", className: "STR")
        driver.rankClass = 3
        let notice = FollowNotice(kind: .finished, run: run(1, number: 3, ms: 48_512, cones: 2))
        #expect(notice.text(driver: driver) == "#42 STR · Run 3 · 48.512 +2 = 52.512 · 3rd in class")
    }
}

@MainActor
struct FollowedCarsTests {
    func store() -> (FollowedCars, UserDefaults) {
        let defaults = UserDefaults(suiteName: "follow-\(UUID().uuidString)")!
        return (FollowedCars(defaults: defaults), defaults)
    }

    @Test func togglingFollowsAndUnfollowsAndIsKept() {
        let (cars, defaults) = store()
        cars.toggle(7, in: "a")
        #expect(cars.isFollowing(7, in: "a"))
        #expect(!cars.isFollowing(7, in: "b"))
        #expect(FollowedCars(defaults: defaults).followed(in: "a") == [7])
        cars.toggle(7, in: "a")
        #expect(cars.followed(in: "a").isEmpty)
    }

    @Test func onlyTheLatestEventsAreKept() {
        let (cars, _) = store()
        for i in 0...FollowedCars.eventsKept { cars.toggle(1, in: "e\(i)") }
        #expect(cars.followed(in: "e0").isEmpty)
        #expect(cars.followed(in: "e\(FollowedCars.eventsKept)") == [1])
    }
}
