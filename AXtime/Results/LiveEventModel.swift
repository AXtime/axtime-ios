// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

/// One event's results from live.axti.me, kept up to date while the screen is open. It loads the
/// event over HTTP, then joins the event on live's socket and applies each `update`. Each update
/// carries the event's update number; a gap, a whole resend (`full`) or a reconnect means it
/// reads the event again. The last copy is saved, so the results open with no connection.
@MainActor
@Observable
final class LiveEventModel: EventResultsSource {
    typealias Status = ResultsLoadStatus

    private(set) var status: Status = .loading
    private(set) var event = LiveEventInfo()
    private(set) var drivers: [ResultDriver] = []
    private(set) var runs: [ResultRun] = []
    private(set) var stats: EventStats?
    private(set) var notBack: [ResultDriver] = []
    /// When the shown results were read, if live couldn't be reached since.
    private(set) var offlineSince: Date?
    /// Joined the event on live's socket (until it drops).
    private var joined = false
    /// Following live's changes right now.
    var isLive: Bool { joined && socket?.state == .connected }
    private(set) var liveSessions = 0
    /// When the results last changed (a load or an update).
    private(set) var updatedAt: Date?
    /// The event's photos on live, newest first (empty while the club shows none).
    private(set) var photos: [LivePhoto] = []
    let announcements = AnnouncementFeed()
    /// The club's. Until live has said (kept after that), the phone's is the best guess.
    var timeZone: TimeZone { clubTimeZone ?? .current }
    private var clubTimeZone: TimeZone?

    let clubURL: URL
    let pathId: String

    @ObservationIgnored private var seq = 0
    @ObservationIgnored private let client: LiveClient
    @ObservationIgnored private let cache: ResultsCache
    @ObservationIgnored private var socket: RealtimeClient?
    @ObservationIgnored private let makeSocket: @MainActor (URL) -> RealtimeClient
    @ObservationIgnored private var reloading = false
    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var screens = 0
    @ObservationIgnored private var pendingStop: Task<Void, Never>?
    @ObservationIgnored private var photosLoading = false
    @ObservationIgnored private var photosAgain = false
    @ObservationIgnored private var timeZoneRead = false

    private var cacheKey: String { "event-\(LiveSite.cacheTag(clubURL))-\(pathId)" }
    private var timeZoneKey: String { "timezone-\(LiveSite.cacheTag(clubURL))" }
    var followKey: String { Self.followKey(clubURL: clubURL, pathId: pathId) }

    static func followKey(clubURL: URL, pathId: String) -> String {
        "live-\(LiveSite.cacheTag(clubURL))-\(pathId)"
    }

    private var photosKey: String { "photos-\(LiveSite.cacheTag(clubURL))-\(pathId)" }

    init(
        clubURL: URL, pathId: String, cache: ResultsCache = .shared,
        client: LiveClient? = nil,
        makeSocket: @escaping @MainActor (URL) -> RealtimeClient = { SocketIOClient(baseURL: $0) }
    ) {
        self.clubURL = clubURL
        self.pathId = pathId
        self.cache = cache
        self.client = client ?? LiveClient(baseURL: clubURL)
        self.makeSocket = makeSocket
        if let saved = cache.load(LiveEventSnapshot.self, key: cacheKey) {
            show(saved.value)
            announcements.startOver()
            offlineSince = saved.savedAt
            updatedAt = saved.savedAt
            status = .ready
        }
        clubTimeZone = cache.load(TimeZone.self, key: timeZoneKey)?.value
        photos = cache.load([LivePhoto].self, key: photosKey)?.value ?? []
    }

    /// Starts following the event: reads it, then listens for changes.
    func start() {
        guard !wanted else { return }
        wanted = true
        let socket = makeSocket(clubURL)
        self.socket = socket
        socket.on("update") { [weak self] payload in self?.receive(payload) }
        // Joining again after every reconnect; the answer's number says whether anything was
        // missed while away.
        socket.onConnect = { [weak self] in Task { await self?.join() } }
        socket.connect()
        Task { await reload() }
    }

    /// A screen showing this event appeared. The results and their photos screen share the
    /// model, so moving between them doesn't drop the connection: following stops a moment after
    /// the last one goes away.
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

    func stop() {
        wanted = false
        joined = false
        socket?.disconnect()
        socket = nil
    }

    /// Reads the whole event again. Calls that arrive while one is running make it go once more.
    func reload() async {
        if reloading {
            reloadAgain = true
            return
        }
        reloading = true
        defer { reloading = false }
        repeat {
            reloadAgain = false
            do {
                let seqBefore = seq
                let snapshot = try await client.event(pathId: pathId)
                // A push applied while the read was on its way can be newer than what it
                // brought back: read again rather than step back to older results.
                if snapshot.seq < seq, seq != seqBefore {
                    reloadAgain = true
                    continue
                }
                show(snapshot)
                offlineSince = nil
                updatedAt = Date()
                status = .ready
                cache.save(snapshot, key: cacheKey)
                // A photo change may have been missed too while this copy was out of date.
                Task { await loadPhotos() }
                if !timeZoneRead { Task { await loadTimeZone() } }
            } catch is CancellationError {
                return
            } catch let error as RMError where error.isNotFound {
                markGone()
            } catch {
                if status != .ready { status = .failed(error.localizedDescription) }
                if offlineSince == nil, status == .ready { offlineSince = updatedAt ?? Date() }
            }
        } while reloadAgain
    }

    /// Once per model: a club hardly ever changes it.
    func loadTimeZone() async {
        guard let zone = try? await client.timeZone() else { return }
        timeZoneRead = true
        clubTimeZone = zone
        cache.save(zone, key: timeZoneKey)
    }

    private func join() async {
        guard let socket else { return }
        do {
            let answer = try await socket.request("join", .string(pathId))
            guard answer["ok"]?.boolValue == true else {
                joined = false
                if answer["error"]?.stringValue == "not_found" { markGone() }
                return
            }
            joined = true
            liveSessions += 1
            // Changes made while not joined: read the event again.
            if answer["seq"]?.intValue != seq { await reload() }
        } catch {
            joined = false
        }
    }

    private func receive(_ payload: JSONValue) {
        guard let update = try? payload.decode(LiveUpdate.self), update.pathId == pathId else { return }
        apply(update)
    }

    /// Applies one push. Internal so tests can feed updates without a socket.
    func apply(_ update: LiveUpdate) {
        if update.removed {
            markGone()
            return
        }
        if update.photos { Task { await loadPhotos() } }
        guard update.seq > seq else { return }  // already seen (a reload overtook it)
        guard !update.full, update.seq == seq + 1 else {
            Task { await reload() }
            return
        }
        // A change this app can't read: read the whole event instead of skipping it, so the
        // results never quietly miss a row.
        guard !update.hasUnreadableRows else {
            Task { await reload() }
            return
        }
        var readAll = true
        if let fields = update.event, let merged = merge(event, with: fields) {
            event = merged
            showAnnouncements()
        }
        for row in update.rows {
            switch row.kind {
            case "participant":
                readAll = upsert(&drivers, id: row.id, data: row.data) && readAll
            case "run":
                readAll = upsert(&runs, id: row.id, data: row.data) && readAll
            case "stats":
                if let data = row.data, data != .null {
                    guard let read = try? data.decode(EventStats.self) else {
                        readAll = false
                        continue
                    }
                    stats = read
                } else {
                    stats = nil
                }
            default:
                break
            }
        }
        guard readAll else {
            Task { await reload() }
            return
        }
        seq = update.seq
        updatedAt = Date()
        cache.save(snapshot, key: cacheKey)
    }

    private var snapshot: LiveEventSnapshot {
        LiveEventSnapshot(event: event, seq: seq, participants: drivers, runs: runs, stats: stats, notBack: notBack)
    }

    private func show(_ snapshot: LiveEventSnapshot) {
        event = snapshot.event
        seq = snapshot.seq
        drivers = snapshot.participants
        runs = snapshot.runs
        stats = snapshot.stats
        notBack = snapshot.notBack
        showAnnouncements()
    }

    /// Live sends a message's run group by id only.
    private func showAnnouncements() {
        announcements.show(event.announcements.map { item in
            var item = item
            item.runGroup = runGroup(item.runGroupId).map { RunGroup(id: $0.id, name: $0.name, color: $0.color) }
            return item
        })
    }

    /// Rows arrive as RM's fields without their id, so the id is put back before decoding.
    /// False when the row couldn't be read.
    private func upsert<T: Decodable & Identifiable>(_ list: inout [T], id: Int, data: JSONValue?) -> Bool where T.ID == Int {
        guard case .object(var fields)? = data else {
            list.removeAll { $0.id == id }
            return true
        }
        fields["id"] = .number(Double(id))
        guard let item = try? JSONValue.object(fields).decode(T.self) else { return false }
        if let index = list.firstIndex(where: { $0.id == id }) { list[index] = item } else { list.append(item) }
        return true
    }

    /// The event's fields with the changed ones laid over them.
    private func merge(_ info: LiveEventInfo, with fields: JSONValue) -> LiveEventInfo? {
        guard case .object(let changed) = fields, case .object(var all)? = try? JSONValue.from(info) else { return nil }
        for (key, value) in changed { all[key] = value }
        return try? JSONValue.object(all).decode(LiveEventInfo.self)
    }

    /// Reads the photo list again. Calls that arrive while one is running make it go once more,
    /// so a burst of uploads costs two reads, not one per photo.
    func loadPhotos() async {
        if photosLoading {
            photosAgain = true
            return
        }
        photosLoading = true
        defer { photosLoading = false }
        repeat {
            photosAgain = false
            do {
                let list = try await client.photos(pathId: pathId)
                // The event went away while the list was on its way: it took its photos.
                guard status != .gone else { return }
                photos = list
                cache.save(list, key: photosKey)
            } catch let error as RMError where error.isNotFound {
                clearPhotos()
            } catch {
                // The saved list stays; photos aren't worth an error on the results screen.
            }
        } while photosAgain
    }

    /// The club took the event off live: its photos went with it.
    private func markGone() {
        status = .gone
        joined = false
        clearPhotos()
    }

    private func clearPhotos() {
        photos = []
        cache.remove(key: photosKey)
    }

    /// Photos reported from this screen, so the same one isn't sent twice (live allows a few
    /// reports an hour).
    private(set) var reportedPhotos: Set<Int> = []

    func markReported(_ id: Int) { reportedPhotos.insert(id) }
}
