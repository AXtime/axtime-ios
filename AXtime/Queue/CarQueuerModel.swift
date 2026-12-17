// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The Car Queuer's state: the queue (from the `queue` stream), how many of its cars are on
/// course (from the `chrono` stream), and the event's entries to search. Changes go through the
/// outbox and show on screen straight away, marked as waiting until RM has them.
@MainActor
@Observable
final class CarQueuerModel {
    private(set) var event: Event
    let outbox: Outbox<QueueWrite>

    /// Queued runs in order, as RM last sent them.
    private(set) var queue: [Run] = []
    /// How many cars have started and not finished: the front of the queue.
    private(set) var onCourseCount = 0
    private(set) var entries: [Entry] = []
    private(set) var problem: String?
    /// The car just queued, for a short confirmation on screen.
    private(set) var lastQueued: Entry?
    /// Why the last scan or tap didn't queue anyone (a code for another event, a driver not
    /// checked in…), until the next scan or tap.
    private(set) var scanProblem: String?
    /// A driver the event's queue check refuses, waiting for "Queue anyway" from someone who
    /// may override it (`timing.manage`).
    var askingToOverride: Entry?
    /// A driver from another run group than the one on course, waiting for "Queue anyway": a
    /// forgotten run group change, or a driver in the wrong line (Chris, 2026-12-16). Anyone
    /// may answer it.
    var askingOutOfGroup: Entry?
    /// Whether this sign-in may queue a refused driver anyway, asked each time since a sign-in
    /// can be replaced. A Car Queuer PIN can't; RM answers its override with 403, which the
    /// outbox would take for an ended sign-in.
    private let mayOverride: @MainActor () -> Bool
    var canOverride: Bool { mayOverride() }
    /// Bumped on every change, for haptics.
    private(set) var taps = 0
    /// Bumped when a scan is refused, for an error buzz.
    private(set) var refusals = 0
    var search = ""

    @ObservationIgnored private let reader: EventReader
    @ObservationIgnored private let codes: EntryCodeLookup?
    @ObservationIgnored let link: LiveLink
    @ObservationIgnored private var entriesLoadedAt: Date?
    @ObservationIgnored private var loadingEntries = false

    init(
        event: Event, reader: EventReader, realtime: RealtimeClient,
        codes: EntryCodeLookup? = nil, canOverride: @escaping @MainActor () -> Bool = { false },
        send: @escaping @Sendable (QueueWrite) async throws -> Void
    ) {
        self.event = event
        self.mayOverride = canOverride
        self.reader = reader
        self.codes = codes
        self.link = LiveLink(realtime: realtime)
        self.outbox = Outbox(send: send)
    }

    var isLive: Bool { link.isLive }

    /// Car labels can be scanned when this RM has entry codes.
    var canScan: Bool { codes != nil }

    // MARK: - What the screen shows

    /// The queue with this screen's waiting removals and moves already applied.
    var shownRuns: [Run] {
        var runs = queue
        for write in outbox.pending {
            switch write.change {
            case .remove(let runId):
                runs.removeAll { $0.id == runId }
            case .reorder(let runIds, let from):
                // Only while the queue still looks the way it did when the car was moved.
                guard runs.map(\.id) == from else { continue }
                let byId = Dictionary(uniqueKeysWithValues: runs.map { ($0.id, $0) })
                runs = runIds.compactMap { byId[$0] }
            case .add:
                continue
            }
        }
        return runs
    }

    /// Cars on course, oldest start first.
    var onCourse: [Run] { Array(shownRuns.prefix(min(onCourseCount, shownRuns.count))) }

    /// Cars waiting to start, next one first.
    var line: [Run] { Array(shownRuns.dropFirst(min(onCourseCount, shownRuns.count))) }

    /// Drivers added here that RM hasn't put in the queue yet.
    var adding: [Entry] {
        let queued = Set(queue.map(\.participantId))
        let byId = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return outbox.pending.compactMap { write in
            guard case .add(let id, _) = write.change, !queued.contains(id) else { return nil }
            return byId[id]
        }
    }

    /// The driver's entry, for their car photo (queue items don't carry it).
    func entry(_ participantId: Int) -> Entry? { entries.first { $0.id == participantId } }

    func spot(of run: Run) -> QueueSpot {
        QueueSpot.of(index: shownRuns.firstIndex { $0.id == run.id } ?? 0, onCourse: onCourseCount)
    }

    /// Moving cars needs the queue as RM has it: a move made on top of changes still waiting
    /// would be refused once they arrive.
    var canReorder: Bool { outbox.waiting.isEmpty }

    func isQueued(_ entry: Entry) -> Bool {
        shownRuns.contains { $0.participantId == entry.id } || adding.contains(entry)
    }

    /// Entries matching the search: car number first (what the grid calls out), then name or
    /// class. "Unknown driver" stand-ins are left out.
    var matches: [Entry] { Self.matches(for: search, in: entries) }

    static func matches(for search: String, in entries: [Entry], limit: Int = 40) -> [Entry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        let pool = entries.filter { $0.isPlaceholder != true }
        let byNumber = pool.filter { $0.carNumber.lowercased().hasPrefix(q) }
            .sorted { a, b in
                let ea = a.carNumber.lowercased() == q, eb = b.carNumber.lowercased() == q
                if ea != eb { return ea }
                if a.carNumber.count != b.carNumber.count { return a.carNumber.count < b.carNumber.count }
                return a.carNumber.localizedStandardCompare(b.carNumber) == .orderedAscending
            }
        let numbered = Set(byNumber.map(\.id))
        let byName = pool.filter { entry in
            !numbered.contains(entry.id)
                && (entry.name.lowercased().contains(q) || entry.lastName.lowercased().hasPrefix(q)
                    || entry.className.lowercased() == q)
        }
        .sorted { $0.lastName.localizedStandardCompare($1.lastName) == .orderedAscending }
        return Array((byNumber + byName).prefix(limit))
    }

    /// The run group to warn about when a driver isn't in the group that's running now.
    func otherGroup(of entry: Entry) -> RunGroup? {
        guard let current = event.currentRunGroupId, let mine = entry.runGroupId, mine != current
        else { return nil }
        return event.runGroup(mine)
    }

    /// Why the event's queue check would refuse this driver ("Not checked in"), or nil.
    func block(for entry: Entry) -> QueueBlock? { QueueCheck(event.queueCheck).block(for: entry) }

    // MARK: - Changes

    /// Queues a driver. One from another run group than the one on course is asked about
    /// first; the event is fetched again meanwhile, and if the run group changed (or the driver
    /// moved), the question closes and the car goes in. One the event's queue check refuses
    /// isn't sent: the screen says why at once (rather than after the outbox hears back), or
    /// asks someone who may override. The list may be a little old, so it's fetched again; a
    /// driver just checked in then queues on the next tap (and drops out of the question). RM
    /// checks every add itself either way.
    func add(_ entry: Entry, overrideCheck: Bool = false, groupChecked: Bool = false) {
        guard !isQueued(entry) else { return }
        if !groupChecked, otherGroup(of: entry) != nil {
            search = ""
            askingOutOfGroup = entry
            Task { await reload() }
            return
        }
        if !overrideCheck, let refusal = block(for: entry) {
            search = ""
            if canOverride {
                askingToOverride = entry
            } else {
                refuse(refusal.message)
            }
            Task { await reload() }
            return
        }
        taps += 1
        lastQueued = entry
        scanProblem = nil
        search = ""
        outbox.add(QueueWrite(eventId: event.id, change: .add(participantId: entry.id, overrideCheck: overrideCheck)))
    }

    /// "Queue anyway" on the question `add` asked. The alert hands over the driver it showed:
    /// it may clear `askingToOverride` before running the button.
    func queueAnyway(_ entry: Entry) {
        askingToOverride = nil
        guard canOverride else { return }
        // The run group question comes first, so it was answered already.
        add(entry, overrideCheck: true, groupChecked: true)
    }

    /// "Queue anyway" on the run group question. Like `queueAnyway`, it gets the driver the
    /// alert showed.
    func queueOutOfGroup(_ entry: Entry) {
        askingOutOfGroup = nil
        add(entry, groupChecked: true)
    }

    /// The run group question no longer applies once the group on course is the driver's (a
    /// switch just made) or the driver was moved to it: it closes and the car goes in. If no
    /// group is on course any more (run groups edited), it only closes: nobody said yes, and the
    /// next tap queues the car.
    private func recheckOutOfGroup() {
        guard let asked = askingOutOfGroup else { return }
        let current = entries.first { $0.id == asked.id } ?? asked
        guard otherGroup(of: current) == nil else { return }
        askingOutOfGroup = nil
        if let running = event.currentRunGroupId, current.runGroupId == running {
            add(current, groupChecked: true)
        }
    }

    /// The run group on course now, for the screen's header.
    var runningGroup: RunGroup? { event.currentRunGroup }

    /// Return in the search box: queues the car when the number matches exactly one driver, or
    /// the driver whose car label code was typed or scanned (a wedge scanner types it and
    /// presses Return).
    func addFromSearch() {
        if canScan, EntryCode.scanned(in: search) != nil {
            let text = search
            search = ""
            Task { await scan(text) }
            return
        }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let exact = matches.filter { $0.carNumber.lowercased() == q }
        if exact.count == 1 {
            add(exact[0])
        } else if exact.isEmpty, matches.count == 1 {
            add(matches[0])
        }
    }

    /// Queues the driver a car label names (camera, wedge scanner or typed code). RM says
    /// whether they already have a run in line or on course; a driver who does, or who is
    /// queued on this screen, isn't queued again.
    func scan(_ text: String) async {
        scanProblem = nil
        let result = await EntryScan.resolve(
            text, eventId: event.id, entries: entries, lookup: codes, askRM: true)
        switch result {
        case .refused(let why):
            refuse(why)
        case .found(let found, let queuedRunId):
            // RM's copy goes into the list: the driver may have checked in or passed tech since it
            // loaded, and "adding" and "queued" then compare like with like.
            let entry = found
            if let i = entries.firstIndex(where: { $0.id == entry.id }) {
                entries[i] = entry
            } else {
                entries.append(entry)
            }
            if queuedRunId != nil || isQueued(entry) {
                refuse("#\(entry.carNumber) \(entry.name) is already in the queue.")
                return
            }
            add(entry)
        }
    }

    private func refuse(_ why: String) {
        scanProblem = why
        lastQueued = nil
        refusals += 1
    }

    /// Cars on course stay: taking one out would hand its finish to the car behind it.
    func remove(_ run: Run) {
        guard spot(of: run) != .onCourse else { return }
        taps += 1
        outbox.add(QueueWrite(eventId: event.id, change: .remove(runId: run.id)))
    }

    /// Moves cars within the line (the list after the cars on course), as `List.onMove` gives
    /// for the line shown in `shownAs` order.
    func moveInLine(from source: IndexSet, to destination: Int, shownAs shown: QueueOrder = .frontFirst) {
        guard canReorder else { return }
        let seen = shownRuns.map(\.id)
        var waiting = shown.shown(line.map(\.id))
        waiting.moveItems(from: source, to: destination)
        let order = onCourse.map(\.id) + shown.shown(waiting)
        guard order != seen else { return }
        taps += 1
        outbox.add(QueueWrite(eventId: event.id, change: .reorder(runIds: order, from: seen)))
    }

    /// One place up (-1) or down (+1) in the line, for buttons and VoiceOver.
    func move(_ run: Run, by step: Int) {
        guard let i = line.firstIndex(where: { $0.id == run.id }) else { return }
        let target = i + step
        guard line.indices.contains(target) else { return }
        moveInLine(from: [i], to: step > 0 ? target + 1 : target)
    }

    // MARK: - Live data

    func start() {
        link.onProblem = { [weak self] in self?.problem = $0 }
        link.onRetry = { [weak self] in await self?.outbox.flush() }
        link.join(
            eventId: event.id, stream: "queue", initEvent: "queue:init",
            changeEvents: ["queue:update"],
            onInit: { [weak self] m in self?.setQueue(m) },
            onChange: { [weak self] _, m in self?.setQueue(m) })
        // Every chrono message is the whole state, so it's handled like a snapshot.
        link.join(
            eventId: event.id, stream: "chrono", initEvent: "chrono:state",
            onInit: { [weak self] m in self?.setChrono(m) })
        link.realtime.on("system:status") { [weak self] m in self?.statusChanged(m) }
        link.start()
        beginReload()
    }

    func stop() { link.stop() }

    /// Reads started by the screen itself (opening, an old list) and not finished yet.
    @ObservationIgnored private var readsUnderWay = 0

    private func beginReload() {
        readsUnderWay += 1
        Task {
            await reload()
            readsUnderWay -= 1
        }
    }

    /// Fresh entries and event details (run groups), e.g. on pull to refresh.
    func reload() async {
        if let fresh = try? await reader.event(id: event.id) { event = fresh }
        // The driver's run group is read from the fresh list (setEntries looks again), so a
        // driver moved elsewhere meanwhile isn't queued without the question.
        await loadEntries()
        recheckOutOfGroup()
    }

    /// The entry list changes as walk-ups register and drivers check in, so a search reloads it
    /// now and then, with the event (its queue check may have changed too).
    func searchStarted() { refreshEntriesIfOld() }

    private func refreshEntriesIfOld() {
        // Opening the screen reads the list while the stream's first message arrives, which
        // asked for it again (the same two reads twice on every sign-in).
        guard readsUnderWay == 0 else { return }
        if let at = entriesLoadedAt, Date().timeIntervalSince(at) < 60 { return }
        beginReload()
    }

    func setQueue(_ message: JSONValue) {
        guard case .array(let items)? = message["items"] else { return }
        outbox.streamUpdated()
        queue = items.compactMap { try? $0.decode(Run.self) }
        // Car photos come with the entries, so a busy queue keeps those fresh too.
        refreshEntriesIfOld()
    }

    func setChrono(_ message: JSONValue) {
        guard case .array(let starts)? = message["onCourse"] else { return }
        onCourseCount = starts.count
    }

    func setEntries(_ list: [Entry]) {
        entries = list
        entriesLoadedAt = Date()
        // A driver checked in meanwhile needs no "Queue anyway?".
        if let asked = askingToOverride {
            let fresh = list.first { $0.id == asked.id }
            if fresh.map({ block(for: $0) == nil }) ?? false { askingToOverride = nil }
        }
        recheckOutOfGroup()
    }

    /// `system:status`: the session or run group on course changed.
    private func statusChanged(_ message: JSONValue) {
        guard let live = message["liveEvent"], live["id"]?.intValue == event.id else { return }
        event.currentRunGroupId = live["currentRunGroup"]?["id"]?.intValue
        // A run group added since the event loaded: its name and colour come with a fresh look.
        if let id = event.currentRunGroupId, event.runGroup(id) == nil { Task { await reload() } }
        if let session = live["currentSession"]?.intValue { event.currentSession = session }
        if let sessions = live["sessions"]?.intValue { event.sessions = sessions }
        recheckOutOfGroup()
    }

    private func loadEntries() async {
        guard !loadingEntries else { return }
        loadingEntries = true
        defer { loadingEntries = false }
        if let list = try? await reader.entries(eventId: event.id) { setEntries(list) }
    }
}

extension Array {
    /// What `List.onMove` asks for: the items at `source` end up before the item that was at
    /// `destination` (or at the end). The same as SwiftUI's `move(fromOffsets:toOffset:)`,
    /// without needing SwiftUI in the model.
    mutating func moveItems(from source: IndexSet, to destination: Int) {
        let moving = source.map { self[$0] }
        let before = source.filter { $0 < destination }.count
        for i in source.sorted(by: >) { remove(at: i) }
        insert(contentsOf: moving, at: Swift.min(destination - before, count))
    }
}

extension CarQueuerModel: Stoppable {}
