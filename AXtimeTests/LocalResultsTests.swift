// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// Stands in for RM's HTTP reads of the local results.
@MainActor
final class FakeResultsReader: LocalResultsReader {
    var runs: [ResultRun] = []
    var pageSize = 1000
    var fails = false
    /// Runs before answering, to change things while a read is on its way.
    var duringRead: (() -> Void)?
    var reads = 0
    /// Runs before the event's answer, as `duringRead`.
    var duringEvent: (() -> Void)?

    func event(id: Int) async throws -> Event {
        if fails { throw RMError.unexpected("offline") }
        duringEvent?()
        duringEvent = nil
        var event = Event(id: id, clubId: 2, name: "Points Event #8", date: "2026-12-10", isLive: true, conePenaltyMs: 2000)
        event.currentRunGroupId = 1
        event.runGroups = [RunGroup(id: 1, name: "Red", color: "#d32f2f"), RunGroup(id: 2, name: "Blue", color: "#1976d2")]
        return event
    }

    func finishedRuns(eventId: Int, limit: Int, offset: Int) async throws -> RunsPage {
        if fails { throw RMError.unexpected("offline") }
        reads += 1
        // The page as it was when asked for, whatever changes while it's on its way.
        let page = RunsPage(items: Array(runs.dropFirst(offset).prefix(min(limit, pageSize))), total: runs.count)
        duringRead?()
        duringRead = nil
        return page
    }
}

/// The Results tab at an event: results straight from RM's public streams.
@MainActor
struct LocalEventModelTests {
    private let server = URL(string: "http://10.0.0.5:5181")!

    private func tempCache() -> ResultsCache {
        ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: "local-\(UUID().uuidString)"))
    }

    private func model(_ fake: FakeRealtime, _ reader: FakeResultsReader, cache: ResultsCache? = nil) -> LocalEventModel {
        LocalEventModel(event: Event.sample, serverURL: server, reader: reader, realtime: fake, cache: cache ?? tempCache())
    }

    private func message(seq: Int, _ fields: [String: JSONValue]) -> JSONValue {
        var all = fields
        all["eventId"] = .number(Double(Event.sample.id))
        all["seq"] = .number(Double(seq))
        return .object(all)
    }

    private func driver(_ id: Int, car: String, rank: Int = 0, best: Int = 0) -> JSONValue {
        .object([
            "id": .number(Double(id)), "carNumber": .string(car), "firstName": .string("Sam"),
            "lastName": .string("Driver \(id)"), "className": .string("SS"), "rankOverall": .number(Double(rank)),
            "bestMs": .number(Double(best)),
        ])
    }

    private func run(_ id: Int, driver: Int, ms: Int, cones: Int = 0) -> ResultRun {
        var r = ResultRun(id: id)
        r.participantId = driver
        r.rawMs = ms
        r.cones = cones
        return r
    }

    /// A rejoin (after a drop, however short) brings a fresh `results:init`: a new live session,
    /// so followed cars start being watched again.
    @Test func eachFreshSnapshotIsANewLiveSession() async throws {
        let fake = FakeRealtime()
        let m = model(fake, FakeResultsReader())
        m.start()
        defer { m.stop() }
        #expect(m.liveSessions == 0)
        fake.push("results:init", message(seq: 1, ["items": .array([driver(1, car: "42")])]))
        #expect(m.liveSessions == 1)
        fake.push("results:update", message(seq: 2, ["items": .array([.object(["id": .number(1), "rankOverall": .number(1)])])]))
        #expect(m.liveSessions == 1)
        fake.push("results:init", message(seq: 1, ["items": .array([driver(1, car: "42")])]))
        #expect(m.liveSessions == 2)
    }

    /// The group on course comes with the event and RM's status; the newer one counts, also when a
    /// status comes in while the event is being read.
    @Test func followsTheRunGroupOnCourse() async throws {
        let fake = FakeRealtime()
        let reader = FakeResultsReader()
        let m = model(fake, reader)
        m.start()
        defer { m.stop() }
        await m.reload()
        #expect(m.event.currentRunGroupId == 1)

        let blue = JSONValue.object(["liveEvent": .object([
            "id": .number(Double(Event.sample.id)),
            "currentRunGroup": .object(["id": .number(2), "name": .string("Blue"), "color": .string("#1976d2")]),
        ])])
        reader.duringEvent = { fake.push("system:status", blue) }
        await m.reload()
        #expect(m.event.currentRunGroupId == 2, "RM said so after it read the event")
    }

    @Test func mergesChangedFieldsIntoTheDriversItHas() async throws {
        let fake = FakeRealtime()
        let m = model(fake, FakeResultsReader())
        m.start()
        defer { m.stop() }
        #expect(!m.isLive)
        fake.push("results:init", message(seq: 4, [
            "items": .array([driver(1, car: "42", rank: 1, best: 48000), driver(2, car: "7")]),
            "stats": .object(["ttod": .object(["participantId": .number(1), "ms": .number(48000)])]),
        ]))
        #expect(m.status == .ready)
        #expect(m.isLive)
        #expect(m.drivers.count == 2)
        #expect(m.stats?.ttod?.ms == 48000)

        // Driver 2 goes fastest: only the changed fields of each, and a new driver whole.
        fake.push("results:update", message(seq: 5, [
            "items": .array([
                .object(["id": .number(2), "rankOverall": .number(1), "bestMs": .number(47000)]),
                .object(["id": .number(1), "rankOverall": .number(2), "diffOverallMs": .number(1000)]),
                driver(3, car: "99"),
            ]),
            "stats": .object(["ttod": .object(["participantId": .number(2), "ms": .number(47000)])]),
        ]))
        #expect(m.driver(2)?.bestMs == 47000)
        #expect(m.driver(2)?.carNumber == "7", "fields not sent stay")
        #expect(m.driver(1)?.rankOverall == 2)
        #expect(m.driver(1)?.bestMs == 48000)
        #expect(m.driver(3)?.carNumber == "99")
        #expect(m.stats?.ttod?.participantId == 2)
        #expect(ResultsBoard.rows(m.drivers, view: .overall).map(\.driver.id).prefix(2) == [2, 1])
    }

    @Test func aChangeItCantReadAsksForTheWholeList() async throws {
        let fake = FakeRealtime()
        let m = model(fake, FakeResultsReader())
        m.start()
        defer { m.stop() }
        fake.push("results:init", message(seq: 4, ["items": .array([driver(1, car: "42")])]))
        let joinsBefore = fake.requests.count
        // Only changes, for a driver it doesn't hold: it missed that driver's whole line.
        fake.push("results:update", message(seq: 5, ["items": .array([.object(["id": .number(9), "rankOverall": .number(3)])])]))
        try await Task.sleep(for: .milliseconds(50))
        let join = try #require(fake.requests.dropFirst(joinsBefore).first)
        #expect(join.0 == "stream:join")
        #expect(join.1["stream"]?.stringValue == "results")
        #expect(join.1["seq"] == nil, "a fresh snapshot")
        #expect(m.drivers.map(\.id) == [1])
    }

    @Test func readsEveryRunAndKeepsStreamChangesMadeMeanwhile() async throws {
        let fake = FakeRealtime()
        let reader = FakeResultsReader()
        reader.pageSize = 2
        reader.runs = [run(1, driver: 1, ms: 50000), run(2, driver: 1, ms: 49000), run(3, driver: 2, ms: 51000)]
        let m = model(fake, reader)
        fake.push("results:init", message(seq: 1, ["items": .array([driver(1, car: "42")])]))
        // While the first page is on its way, run 2 gets a cone and run 3 is deleted.
        reader.duringRead = {
            var coned = reader.runs[1]
            coned.cones = 1
            reader.runs = [reader.runs[0], coned]
            fake.push("runs:init", message(seq: 1, ["items": .array([])]))
            fake.push("runs:upsert", message(seq: 2, ["items": .array([try! JSONValue.from(coned)])]))
            fake.push("runs:remove", message(seq: 3, ["ids": .array([.number(3)])]))
        }
        m.start()  // reads the event and every run
        defer { m.stop() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(reader.reads >= 2, "paged")
        #expect(m.runs.map(\.id).sorted() == [1, 2])
        #expect(m.runs.first { $0.id == 2 }?.cones == 1, "the newer copy from the stream")
    }

    @Test func readsAgainWhenRunsMoveBetweenPages() async throws {
        let fake = FakeRealtime()
        let reader = FakeResultsReader()
        reader.pageSize = 2
        reader.runs = [run(1, driver: 1, ms: 50000), run(2, driver: 1, ms: 49000), run(3, driver: 2, ms: 51000)]
        // Run 1 goes while the first page is on its way: run 3 moves up into page one's place.
        reader.duringRead = { reader.runs.removeFirst() }
        let m = model(fake, reader)
        await m.readRuns()
        #expect(m.runs.map(\.id).sorted() == [2, 3], "the second read finds run 3")
    }

    @Test func refusedWithNothingToShowSaysSo() async throws {
        let fake = FakeRealtime()
        fake.ack = .object(["ok": .bool(false), "error": .string("not_found")])
        let m = model(fake, FakeResultsReader())
        m.start()
        defer { m.stop() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(m.status == .failed("Live updates stopped (not_found)."))
    }

    @Test func savesWhatItGotAndOpensWithIt() async throws {
        let cache = tempCache()
        let fake = FakeRealtime()
        let m = model(fake, FakeResultsReader(), cache: cache)
        m.start()
        fake.push("results:init", message(seq: 1, ["items": .array([driver(1, car: "42", rank: 1, best: 48000)])]))
        m.stop()

        let reader = FakeResultsReader()
        reader.fails = true
        let offline = FakeRealtime()
        offline.state = .disconnected
        let reopened = model(offline, reader, cache: cache)
        #expect(reopened.status == .ready)
        #expect(reopened.offlineSince != nil)
        #expect(reopened.drivers.map(\.carNumber) == ["42"])
        await reopened.reload()
        #expect(reopened.status == .ready, "a saved copy isn't replaced by an error")
    }

    @Test func nothingToShowSaysSo() async {
        let reader = FakeResultsReader()
        reader.fails = true
        let offline = FakeRealtime()
        offline.state = .disconnected
        let m = model(offline, reader)
        await m.reload()
        #expect(m.status == .failed("Can’t reach the event’s timing computer."))
    }

    @Test func learnsTheEventsPageOnLive() {
        let fake = FakeRealtime()
        let m = model(fake, FakeResultsReader())
        m.start()
        defer { m.stop() }
        #expect(m.liveLink(clubName: "Bay") == nil)
        // Another event's status says nothing about this one.
        fake.push("system:status", .object(["liveEvent": .object([
            "id": .number(99), "liveSync": .object(["liveUrl": .string("https://bay.axti.me/e/other")]),
        ])]))
        #expect(m.liveURL == nil)
        fake.push("system:hello", .object(["connect": .object(["liveEvent": .object([
            "id": .number(Double(Event.sample.id)),
            "liveSync": .object(["status": .string("up_to_date"), "liveUrl": .string("https://bay.axti.me/e/2026-12-10-points")]),
        ])])]))
        let link = m.liveLink(clubName: "Bay")
        #expect(link?.clubURL.absoluteString == "https://bay.axti.me/")
        #expect(link?.pathId == "2026-12-10-points")
        #expect(link?.clubName == "Bay")
        // A status without the sync (only the session moved on) leaves the page as it was.
        fake.push("system:status", .object(["liveEvent": .object([
            "id": .number(Double(Event.sample.id)), "currentSession": .number(2),
        ])]))
        #expect(m.liveLink(clubName: "Bay") != nil)
        // Unpublished again.
        fake.push("system:status", .object(["liveEvent": .object([
            "id": .number(Double(Event.sample.id)), "liveSync": .object(["liveUrl": .null]),
        ])]))
        #expect(m.liveURL == nil)
    }

    @Test func eventLinksComeOnlyFromEventPages() {
        #expect(EventLink(page: URL(string: "https://bay.axti.me/e/opener")!, clubName: "", title: "")?.pathId == "opener")
        #expect(EventLink(page: URL(string: "https://bay.axti.me/standings")!, clubName: "", title: "") == nil)
        #expect(EventLink(page: URL(string: "ftp://bay.axti.me/e/opener")!, clubName: "", title: "") == nil)
    }
}

/// Which event the Results tab shows from RM.
@MainActor
struct LocalResultsEventTests {
    private func app(capabilities: [String]) throws -> (AppModel, UserDefaults, String) {
        let name = "local-results-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let app = AppModel(defaults: defaults)
        app.resume(SavedSession(
            server: try ServerAddress.parse("127.0.0.1:1"), capabilities: capabilities, event: Event.sample,
            role: "car_queuer", roleName: "Car Queuer", permissions: []))
        return (app, defaults, name)
    }

    @Test func theEventOfTheOpenScreen() throws {
        let (app, defaults, name) = try app(capabilities: ["streams:results", "queue"])
        defer { app.photoUploads?.stop(); defaults.removePersistentDomain(forName: name) }
        #expect(app.localResults?.event == Event.sample)
        #expect(app.localResults?.serverURL.absoluteString.hasPrefix("http://127.0.0.1:1") == true)
        // Back on the Connect screen: no event.
        app.path = []
        #expect(app.localResults == nil)
    }

    @Test func notOnAnRMWithoutTheResultsStream() throws {
        let (app, defaults, name) = try app(capabilities: ["queue"])
        defer { app.photoUploads?.stop(); defaults.removePersistentDomain(forName: name) }
        #expect(app.localResults == nil)
        // An RM that never said (too old for `/connect`) has none either.
        let (older, olderDefaults, olderName) = try self.app(capabilities: [])
        defer { older.photoUploads?.stop(); olderDefaults.removePersistentDomain(forName: olderName) }
        #expect(older.localResults == nil)
    }

    @Test func readsTheLiveSyncFromConnect() throws {
        let json = #"{"capabilities":[],"liveEvent":{"id":8,"club":{"id":2},"liveSync":{"status":"up_to_date","liveUrl":"https://bay.axti.me/e/x"}}}"#
        let info = try JSONDecoder().decode(ConnectInfo.self, from: Data(json.utf8))
        #expect(info.liveEvent?.liveSync?.url?.absoluteString == "https://bay.axti.me/e/x")
        let odd = #"{"liveEvent":{"id":8,"liveSync":{"status":"off","liveUrl":""}}}"#
        let read = try JSONDecoder().decode(ConnectInfo.self, from: Data(odd.utf8))
        #expect(read.liveEvent?.liveSync?.url == nil)
    }
}
