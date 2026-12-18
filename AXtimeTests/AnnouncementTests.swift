// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// What an event announces: which messages are news, and how they arrive from RM and from live.
@MainActor
struct AnnouncementTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var ms: Int { 1_800_000_000_000 }
    private let minute = 60_000

    private func message(_ number: Int, sent: Int, until: Int, group: Int? = nil) -> Announcement {
        Announcement(number: number, text: "m\(number)", runGroupId: group, at: ms + sent * minute, showUntil: ms + until * minute)
    }

    private func closed() -> ClosedAnnouncements {
        ClosedAnnouncements(defaults: UserDefaults(suiteName: "announcements-\(UUID().uuidString)")!)
    }

    @Test func showsWhatIsNewsAndNotClosed() {
        let feed = AnnouncementFeed()
        let closed = closed()
        let list = [message(3, sent: -1, until: 29), message(2, sent: -20, until: 10), message(1, sent: -200, until: -170)]
        feed.show(list, now: now)
        #expect(feed.news(at: now, closed: closed.ids).map(\.number) == [3, 2])
        closed.close(list[0])
        #expect(feed.news(at: now, closed: closed.ids).map(\.number) == [2])
        #expect(feed.news(at: now.addingTimeInterval(600), closed: closed.ids).isEmpty, "its time is up")
        #expect(feed.recent(at: now).count == 3, "all stay in the list")
        #expect(feed.recent(at: now.addingTimeInterval(86_400)).isEmpty, "until the next day")
    }

    /// RM can use a number again after restoring a backup: that's another message.
    @Test func aNumberUsedAgainIsNotClosed() {
        let closed = closed()
        closed.close(message(7, sent: -60, until: 60))
        let feed = AnnouncementFeed()
        feed.show([message(7, sent: -1, until: 60)], now: now)
        #expect(feed.news(at: now, closed: closed.ids).count == 1)
    }

    @Test func closedMessagesAreRemembered() {
        let defaults = UserDefaults(suiteName: "announcements-\(UUID().uuidString)")!
        ClosedAnnouncements(defaults: defaults).close(message(1, sent: 0, until: 30))
        #expect(ClosedAnnouncements(defaults: defaults).ids == [message(1, sent: 0, until: 30).id])
    }

    /// The event laptop's clock is an hour behind this phone's: RM's clock decides.
    @Test func goesByRMsClock() {
        let feed = AnnouncementFeed()
        feed.show([message(1, sent: -61, until: -31)], serverTime: ms - 60 * minute, now: now)
        #expect(feed.news(at: now, closed: []).count == 1)
        #expect(feed.news(at: now.addingTimeInterval(30 * 60), closed: []).isEmpty)
        #expect(feed.sent(feed.items[0]) == now.addingTimeInterval(-60))
    }

    @Test func onlyWhatComesInWhileFollowingIsAnArrival() {
        let feed = AnnouncementFeed()
        feed.show([message(1, sent: -1, until: 29)], now: now)
        #expect(feed.arrived == nil, "there when the screen opened")
        feed.show([message(2, sent: 0, until: 30), message(1, sent: -1, until: 29)], now: now)
        #expect(feed.arrived?.number == 2)
        // Taken off by the Time Keeper, and one sent long before the phone came back.
        feed.show([message(1, sent: -1, until: 29)], now: now)
        feed.show([message(3, sent: -10, until: 20), message(1, sent: -1, until: 29)], now: now)
        #expect(feed.arrived?.number == 2)
    }

    /// Results opens on a saved copy: what came since isn't an arrival, only what comes next.
    @Test func aSavedCopyDoesNotMakeArrivals() {
        let feed = AnnouncementFeed()
        feed.show([], now: now)
        feed.startOver()
        feed.show([message(1, sent: -1, until: 29)], now: now)
        #expect(feed.arrived == nil)
        feed.show([message(2, sent: 0, until: 30), message(1, sent: -1, until: 29)], now: now)
        #expect(feed.arrived?.number == 2)
    }

    @Test func followsRMsStreamOnlyWhenAsked() throws {
        let fake = FakeRealtime()
        let link = LiveLink(realtime: fake)
        link.announcementsOf = 9
        link.start()
        defer { link.stop() }
        let soon = Int(Date().timeIntervalSince1970 * 1000) + 30 * minute
        let item = JSONValue.parse(##"{"id":4,"eventId":9,"text":"Head to grid","runGroupId":2,"runGroup":{"id":2,"name":"Blue","color":"#2563eb"},"at":\##(soon - 31 * minute),"showUntil":\##(soon)}"##)!
        fake.push("announcements:init", .object(["eventId": .number(9), "seq": .number(1), "items": .array([])]))
        #expect(link.announcements.items.isEmpty)
        fake.push("announcements:update", .object(["eventId": .number(9), "seq": .number(2), "items": .array([item])]))
        #expect(link.announcements.items.first?.runGroup?.name == "Blue")
        #expect(link.announcements.arrived?.number == 4)

        let quiet = FakeRealtime()
        let without = LiveLink(realtime: quiet)
        without.start()
        defer { without.stop() }
        quiet.push("announcements:init", .object(["eventId": .number(9), "seq": .number(1), "items": .array([item])]))
        #expect(without.announcements.items.isEmpty)
    }

    /// live.axti.me's event names a message's run group by id, and older events have neither.
    @Test func readsThemFromLivesEvent() throws {
        let cache = ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: "announcements-\(UUID().uuidString)"))
        let club = URL(string: "https://bay.axti.me/")!
        cache.save(
            LiveEventSnapshot(event: LiveEventInfo(name: "Opener"), seq: 5, participants: [], runs: [], stats: nil),
            key: "event-\(LiveSite.cacheTag(club))-opener")
        let model = LiveEventModel(
            clubURL: club, pathId: "opener", cache: cache, client: LiveClient(baseURL: URL(string: "http://127.0.0.1:9/")!))
        #expect(model.announcements.items.isEmpty)
        let update = JSONValue.parse(##"""
        {"pathId":"opener","seq":6,"full":false,"removed":false,"rows":[],"event":{"currentRunGroupId":2,
         "runGroups":[{"id":2,"name":"Blue","color":"#2563eb","label":"B"}],
         "announcements":[{"id":4,"text":"Head to grid","runGroupId":2,"at":1000,"showUntil":2000}]}}
        """##)!
        model.apply(try update.decode(LiveUpdate.self))
        #expect(model.announcements.items.first?.runGroup == RunGroup(id: 2, name: "Blue", color: "#2563eb"))
        #expect(model.event.currentRunGroupId == 2)
        #expect(model.runGroupOnCourse() == nil, "not while it isn't followed live")
    }

    /// An event's date is a day where the club is, whatever the phone's time zone says.
    @Test(arguments: ["Pacific/Kiritimati", "Pacific/Pago_Pago"])
    func theRunGroupOnCourseGoesByTheClubsDay(zone: String) async throws {
        let cache = ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: "day-\(UUID().uuidString)"))
        let club = URL(string: "https://bay.axti.me/")!
        var event = LiveEventInfo(name: "Opener")
        event.date = "2026-12-18"
        event.runGroups = [LiveRunGroup(id: 2, name: "Blue", color: "#2563eb", label: "B")]
        event.currentRunGroupId = 2
        cache.save(
            LiveEventSnapshot(event: event, seq: 5, participants: [], runs: [], stats: nil),
            key: "event-\(LiveSite.cacheTag(club))-opener")
        let timeZone = try #require(TimeZone(identifier: zone))
        cache.save(timeZone, key: "timezone-\(LiveSite.cacheTag(club))")
        let fake = FakeRealtime()
        fake.ack = .object(["ok": .bool(true), "seq": .number(5)])
        let model = LiveEventModel(
            clubURL: club, pathId: "opener", cache: cache,
            client: LiveClient(baseURL: URL(string: "http://127.0.0.1:9/")!), makeSocket: { _ in fake })
        model.start()
        defer { model.stop() }
        fake.onConnect?()
        for _ in 0..<100 where !model.isLive { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.isLive)

        let midnight = try Date("2026-12-18T00:00:00Z", strategy: .iso8601) - TimeInterval(timeZone.secondsFromGMT())
        #expect(model.runGroupOnCourse(now: midnight - 60) == nil)
        #expect(model.runGroupOnCourse(now: midnight + 60)?.name == "Blue")
        #expect(model.runGroupOnCourse(now: midnight + 24 * 3600 - 60)?.name == "Blue")
        #expect(model.runGroupOnCourse(now: midnight + 24 * 3600 + 60) == nil)
    }
}
