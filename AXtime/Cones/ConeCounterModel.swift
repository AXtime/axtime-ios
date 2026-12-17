// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The Cone Counter's state: the cars on course (from the `queue` stream) and the cars that just
/// finished (from the `runs` stream), with this phone's own changes laid on top until the server
/// confirms them.
@MainActor
@Observable
final class ConeCounterModel {
    let event: Event
    let outbox: Outbox<ConeChange>

    /// Finished runs, newest first (RM sends the last 50).
    private(set) var finished: [Run] = []
    /// Queued runs in order; the first ones are on course.
    private(set) var queue: [Run] = []
    /// How many cars have started and not finished (the `chrono` stream); nil until it's heard.
    private(set) var onCourseCount: Int?
    private(set) var drivers: [Int: Driver] = [:]
    private(set) var problem: String?
    /// One step back per tap, newest last.
    private(set) var undoStack: [ConeChange] = []
    /// Bumped on every tap, for haptics.
    private(set) var taps = 0

    @ObservationIgnored private let client: RMClient
    @ObservationIgnored let link: LiveLink
    @ObservationIgnored private var loadingDrivers = false
    @ObservationIgnored private var started = false

    /// How many queued cars to show before the `chrono` stream says how many are on course.
    static let queuedShown = 3

    init(event: Event, client: RMClient, realtime: RealtimeClient, sender: ConeSender? = nil) {
        self.event = event
        self.client = client
        self.link = LiveLink(realtime: realtime)
        self.outbox = Outbox(sender: sender ?? client)
    }

    var isLive: Bool { link.isLive }

    /// The cars to show: the next few to finish (oldest first, so a tile stays put when its car
    /// finishes), then those that finished, newest first.
    var tiles: [Run] {
        // The cars on course and the next one up.
        let shown = onCourseCount.map { $0 + 1 } ?? Self.queuedShown
        return Array(queue.prefix(shown).reversed()) + finished
    }

    func driver(of run: Run) -> Driver? { run.driver ?? drivers[run.participantId] }

    /// On course, next up or in line, for a queued run; nil once it has finished.
    func spot(of run: Run) -> QueueSpot? {
        guard !run.isFinished, let i = queue.firstIndex(where: { $0.id == run.id }) else { return nil }
        guard let onCourseCount else { return nil }
        return QueueSpot.of(index: i, onCourse: onCourseCount)
    }

    /// Cones as this phone sees them: the server's count plus changes still waiting.
    func cones(of run: Run) -> Int {
        outbox.pending(for: run.id).reduce(run.cones) { total, change in
            if case .delta(let d) = change.body { return max(0, total + d) }
            if case .station(_, let c, _) = change.body {
                return max(0, total - run.stationZeroCones + c)
            }
            return total
        }
    }

    func penalty(of run: Run) -> Penalty {
        for change in outbox.pending(for: run.id).reversed() {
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
        outbox.pending(for: run.id).reduce(run.stationZeroCones) { total, change in
            switch change.body {
            case .delta(let d): max(0, total + d)
            case .station(_, let c, _): c
            }
        }
    }

    // MARK: - Live data

    func start() {
        guard !started else { return }
        started = true
        link.onProblem = { [weak self] in self?.problem = $0 }
        link.onRetry = { [weak self] in await self?.outbox.flush() }
        link.join(
            eventId: event.id, stream: "runs", initEvent: "runs:init",
            changeEvents: ["runs:upsert", "runs:remove"],
            onInit: { [weak self] m in self?.setFinished(Self.runs(in: m)) },
            onChange: { [weak self] name, m in self?.changeFinished(name, m) })
        link.join(
            eventId: event.id, stream: "queue", initEvent: "queue:init",
            changeEvents: ["queue:update"],
            onInit: { [weak self] m in self?.queue = Self.runs(in: m) },
            onChange: { [weak self] _, m in self?.queue = Self.runs(in: m) })
        // Which queued cars have started. Every chrono message is the whole state.
        link.join(
            eventId: event.id, stream: "chrono", initEvent: "chrono:state",
            onInit: { [weak self] m in self?.setChrono(m) })
        link.start()
        Task { await loadDrivers() }
    }

    func stop() {
        link.stop()
    }

    func setChrono(_ message: JSONValue) {
        guard case .array(let starts)? = message["onCourse"] else { return }
        onCourseCount = starts.count
    }

    private static func runs(in message: JSONValue) -> [Run] {
        guard case .array(let items)? = message["items"] else { return [] }
        return items.compactMap { try? $0.decode(Run.self) }
    }

    private func setFinished(_ runs: [Run]) {
        outbox.streamUpdated()
        finished = runs.sorted { $0.runNumber > $1.runNumber }
        checkDrivers()
    }

    private func changeFinished(_ name: String, _ message: JSONValue) {
        outbox.streamUpdated()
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

extension ConeCounterModel: Stoppable {}
