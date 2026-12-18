// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// Formatting and ordering of results RM worked out (the app never scores).
struct ResultsBoardTests {
    private func driver(
        _ id: Int, car: String, cls: String, pax: String = "", fun: Bool = false,
        overall: Int = 0, paxRank: Int = 0, classRank: Int = 0, best: Int = 0, bestPax: Int = 0
    ) -> ResultDriver {
        var d = ResultDriver(id: id)
        d.firstName = "Driver"
        d.lastName = "\(id)"
        d.carNumber = car
        d.className = cls
        d.paxClass = pax
        d.isFun = fun
        d.rankOverall = overall
        d.rankPax = paxRank
        d.rankClass = classRank
        d.bestMs = best
        d.bestPaxMs = bestPax
        return d
    }

    @Test func timesHaveThreeDecimals() {
        #expect(ResultsBoard.time(45123) == "45.123")
        #expect(ResultsBoard.time(45005) == "45.005")
        #expect(ResultsBoard.time(45050) == "45.050")
        #expect(ResultsBoard.time(60000) == "60.000")
        #expect(ResultsBoard.time(0) == "")
        #expect(ResultsBoard.gap(512) == "+0.512")
        #expect(ResultsBoard.gap(0) == "")
    }

    @Test func penaltiesAndCones() {
        var run = ResultRun(id: 1)
        run.cones = 2
        #expect(ResultsBoard.penalty(run) == "+2")
        #expect(ResultsBoard.coneDetail(run) == "2 cones")
        run.coneHits = [.init(station: 4, cones: 1), .init(station: 7, cones: 1)]
        #expect(ResultsBoard.coneDetail(run) == "1 @ Station 4, 1 @ Station 7")
        run.penalty = "dnf"
        #expect(ResultsBoard.penalty(run) == "DNF")
        run.penalty = "rerun"
        #expect(ResultsBoard.penalty(run) == "RRN")
    }

    @Test func placedDriversComeFirstThenByCarNumber() {
        let drivers = [
            driver(1, car: "10", cls: "SS"),
            driver(2, car: "2", cls: "SS"),
            driver(3, car: "5", cls: "SS", overall: 2, best: 50000),
            driver(4, car: "7", cls: "SS", overall: 1, best: 49000),
        ]
        let rows = ResultsBoard.rows(drivers, view: .overall)
        #expect(rows.map(\.driver.id) == [4, 3, 2, 1])
        #expect(rows[0].timeMs == 49000)
    }

    @Test func paxLeavesOutFunDrivers() {
        let drivers = [
            driver(1, car: "1", cls: "SS", paxRank: 1, bestPax: 40000),
            driver(2, car: "2", cls: "FUN", fun: true),
        ]
        #expect(ResultsBoard.rows(drivers, view: .pax).map(\.driver.id) == [1])
        #expect(ResultsBoard.rows(drivers, view: .overall).count == 2)
    }

    /// Classes that share a PAX class are one group, ranked on PAX time.
    @Test func classGroupsUsePaxClass() {
        let drivers = [
            driver(1, car: "1", cls: "SS", classRank: 2, best: 50000, bestPax: 41000),
            driver(2, car: "2", cls: "S:STR", pax: "STREET", classRank: 1, best: 52000, bestPax: 40000),
            driver(3, car: "3", cls: "AS", pax: "STREET", classRank: 2, best: 51000, bestPax: 42000),
        ]
        #expect(ResultsBoard.classGroups(drivers) == ["SS", "STREET"])
        let street = ResultsBoard.rows(drivers, view: .class, group: "STREET")
        #expect(street.map(\.driver.id) == [2, 3])
        #expect(street[0].timeMs == 40000, "a group with a PAX class ranks on PAX time")
        let ss = ResultsBoard.rows(drivers, view: .class, group: "SS")
        #expect(ss[0].timeMs == 50000, "a group without one ranks on raw time")
        #expect(ResultsBoard.classGroup(of: driver(9, car: "9", cls: "S:STR")) == "SSTR")
    }

    @Test func searchFindsNameNumberOrClass() {
        let rows = ResultsBoard.rows([driver(1, car: "42", cls: "SS"), driver(2, car: "142", cls: "AS")], view: .overall)
        #expect(ResultsBoard.search(rows, "42").map(\.driver.id) == [1], "car numbers match exactly")
        #expect(ResultsBoard.search(rows, "as").map(\.driver.id) == [2])
        #expect(ResultsBoard.search(rows, "driver 2").map(\.driver.id) == [2])
        #expect(ResultsBoard.search(rows, " ").count == 2)
    }

    @Test func runsInOrder() {
        func run(_ id: Int, driver: Int, n: Int, status: String = "F", at: Double? = nil) -> ResultRun {
            var r = ResultRun(id: id)
            r.participantId = driver
            r.driverRunNumber = n
            r.runNumber = id
            r.status = status
            r.finishedAt = at
            return r
        }
        let runs = [run(1, driver: 7, n: 1, at: 100), run(2, driver: 8, n: 1, at: 200), run(3, driver: 7, n: 2, at: 300), run(4, driver: 7, n: 3, status: "Q")]
        #expect(ResultsBoard.recentRuns(runs).map(\.id) == [3, 2, 1], "newest first, queued runs left out")
        #expect(ResultsBoard.runs(of: 7, in: runs).map(\.id) == [1, 3])
    }

    @Test func seasonPoints() {
        #expect(ResultsBoard.points(100000) == "100")
        #expect(ResultsBoard.points(98500) == "98.5")
        #expect(ResultsBoard.points(98125) == "98.125")
        #expect(ResultsBoard.points(98050) == "98.05")
        #expect(ResultsBoard.points(0) == "0")
    }
}

/// What live sends, read even when fields are missing (RM 2.3 events, older RM 3s).
struct LiveModelTests {
    @Test func readsASnapshotWithMissingFields() throws {
        let json = """
        {"event":{"name":"Opener","date":"2027-04-11","runGroups":[{"id":1,"name":"Red","color":"#d32f2f"}]},
         "seq":7,
         "participants":[{"id":3,"firstName":"Sam","lastName":"Driver","carNumber":"42","className":"SS","carYear":null,"newField":1}],
         "runs":[{"id":9,"participantId":3,"rawMs":48512,"cones":1,"penalty":"","coneHits":[{"station":4}]}],
         "stats":null}
        """
        let s = try JSONDecoder().decode(LiveEventSnapshot.self, from: Data(json.utf8))
        #expect(s.seq == 7)
        #expect(s.event.runGroups.first?.name == "Red")
        #expect(s.participants[0].name == "Sam Driver")
        #expect(s.participants[0].rankOverall == 0)
        #expect(s.participants[0].carYear == nil)
        #expect(s.runs[0].isFinished, "a run without a status is a finished one")
        #expect(s.runs[0].coneHits[0].cones == 0)
        // Saved and read back for the offline copy.
        let again = try JSONDecoder().decode(LiveEventSnapshot.self, from: JSONEncoder().encode(s))
        #expect(again.participants == s.participants)
    }

    @Test func todayEventKnowsItsClubAndAddress() throws {
        let json = """
        {"club":{"slug":"bay","name":"Bay"},"name":"","seasonName":"2027","eventNumber":3,"date":"2027-04-11",
         "url":"https://bay.axti.me/e/2027-04-11-points-3"}
        """
        let e = try JSONDecoder().decode(LiveTodayEvent.self, from: Data(json.utf8))
        #expect(e.pathId == "2027-04-11-points-3")
        #expect(e.clubURL?.absoluteString == "https://bay.axti.me/")
        #expect(eventTitle(name: e.name, seasonName: e.seasonName, eventNumber: e.eventNumber) == "2027 #3")
    }

    @Test func readsStandings() throws {
        let json = """
        {"year":2027,"season":{"name":""},"events":[{"date":"2027-04-11","name":"Opener","eventNumber":1,"url":null}],
         "boards":{"class":[{"name":"Sam","classKey":"SS","rank":1,"totalE3":190000,"totalWithDropsE3":100000,
           "eventCount":2,"qualified":true,"points":[90000,null],"dropped":[0]}]}}
        """
        let s = try JSONDecoder().decode(SeasonStandings.self, from: Data(json.utf8))
        #expect(s.boards.class[0].points == [90000, nil])
        #expect(s.boards.pax.isEmpty)
        #expect(s.boards.class[0].priorRank == nil)
    }

    @Test func favouritesToggle() {
        let a = LiveClub(slug: "a", name: "Alpha", url: URL(string: "https://a.axti.me/")!)
        let b = LiveClub(slug: "b", name: "Beta", url: URL(string: "https://b.axti.me/")!)
        var list = FavoriteClubs.toggled(b, in: [])
        list = FavoriteClubs.toggled(a, in: list)
        #expect(list.map(\.slug) == ["a", "b"])
        #expect(FavoriteClubs.toggled(a, in: list).map(\.slug) == ["b"])
    }
}

/// Following an event: updates applied in order, a gap or resend reads it again, the copy saved.
@MainActor
struct LiveEventModelTests {
    private let club = URL(string: "https://bay.axti.me/")!

    private func tempCache() -> ResultsCache {
        ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: "results-\(UUID().uuidString)"))
    }

    /// A live server that can't be reached, so only the saved copy and pushes count.
    private var offline: LiveClient { LiveClient(baseURL: URL(string: "http://127.0.0.1:9/")!) }

    private func seeded(_ cache: ResultsCache, seq: Int = 5) {
        var d = ResultDriver(id: 3)
        d.carNumber = "42"
        let snapshot = LiveEventSnapshot(
            event: LiveEventInfo(name: "Opener"), seq: seq, participants: [d], runs: [], stats: nil)
        cache.save(snapshot, key: "event-\(LiveSite.cacheTag(club))-opener")
    }

    private func update(seq: Int, rows: [JSONValue] = [], event: JSONValue? = nil, full: Bool = false, removed: Bool = false) -> LiveUpdate {
        var fields: [String: JSONValue] = [
            "pathId": .string("opener"), "seq": .number(Double(seq)), "full": .bool(full),
            "removed": .bool(removed), "rows": .array(rows),
        ]
        if let event { fields["event"] = event }
        return try! JSONValue.object(fields).decode(LiveUpdate.self)
    }

    private func row(_ kind: String, _ id: Int, _ data: [String: JSONValue]?) -> JSONValue {
        .object(["kind": .string(kind), "id": .number(Double(id)), "data": data.map { .object($0) } ?? .null])
    }

    @Test func opensTheSavedCopy() {
        let cache = tempCache()
        seeded(cache)
        let model = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: offline)
        #expect(model.status == .ready)
        #expect(model.offlineSince != nil)
        #expect(model.drivers.map(\.carNumber) == ["42"])
    }

    @Test func appliesUpdatesInOrderAndSavesThem() {
        let cache = tempCache()
        seeded(cache)
        let model = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: offline)
        model.apply(update(seq: 6, rows: [
            row("participant", 3, ["carNumber": .string("42"), "rankOverall": .number(1), "bestMs": .number(48512)]),
            row("participant", 4, ["carNumber": .string("7")]),
            row("run", 9, ["participantId": .number(3), "rawMs": .number(48512), "status": .string("F")]),
        ], event: .object(["currentSession": .number(2)])))
        #expect(model.drivers.count == 2)
        #expect(model.driver(3)?.bestMs == 48512)
        #expect(model.runs.map(\.id) == [9])
        #expect(model.event.currentSession == 2)
        #expect(model.event.name == "Opener", "fields not in the update stay")

        model.apply(update(seq: 7, rows: [row("participant", 4, nil), row("stats", 0, ["ttod": .object(["participantId": .number(3), "ms": .number(48512)])])]))
        #expect(model.drivers.map(\.id) == [3])
        #expect(model.stats?.ttod?.ms == 48512)

        // The saved copy has the changes.
        let reopened = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: offline)
        #expect(reopened.drivers.map(\.id) == [3])
        #expect(reopened.runs.map(\.id) == [9])
    }

    @Test func ignoresOldUpdatesAndWaitsOutGaps() {
        let cache = tempCache()
        seeded(cache)
        let model = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: offline)
        model.apply(update(seq: 5, rows: [row("participant", 8, [:])]))
        #expect(model.drivers.count == 1, "an update already seen changes nothing")
        model.apply(update(seq: 9, rows: [row("participant", 8, [:])]))
        #expect(model.drivers.count == 1, "after a gap the event is read again, not patched")
        model.apply(update(seq: 6, full: true))
        #expect(model.drivers.count == 1, "a whole resend is read again too")
    }

    /// A row the app can't read doesn't move the update number on, so nothing is skipped.
    @Test func anUnreadableRowIsNotSkipped() {
        let cache = tempCache()
        seeded(cache)
        let model = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: offline)
        let bad: JSONValue = .object(["kind": .string("participant"), "id": .string("x"), "data": .object([:])])
        let first = update(seq: 6, rows: [row("participant", 8, [:]), bad])
        #expect(first.hasUnreadableRows)
        model.apply(first)
        #expect(model.drivers.count == 1)
        // The same number again (as the next read would bring) still applies.
        model.apply(update(seq: 6, rows: [row("participant", 8, [:])]))
        #expect(model.drivers.count == 2)
        // Top times the app can't read are read again too, not dropped.
        model.apply(update(seq: 7, rows: [row("stats", 0, ["ttod": .string("bad")])]))
        // Not moved on: the same number again (as the next read would bring) still applies.
        model.apply(update(seq: 7, rows: [row("participant", 9, [:]), row("stats", 0, nil)]))
        #expect(model.drivers.count == 3)
        #expect(model.stats == nil, "a stats row with no data clears the top times")
    }

    @Test func aRemovedEventIsGone() {
        let cache = tempCache()
        seeded(cache)
        let model = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: offline)
        model.apply(update(seq: 6, removed: true))
        #expect(model.status == .gone)
    }

    @Test func joinsTheEventAndTakesPushes() async throws {
        let cache = tempCache()
        seeded(cache)
        let socket = FakeRealtime()
        socket.ack = .object(["ok": .bool(true), "seq": .number(5)])
        let model = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: offline) { _ in socket }
        model.start()
        socket.onConnect?()
        try await Task.sleep(for: .milliseconds(100))
        #expect(socket.requests.first?.0 == "join")
        #expect(socket.requests.first?.1 == .string("opener"))
        #expect(model.isLive)
        socket.push("update", .object([
            "pathId": .string("opener"), "seq": .number(6),
            "rows": .array([row("participant", 5, ["carNumber": .string("1")])]),
        ]))
        #expect(model.drivers.count == 2)
        // Another event's update is not this one's.
        socket.push("update", .object(["pathId": .string("other"), "seq": .number(7), "rows": .array([row("participant", 6, [:])])]))
        #expect(model.drivers.count == 2)
        model.stop()
    }
}

/// The saved copy stands in when live can't be reached.
@MainActor
struct CachedResourceTests {
    struct Down: Error {}

    @Test func keepsTheSavedCopyWhenOffline() async {
        let cache = ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: "res-\(UUID().uuidString)"))
        let fresh = CachedResource<[String]>(key: "k", cache: cache) { ["a", "b"] }
        await fresh.load()
        #expect(fresh.value == ["a", "b"])
        #expect(fresh.offlineSince == nil)

        let offline = CachedResource<[String]>(key: "k", cache: cache) { throw Down() }
        await offline.load()
        #expect(offline.value == ["a", "b"])
        #expect(offline.offlineSince != nil)
        #expect(offline.error != nil)
    }

    /// Live says it's gone: the saved copy isn't shown as if it were only offline.
    @Test func dropsTheSavedCopyWhenGone() async {
        let cache = ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: "res-\(UUID().uuidString)"))
        cache.save(["a"], key: "k")
        let gone = CachedResource<[String]>(key: "k", cache: cache) {
            throw RMError.server(status: 404, code: "not_found", message: "No standings for that season")
        }
        await gone.load()
        #expect(gone.value == nil)
        #expect(gone.notFound)
        #expect(cache.load([String].self, key: "k") == nil)
    }
}

/// Photos on live (A8): which belong to a car, the filter's cars, and following changes.
@MainActor
struct LivePhotoTests {
    private func photo(_ id: Int, kind: String = "event", cars: [Int]) -> LivePhoto {
        LivePhoto(
            id: id, kind: kind, url: URL(string: "https://photos.axti.me/p/\(id).jpg")!,
            thumbUrl: URL(string: "https://photos.axti.me/p/\(id)t.jpg")!, participantIds: cars)
    }

    @Test func readsAPhotoWithMissingFields() throws {
        let json = #"{"id":4,"url":"https://photos.axti.me/p/a.jpg","thumbUrl":"https://photos.axti.me/p/b.jpg","takenAt":null}"#
        let p = try JSONDecoder().decode(LivePhoto.self, from: Data(json.utf8))
        #expect(p.kind == "event")
        #expect(p.participantIds.isEmpty)
        #expect(p.aspectRatio == 1)
    }

    @Test func aCarsPhotosStartWithItsCarPhoto() {
        let photos = [photo(1, cars: [3]), photo(2, kind: "vehicle", cars: [3]), photo(3, cars: [4]), photo(4, cars: [3, 4])]
        #expect(LivePhotos.of(car: 3, in: photos).map(\.id) == [2, 1, 4])
        #expect(LivePhotos.carPhoto(of: 3, in: photos)?.id == 2)
        #expect(LivePhotos.carPhoto(of: 4, in: photos) == nil)
    }

    @Test func filterListsCarsInPhotosByNumber() {
        var a = ResultDriver(id: 3)
        a.carNumber = "10"
        var b = ResultDriver(id: 4)
        b.carNumber = "2"
        let c = ResultDriver(id: 5)
        let cars = LivePhotos.cars(in: [photo(1, cars: [3, 4])], drivers: [a, b, c])
        #expect(cars.map(\.id) == [4, 3])
    }

    @Test func anUpdateCanSayPhotosChanged() throws {
        let u = try JSONValue.object(["pathId": .string("e"), "seq": .number(3), "photos": .bool(true)]).decode(LiveUpdate.self)
        #expect(u.photos)
        let plain = try JSONValue.object(["pathId": .string("e"), "seq": .number(3)]).decode(LiveUpdate.self)
        #expect(!plain.photos)
    }

    @Test func reportNotesAreCappedAsLiveCountsThem() {
        #expect(PhotoReportSheet.capped(String(repeating: "a", count: 600)).count == 500)
        // Each of these is two UTF-16 units.
        let emoji = PhotoReportSheet.capped(String(repeating: "🏁", count: 300))
        #expect(emoji.utf16.count == 500)
        #expect(emoji.count == 250)
    }

    @Test func aRemovedEventTakesItsPhotos() {
        let club = URL(string: "https://bay.axti.me/")!
        let cache = ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: "ph-\(UUID().uuidString)"))
        cache.save([photo(1, cars: [3])], key: "photos-\(LiveSite.cacheTag(club))-opener")
        let model = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: LiveClient(baseURL: URL(string: "http://127.0.0.1:9/")!))
        model.apply(try! JSONValue.object(["pathId": .string("opener"), "seq": .number(1), "removed": .bool(true)]).decode(LiveUpdate.self))
        #expect(model.status == .gone)
        #expect(model.photos.isEmpty)
        #expect(cache.load([LivePhoto].self, key: "photos-\(LiveSite.cacheTag(club))-opener") == nil)
    }

    @Test func savedPhotosOpenWithTheEvent() {
        let club = URL(string: "https://bay.axti.me/")!
        let cache = ResultsCache(folder: FileManager.default.temporaryDirectory.appending(path: "ph-\(UUID().uuidString)"))
        cache.save([photo(1, cars: [3])], key: "photos-\(LiveSite.cacheTag(club))-opener")
        let model = LiveEventModel(clubURL: club, pathId: "opener", cache: cache, client: LiveClient(baseURL: URL(string: "http://127.0.0.1:9/")!))
        #expect(model.photos.map(\.id) == [1])
    }
}

/// Answers live's requests in tests and keeps what was sent. Its own class, so it never shares
/// state with RM's stub in other suites running alongside.
final class LiveStubProtocol: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let method: String, path: String, headers: [String: String], body: Data
    }
    nonisolated(unsafe) static var requests: [Request] = []
    nonisolated(unsafe) static var answer: (status: Int, body: String) = (200, "{}")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[..<n]) }
            stream.close()
        }
        Self.requests.append(Request(
            method: request.httpMethod ?? "", path: request.url?.path ?? "",
            headers: request.allHTTPHeaderFields ?? [:], body: body))
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.answer.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The requests the Results tab sends to live.
@Suite(.serialized)
struct LiveRequestTests {
    let client: LiveClient

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LiveStubProtocol.self]
        client = LiveClient(baseURL: URL(string: "https://bay.axti.me/")!, session: URLSession(configuration: config))
        LiveStubProtocol.requests = []
    }

    @Test func reportsAPhoto() async throws {
        LiveStubProtocol.answer = (200, #"{"ok":true}"#)
        try await client.reportPhoto(pathId: "2027-04-11-opener", photoId: 12, reason: .me, note: "Please take it down")
        let sent = try #require(LiveStubProtocol.requests.first)
        #expect(sent.method == "POST" && sent.path == "/api/v1/events/2027-04-11-opener/photos/12/report")
        #expect(sent.headers["Content-Type"] == "application/json")
        let body = try #require(JSONValue.parse(String(decoding: sent.body, as: UTF8.self)))
        // Live refuses keys it doesn't know, so nothing extra.
        #expect(body == .object(["reason": .string("me"), "note": .string("Please take it down")]))
    }

    @Test func readsTheClubsTimeZone() async throws {
        LiveStubProtocol.answer = (200, #"{"kind":"club","club":{"name":"Bay","timeZone":"America/Los_Angeles"}}"#)
        #expect(try await client.timeZone()?.identifier == "America/Los_Angeles")
        #expect(LiveStubProtocol.requests.first?.path == "/api/v1/site")
        LiveStubProtocol.answer = (200, #"{"kind":"club","club":{"name":"Bay","timeZone":"Somewhere/Else"}}"#)
        #expect(try await client.timeZone() == nil)
    }

    @Test func aRefusedReportSaysWhy() async throws {
        LiveStubProtocol.answer = (429, #"{"error":{"code":"validation","message":"Too many reports: try again later"}}"#)
        await #expect(throws: RMError.server(status: 429, code: "validation", message: "Too many reports: try again later")) {
            try await client.reportPhoto(pathId: "e", photoId: 1, reason: .other, note: "")
        }
    }

    @Test func readsPhotosSkippingOnesItCantRead() async throws {
        LiveStubProtocol.answer = (200, #"{"items":[{"id":1,"url":"https://p.test/a.jpg","thumbUrl":"https://p.test/b.jpg"},{"id":"x"}]}"#)
        let photos = try await client.photos(pathId: "e")
        #expect(photos.map(\.id) == [1])
        #expect(LiveStubProtocol.requests.first?.path == "/api/v1/events/e/photos")
        #expect(LiveStubProtocol.requests.first?.method == "GET")
    }
}

/// How much result rows show, picked once per list from its width (iPhone Duo, iPad, phones).
struct ResultsRowLayoutTests {
    @Test(arguments: [
        (375.0, ResultsRowLayout.narrow),   // a phone
        (466.0, ResultsRowLayout.narrow),                   // iPhone Duo closed, portrait
        (469.0, ResultsRowLayout.narrow),
        (470.0, ResultsRowLayout.compact),
        (500.0, ResultsRowLayout.compact),
        (539.0, ResultsRowLayout.compact),
        (540.0, ResultsRowLayout.medium),
        (547.0, ResultsRowLayout.medium),                   // iPhone Duo open, beside the sidebar (measured)
        (626.0, ResultsRowLayout.medium),                   // iPhone Duo open, portrait
        (699.0, ResultsRowLayout.medium),
        (700.0, ResultsRowLayout.full),
        (890.0, ResultsRowLayout.full),                     // iPhone Duo open, landscape, sidebar hidden
    ])
    func byWidth(width: Double, layout: ResultsRowLayout) {
        #expect(ResultsRowLayout.forList(width: width, largeText: false) == layout)
    }

    @Test func largeTextKeepsThePhoneRows() {
        #expect(ResultsRowLayout.forList(width: 1024, largeText: true) == .narrow)
        #expect(!ResultsRowLayout.standingsWide(width: 1024, events: 3, largeText: true))
    }

    @Test func standingsShowEveryEventOnlyWhenTheyAllFit() {
        #expect(ResultsRowLayout.standingsWide(width: 626, events: 4, largeText: false))
        #expect(!ResultsRowLayout.standingsWide(width: 626, events: 5, largeText: false))
        #expect(ResultsRowLayout.standingsWide(width: 1024, events: 10, largeText: false))
        #expect(!ResultsRowLayout.standingsWide(width: 1024, events: 0, largeText: false), "no events, no columns")
    }
}
