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

    @Test func theEventAndItsLiveCopyShareOneList() {
        let (cars, defaults) = store()
        cars.toggle(7, in: "local")
        cars.toggle(9, in: "live")
        cars.share("local", with: "live")
        #expect(cars.followed(in: "live") == [7, 9])
        #expect(cars.followed(in: "local") == [7, 9])
        cars.toggle(7, in: "local")
        cars.toggle(3, in: "live")
        let reopened = FollowedCars(defaults: defaults)
        #expect(reopened.followed(in: "live") == [9, 3])
        #expect(reopened.followed(in: "local") == [9, 3])
    }

    @Test func sharingAListDropsNoOlderEvent() {
        let (cars, _) = store()
        for i in 1...FollowedCars.eventsKept { cars.toggle(1, in: "e\(i)") }
        cars.share("e\(FollowedCars.eventsKept)", with: "live")
        #expect(cars.followed(in: "e1") == [1])
        #expect(cars.followed(in: "live") == [1])
    }

    @Test func anEventPublishedAtANewAddressTakesItsListAlong() {
        let (cars, _) = store()
        cars.share("local", with: "old")
        cars.toggle(7, in: "local")
        cars.share("local", with: "new")
        #expect(cars.followed(in: "new") == [7])
        cars.toggle(7, in: "new")
        #expect(cars.followed(in: "local").isEmpty)
    }

    @Test func aListSavedByAnOlderVersionIsRead() {
        let (_, defaults) = store()
        defaults.set(Data(#"{"byEvent":{"a":[7]},"order":["a"]}"#.utf8), forKey: "AXtimeFollowedCars")
        #expect(FollowedCars(defaults: defaults).followed(in: "a") == [7])
    }

    @Test func theSameAddressAndIdOnAnotherDayIsAnotherEvent() {
        func key(_ date: String) -> String {
            let event = Event(
                id: 8, clubId: 2, name: "Points Event", date: date, isLive: true, conePenaltyMs: 2000,
                currentRunGroupId: nil, runGroups: [])
            return LocalEventModel(
                event: event, serverURL: URL(string: "http://10.0.0.5:5181")!, reader: FakeResultsReader(),
                realtime: FakeRealtime(),
                cache: ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
            ).followKey
        }
        #expect(key("2027-04-18") == key("2027-04-18"))
        #expect(key("2027-04-18") != key("2027-05-02"))
    }

    @Test func theSharedKeyIsTheLiveScreensOwnKey() {
        let page = URL(string: "https://bay.axti.me/e/opener")!
        let local = LocalEventModel(
            event: Event.sample, serverURL: URL(string: "http://10.0.0.5:5181")!, reader: FakeResultsReader(),
            realtime: FakeRealtime(), liveURL: page,
            cache: ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
        #expect(local.liveFollowKey == LiveEventModel.followKey(clubURL: URL(string: "https://bay.axti.me")!, pathId: "opener"))
    }
}
