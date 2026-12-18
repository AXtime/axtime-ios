// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

/// One page of `GET /events/:id/runs`.
struct RunsPage: Decodable, Sendable {
    var items: [ResultRun]
    var total: Int
}

/// The event's results straight from its RM on the club's Wi-Fi, for someone at the event: no
/// internet needed, and as quick as RM's own results screens. RM's public `results` stream gives
/// every driver's places (a snapshot, then only the fields that changed), and the `runs` stream
/// the runs as they finish. The `runs` stream starts with the last 50, so the older ones are read
/// over HTTP. The last copy is saved, so the screen opens with no connection.
@MainActor
@Observable
final class LocalEventModel: EventResultsSource {
    private(set) var status: ResultsLoadStatus = .loading
    private(set) var event: LiveEventInfo
    private(set) var drivers: [ResultDriver] = []
    private(set) var runs: [ResultRun] = []
    private(set) var stats: EventStats?
    private(set) var offlineSince: Date?
    /// Why live updates stopped, when RM said.
    private(set) var problem: String?
    /// The event's page on live.axti.me, once RM says the club published it there: the screen
    /// offers it when RM can't be reached.
    private(set) var liveURL: URL?
    /// RM sent the results since the stream was joined.
    private var heard = false
    /// No photos here yet: RM's local gallery is on its own screens.
    var photos: [LivePhoto] { [] }
    /// RM's own streams have no earlier days' drivers; its combined places are on each driver.
    var notBack: [ResultDriver] { [] }

    var announcements: AnnouncementFeed { link.announcements }

    var isLive: Bool { heard && link.isLive }
    private(set) var liveSessions = 0

    let eventId: Int
    let serverURL: URL

    @ObservationIgnored private let reader: LocalResultsReader
    @ObservationIgnored let link: LiveLink
    @ObservationIgnored private let cache: ResultsCache
    @ObservationIgnored private var started = false
    @ObservationIgnored private var screens = 0
    @ObservationIgnored private var pendingStop: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var receivedAt: Date?
    /// Runs the `runs` stream changed or removed while the older ones were being read, so the
    /// read doesn't put back an older copy.
    @ObservationIgnored private var touchedRuns: [Int: ResultRun?]?
    @ObservationIgnored private var readingRuns = false
    /// How many times RM said who's on course.
    @ObservationIgnored private var statusesHeard = 0
    @ObservationIgnored private var readRunsAgain = false

    private var cacheKey: String { "local-\(LiveSite.cacheTag(serverURL))-\(eventId)" }
    /// With the event's date: another club's laptop, or an RM that started over, can have the same
    /// address and event id on another day, and its drivers aren't the ones followed here.
    let followKey: String
    /// The `followKey` of live.axti.me's copy, once the club published it there.
    var liveFollowKey: String? {
        liveLink(clubName: "").map { LiveEventModel.followKey(clubURL: $0.clubURL, pathId: $0.pathId) }
    }

    init(
        event: Event, serverURL: URL, reader: LocalResultsReader, realtime: RealtimeClient,
        liveURL: URL? = nil, hasAnnouncements: Bool = false, cache: ResultsCache = .shared
    ) {
        eventId = event.id
        followKey = "local-\(LiveSite.cacheTag(serverURL))-\(event.id)-\(event.date)"
        self.liveURL = liveURL
        self.serverURL = serverURL
        self.event = LiveEventInfo(rmEvent: event)
        self.reader = reader
        self.link = LiveLink(realtime: realtime)
        self.link.announcementsOf = hasAnnouncements ? event.id : nil
        self.cache = cache
        if let saved = cache.load(LiveEventSnapshot.self, key: cacheKey) {
            show(saved.value)
            receivedAt = saved.savedAt
            offlineSince = saved.savedAt
            status = .ready
        }
    }

    func attach() {
        screens += 1
        pendingStop?.cancel()
        pendingStop = nil
        start()
    }

    func detach() {
        screens = max(0, screens - 1)
        guard screens == 0 else { return }
        pendingStop?.cancel()
        pendingStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.screens == 0 else { return }
            self.stop()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let id = eventId
        link.join(
            eventId: id, stream: "results", initEvent: "results:init", changeEvents: ["results:update"],
            onInit: { [weak self] in self?.resultsInit($0) },
            onChange: { [weak self] _, m in self?.resultsUpdate(m) })
        link.join(
            eventId: id, stream: "runs", initEvent: "runs:init", changeEvents: ["runs:upsert", "runs:remove"],
            onInit: { [weak self] in self?.runsInit($0) },
            onChange: { [weak self] name, m in self?.runsChange(name, m) })
        link.onProblem = { [weak self] message in
            guard let self else { return }
            self.problem = message
            // Refused with nothing to show (the event is gone, say): say so rather than spin.
            if let message, !self.heard, self.drivers.isEmpty { self.status = .failed(message) }
        }
        // RM says whether the event is published on live.axti.me, now and when that changes.
        link.realtime.on("system:hello") { [weak self] m in self?.readConnect(m["connect"]) }
        link.realtime.on("system:status") { [weak self] m in self?.readConnect(m) }
        link.start()
        Task { await reload() }
        // Noticing a lost connection: the socket reconnects by itself, the screen says meanwhile
        // that what it shows is from a moment ago.
        watch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            while !Task.isCancelled {
                self?.checkConnection()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        started = false
        heard = false
        watch?.cancel()
        watch = nil
        link.stop()
    }

    /// Reads the event's details and every finished run again. The places come from the stream.
    func reload() async {
        let heardBefore = statusesHeard
        if let info = try? await reader.event(id: eventId) {
            let onCourse = event.currentRunGroupId
            event = LiveEventInfo(rmEvent: info)
            // RM said who's on course while this was on its way: that's the newer answer.
            if statusesHeard != heardBefore { event.currentRunGroupId = onCourse }
        } else if status == .loading, drivers.isEmpty {
            // Neither RM nor a saved copy: say so rather than spin. The stream may still answer.
            if !link.isLive { status = .failed("Can’t reach the event’s timing computer.") }
        }
        await readRuns()
    }

    private func checkConnection() {
        if isLive {
            offlineSince = nil
        } else if status == .ready, offlineSince == nil {
            offlineSince = receivedAt ?? Date()
        }
    }

    // MARK: - The results stream

    private func resultsInit(_ m: JSONValue) {
        guard case .array(let items)? = m["items"] else { return }
        drivers = items.compactMap { try? $0.decode(ResultDriver.self) }
        stats = m["stats"].flatMap { try? $0.decode(EventStats.self) }
        heard = true
        liveSessions += 1
        received()
    }

    /// A driver already listed comes with only the fields that changed; a new one whole.
    private func resultsUpdate(_ m: JSONValue) {
        guard case .array(let items)? = m["items"] else { return }
        var list = drivers
        for item in items {
            guard case .object(let changed) = item, let id = changed["id"]?.intValue else { continue }
            let merged: ResultDriver?
            if let i = list.firstIndex(where: { $0.id == id }) {
                merged = Self.merge(list[i], with: changed)
                if let merged { list[i] = merged }
            } else if changed["carNumber"] != nil {
                merged = try? item.decode(ResultDriver.self)
                if let merged { list.append(merged) }
            } else {
                // Only changes, for a driver this copy doesn't have: it missed something.
                merged = nil
            }
            // A change this app can't apply: ask for the whole list rather than show it wrong.
            guard merged != nil else {
                link.resync(stream: "results")
                return
            }
        }
        drivers = list
        if let s = m["stats"], s != .null { stats = try? s.decode(EventStats.self) }
        received()
    }

    static func merge(_ driver: ResultDriver, with changed: [String: JSONValue]) -> ResultDriver? {
        guard case .object(var all)? = try? JSONValue.from(driver) else { return nil }
        for (key, value) in changed { all[key] = value }
        return try? JSONValue.object(all).decode(ResultDriver.self)
    }

    // MARK: - The runs stream

    /// The last 50 runs: laid over what's held, then every run is read again, since older ones may
    /// have changed or gone while this copy was out of date.
    private func runsInit(_ m: JSONValue) {
        guard case .array(let items)? = m["items"] else { return }
        upsert(items.compactMap { try? $0.decode(ResultRun.self) })
        Task { await readRuns() }
    }

    private func runsChange(_ name: String, _ m: JSONValue) {
        if name == "runs:remove", case .array(let ids)? = m["ids"] {
            let gone = Set(ids.compactMap(\.intValue))
            runs.removeAll { gone.contains($0.id) }
            for id in gone { touchedRuns?[id] = .some(nil) }
            received()
        } else if case .array(let items)? = m["items"] {
            let read = items.compactMap { try? $0.decode(ResultRun.self) }
            upsert(read)
            if read.count != items.count { Task { await readRuns() } }
        }
    }

    private func upsert(_ changed: [ResultRun]) {
        var list = runs
        for run in changed {
            if let i = list.firstIndex(where: { $0.id == run.id }) { list[i] = run } else { list.append(run) }
            touchedRuns?[run.id] = run
        }
        runs = list
        received()
    }

    /// Every finished run, a page at a time. Calls that arrive while one is running make it go
    /// once more.
    func readRuns() async {
        if readingRuns {
            readRunsAgain = true
            return
        }
        readingRuns = true
        defer { readingRuns = false }
        repeat {
            readRunsAgain = false
            touchedRuns = [:]
            var all: [ResultRun] = []
            var firstTotal: Int?
            do {
                while true {
                    let page = try await reader.finishedRuns(eventId: eventId, limit: 1000, offset: all.count)
                    all += page.items
                    // Runs added or removed between pages move the rest along, so one could be
                    // skipped: read again once this one is laid down.
                    if let firstTotal, firstTotal != page.total { readRunsAgain = true }
                    firstTotal = firstTotal ?? page.total
                    if page.items.isEmpty || all.count >= page.total { break }
                }
            } catch {
                touchedRuns = nil
                // What's held stays; the stream keeps it current. A read asked for meanwhile
                // (after a reconnect) still goes.
                if readRunsAgain { continue }
                return
            }
            var byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
            for (id, run) in touchedRuns ?? [:] { byId[id] = run }
            touchedRuns = nil
            runs = Array(byId.values)
            received()
        } while readRunsAgain
    }

    // MARK: -

    /// live.axti.me's copy of this event, once the club published it there.
    func liveLink(clubName: String) -> EventLink? {
        liveURL.flatMap { EventLink(page: $0, clubName: clubName, title: event.title) }
    }

    private func readConnect(_ connect: JSONValue?) {
        guard let live = connect?["liveEvent"], live["id"]?.intValue == eventId else { return }
        statusesHeard += 1
        if let group = try? live["currentRunGroup"]?.decode(LiveRunGroup.self) {
            event.currentRunGroupId = group.id
            // Added since the event was read.
            if runGroup(group.id) == nil { event.runGroups.append(group) }
        } else {
            event.currentRunGroupId = nil
        }
        guard let sync = live["liveSync"] else { return }
        // Only a page on live: an address that isn't one leaves the link out.
        liveURL = sync["liveUrl"]?.stringValue.flatMap(URL.init(string:)).flatMap {
            EventLink(page: $0, clubName: "", title: "") == nil ? nil : $0
        }
    }

    private func received() {
        receivedAt = Date()
        if heard {
            status = .ready
            offlineSince = nil
            cache.save(LiveEventSnapshot(event: event, seq: 0, participants: drivers, runs: runs, stats: stats), key: cacheKey)
        }
    }

    private func show(_ snapshot: LiveEventSnapshot) {
        event = snapshot.event
        drivers = snapshot.participants
        runs = snapshot.runs
        stats = snapshot.stats
    }
}

/// What the local results read over HTTP; `RMClient` in the app, a stand-in in tests.
@MainActor
protocol LocalResultsReader {
    func event(id: Int) async throws -> Event
    func finishedRuns(eventId: Int, limit: Int, offset: Int) async throws -> RunsPage
}

extension RMClient: LocalResultsReader {}

extension LiveEventInfo {
    /// RM's event as the results screen shows it.
    init(rmEvent e: Event) {
        self.init()
        name = e.name
        date = e.date
        conePenaltyMs = e.conePenaltyMs
        sessions = e.sessions ?? 0
        currentSession = e.currentSession ?? 0
        runGroups = (e.runGroups ?? []).map { LiveRunGroup(id: $0.id, name: $0.name, color: $0.color) }
        currentRunGroupId = e.currentRunGroupId
    }
}
