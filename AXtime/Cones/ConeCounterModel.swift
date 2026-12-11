// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The Cone Counter's state: the cars on course (from the `queue` stream) and the cars that just
/// finished (from the `runs` stream), with this phone's own changes laid on top until the server
/// confirms them.
@MainActor
@Observable
final class ConeCounterModel {
    let event: Event
    let outbox: Outbox

    /// Finished runs, newest first (RM sends the last 50).
    private(set) var finished: [Run] = []
    /// Queued runs in order; the first ones are on course.
    private(set) var queue: [Run] = []
    private(set) var drivers: [Int: Driver] = [:]
    private(set) var problem: String?
    /// One step back per tap, newest last.
    private(set) var undoStack: [ConeChange] = []
    /// Bumped on every tap, for haptics.
    private(set) var taps = 0

    @ObservationIgnored private let client: RMClient
    @ObservationIgnored let realtime: RealtimeClient
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var retryTimer: Task<Void, Never>?
    @ObservationIgnored private var loadingDrivers = false

    /// How many queued cars to show: those on course and the next one up.
    static let queuedShown = 3

    init(event: Event, client: RMClient, realtime: RealtimeClient, sender: ConeSender? = nil) {
        self.event = event
        self.client = client
        self.realtime = realtime
        self.outbox = Outbox(sender: sender ?? client)
    }

    var isLive: Bool { realtime.state == .connected }

    /// The cars to show: the next few to finish (oldest first, so a tile stays put when its car
    /// finishes), then those that finished, newest first.
    var tiles: [Run] {
        Array(queue.prefix(Self.queuedShown).reversed()) + finished
    }

    func driver(of run: Run) -> Driver? { run.driver ?? drivers[run.participantId] }

    /// Cones as this phone sees them: the server's count plus changes still waiting.
    func cones(of run: Run) -> Int {
        outbox.waiting(for: run.id).reduce(run.cones) { total, change in
            if case .delta(let d) = change.body { return max(0, total + d) }
            if case .station(_, let c, _) = change.body {
                return max(0, total - run.stationZeroCones + c)
            }
            return total
        }
    }

    func penalty(of run: Run) -> Penalty {
        for change in outbox.waiting(for: run.id).reversed() {
            if case .station(_, _, let p) = change.body { return p }
        }
        return run.penalty
    }

    func isWaiting(_ run: Run) -> Bool { !outbox.waiting(for: run.id).isEmpty }

    // MARK: - Taps

    func addCone(_ run: Run) { apply(ConeChange(runId: run.id, body: .delta(1)), undo: .delta(-1)) }

    func removeCone(_ run: Run) {
        guard cones(of: run) > 0 else { return }
        apply(ConeChange(runId: run.id, body: .delta(-1)), undo: .delta(1))
    }

    /// DNF or off course; tapping the same one again clears it.
    func togglePenalty(_ penalty: Penalty, on run: Run) {
        let before = self.penalty(of: run)
        let after: Penalty = before == penalty ? .none : penalty
        let zero = stationZeroCones(of: run)
        apply(
            ConeChange(runId: run.id, body: .station(station: 0, cones: zero, penalty: after)),
            undo: .station(station: 0, cones: zero, penalty: before))
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        taps += 1
        outbox.add(last)
    }

    private func apply(_ change: ConeChange, undo: ConeChange.Body) {
        taps += 1
        undoStack.append(ConeChange(runId: change.runId, body: undo))
        if undoStack.count > 50 { undoStack.removeFirst() }
        outbox.add(change)
    }

    private func stationZeroCones(of run: Run) -> Int {
        outbox.waiting(for: run.id).reduce(run.stationZeroCones) { total, change in
            switch change.body {
            case .delta(let d): max(0, total + d)
            case .station(_, let c, _): c
            }
        }
    }

    // MARK: - Live data

    func start() {
        guard subscriptions.isEmpty else { return }
        let runs = StreamSubscription(
            client: realtime, eventId: event.id, stream: "runs", initEvent: "runs:init",
            changeEvents: ["runs:upsert", "runs:remove"],
            onInit: { [weak self] m in self?.setFinished(Self.runs(in: m)) },
            onChange: { [weak self] name, m in self?.changeFinished(name, m) })
        let queue = StreamSubscription(
            client: realtime, eventId: event.id, stream: "queue", initEvent: "queue:init",
            changeEvents: ["queue:update"],
            onInit: { [weak self] m in self?.queue = Self.runs(in: m) },
            onChange: { [weak self] _, m in self?.queue = Self.runs(in: m) })
        subscriptions = [runs, queue]
        for s in subscriptions {
            s.onFailure = { [weak self] failure in
                switch failure {
                case .refused(let code), .closed(let code):
                    self?.problem = code == "forbidden" || code == "unauthorized"
                        ? "Your sign-in ended. Sign in again with the PIN." : "Live updates stopped (\(code))."
                }
            }
        }
        realtime.on("stream:closed") { [weak self] m in
            self?.subscriptions.forEach { $0.handleClosed(m) }
        }
        realtime.onConnect = { [weak self] in
            guard let self else { return }
            self.problem = nil
            self.subscriptions.forEach { $0.join() }
            Task { await self.outbox.flush() }
        }
        realtime.connect()
        if realtime.state == .connected { subscriptions.forEach { $0.join() } }

        // Taps that couldn't get through are tried again every few seconds.
        retryTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await self?.outbox.flush()
            }
        }
        Task { await loadDrivers() }
    }

    func stop() {
        retryTimer?.cancel()
        realtime.disconnect()
        subscriptions = []
    }

    private static func runs(in message: JSONValue) -> [Run] {
        guard case .array(let items)? = message["items"] else { return [] }
        return items.compactMap { try? $0.decode(Run.self) }
    }

    private func setFinished(_ runs: [Run]) {
        finished = runs.sorted { $0.runNumber > $1.runNumber }
        checkDrivers()
    }

    private func changeFinished(_ name: String, _ message: JSONValue) {
        if name == "runs:remove" {
            guard case .array(let ids)? = message["ids"] else { return }
            let gone = Set(ids.compactMap(\.intValue))
            finished.removeAll { gone.contains($0.id) }
            return
        }
        var byId = Dictionary(uniqueKeysWithValues: finished.map { ($0.id, $0) })
        for run in Self.runs(in: message) where run.isFinished { byId[run.id] = run }
        setFinished(Array(byId.values).sorted { $0.runNumber > $1.runNumber }.prefix(50).map { $0 })
    }

    /// Finished runs don't carry their driver, so names come from the public entry list.
    private func checkDrivers() {
        if finished.contains(where: { drivers[$0.participantId] == nil }) {
            Task { await loadDrivers() }
        }
    }

    private func loadDrivers() async {
        guard !loadingDrivers else { return }
        loadingDrivers = true
        defer { loadingDrivers = false }
        if let list = try? await client.drivers(eventId: event.id) {
            drivers = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }
}
