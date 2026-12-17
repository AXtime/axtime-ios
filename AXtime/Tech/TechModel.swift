// SPDX-License-Identifier: MPL-2.0
import Foundation

/// One tech result waiting in the outbox: `POST /participants/:id/tech`.
struct TechWrite: Identifiable, Equatable, Sendable, Encodable {
    let id: UUID
    let participantId: Int
    let passed: Bool
    /// Nil leaves RM's note as it is.
    let note: String?

    init(id: UUID = UUID(), participantId: Int, passed: Bool, note: String?) {
        self.id = id
        self.participantId = participantId
        self.passed = passed
        self.note = note
    }

    /// The request body: `{ value, note? }`.
    func encode(to encoder: Encoder) throws {
        enum Keys: String, CodingKey { case value, note }
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(passed, forKey: .value)
        try c.encodeIfPresent(note, forKey: .note)
    }
}

extension RMClient {
    func send(_ write: TechWrite) async throws {
        try await setTech(participantId: write.participantId, passed: write.passed, note: write.note)
    }
}

/// The Tech Inspector's state: every entry with its tech result, live from the `reg` stream,
/// and this tablet's results laid on top until RM has them.
///
/// Tech walks the paddock, often out of Wi-Fi range. The list and the unsent results are kept
/// on the device (`TechStore`), so the screen opens and works with no network, even after iOS
/// closed the app. Back in range the socket reconnects, the outbox sends the results in the
/// order they were made, and the `reg` stream's fresh snapshot brings new and changed entries.
/// The last result sent for a car wins, as on the web screen.
@MainActor
@Observable
final class TechModel {
    enum Filter: String, CaseIterable, Identifiable {
        case waiting = "Waiting"
        case passed = "Passed"
        case all = "All"
        var id: String { rawValue }
    }

    let event: Event
    let outbox: Outbox<TechWrite>
    private(set) var entries: [Entry] = []
    private(set) var problem: String?
    private(set) var taps = 0
    /// What the last scan found (or why not), until the next tap.
    private(set) var scanNotice: ScanNotice?
    /// Bumped when a scan is refused, for an error buzz.
    private(set) var refusals = 0
    /// When the list last came from RM (stream or HTTP), shown while offline.
    private(set) var syncedAt: Date?
    var search = ""
    var filter: Filter = .waiting

    @ObservationIgnored private let store: TechStore?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let reader: EventReader
    @ObservationIgnored private let codes: EntryCodeLookup?
    @ObservationIgnored let link: LiveLink
    @ObservationIgnored private var heardStream = false
    /// Counts reg stream messages, so a refresh can tell whether the stream moved on meanwhile.
    @ObservationIgnored private var streamMessages = 0

    init(
        event: Event, reader: EventReader, realtime: RealtimeClient, codes: EntryCodeLookup? = nil,
        store: TechStore? = nil, now: @escaping () -> Date = Date.init,
        send: @escaping @Sendable (TechWrite) async throws -> Void
    ) {
        self.event = event
        self.reader = reader
        self.codes = codes
        self.store = store
        self.now = now
        self.link = LiveLink(realtime: realtime)
        self.outbox = Outbox(now: now, send: send)
        if let saved = store?.load() {
            entries = saved.entries
            syncedAt = saved.syncedAt
            outbox.restore(saved.unsent.map(\.write))
        }
        outbox.onWaitingChange = { [weak self] in self?.save() }
    }

    /// Writes the list and the unsent results to the device.
    private func save() {
        store?.save(TechSnapshot(
            entries: entries, unsent: outbox.waiting.map(StoredTechWrite.init), syncedAt: syncedAt))
    }

    /// New entries from RM: keep them, note when, and save.
    private func heard(_ list: [Entry]) {
        entries = list
        syncedAt = now()
        save()
    }

    var isLive: Bool { link.isLive }

    /// Car labels can be scanned when this RM has entry codes.
    var canScan: Bool { codes != nil }

    /// Return in the search field: a typed or wedge-scanned car label code finds that driver.
    func submitSearch() {
        guard canScan, EntryCode.scanned(in: search) != nil else { return }
        let text = search
        search = ""
        Task { await scan(text) }
    }

    /// Real entries (not "unknown driver" stand-ins), with waiting results applied.
    var shown: [Entry] {
        var byId: [Int: TechWrite] = [:]
        for write in outbox.pending { byId[write.participantId] = write }
        return entries.filter { $0.isPlaceholder != true }.map { entry in
            guard let write = byId[entry.id] else { return entry }
            var e = entry
            e.teched = write.passed
            if let note = write.note { e.techNote = note }
            return e
        }
    }

    var passedCount: Int { shown.filter { $0.teched == true }.count }
    var waitingCount: Int { shown.count - passedCount }

    /// The list for the chosen filter and search: car number first, then name, car or class.
    var list: [Entry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return shown
            .filter { entry in
                switch filter {
                case .waiting: entry.teched != true
                case .passed: entry.teched == true
                case .all: true
                }
            }
            .filter { entry in
                q.isEmpty || entry.carNumber.lowercased().hasPrefix(q) || entry.name.lowercased().contains(q)
                    || entry.car.lowercased().contains(q) || entry.className.lowercased() == q
            }
            .sorted { a, b in
                // Failed cars (a note, not passed) come first among the waiting: they're back
                // for a second look.
                let fa = Self.failed(a), fb = Self.failed(b)
                if fa != fb { return fa }
                return a.carNumber.localizedStandardCompare(b.carNumber) == .orderedAscending
            }
    }

    static func failed(_ entry: Entry) -> Bool {
        entry.teched != true && !(entry.techNote ?? "").isEmpty
    }

    func isWaiting(_ entry: Entry) -> Bool { outbox.waiting.contains { $0.participantId == entry.id } }

    // MARK: - Changes

    func pass(_ entry: Entry) {
        record(TechWrite(participantId: entry.id, passed: true, note: nil))
    }

    /// Not passed, with what to fix. The note is required: it's what the driver is told.
    func fail(_ entry: Entry, note: String) {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        record(TechWrite(participantId: entry.id, passed: false, note: String(text.prefix(200))))
    }

    /// Back to waiting with no note, e.g. after a tap on the wrong car.
    func clear(_ entry: Entry) {
        record(TechWrite(participantId: entry.id, passed: false, note: ""))
    }

    private func record(_ write: TechWrite) {
        taps += 1
        scanNotice = nil
        outbox.add(write)
    }

    /// Shows the driver a car label names (camera, wedge scanner or typed code), whatever the
    /// filter, ready to pass or fail.
    func scan(_ text: String) async {
        scanNotice = nil
        let result = await EntryScan.resolve(
            text, eventId: event.id, entries: entries, lookup: codes, askRM: false)
        switch result {
        case .refused(let why):
            scanNotice = ScanNotice(text: why, ok: false)
            refusals += 1
        case .found(let found, _):
            if !entries.contains(where: { $0.id == found.id }) {
                entries.append(found)
                save()
            }
            let entry = shown.first { $0.id == found.id } ?? found
            search = entry.carNumber
            filter = .all
            let state = entry.teched == true ? "passed tech" : Self.failed(entry) ? "failed tech" : "not teched yet"
            scanNotice = ScanNotice(text: "#\(entry.carNumber) \(entry.name): \(state).", ok: true)
        }
    }

    // MARK: - Live data

    func start() {
        link.onProblem = { [weak self] in self?.problem = $0 }
        link.onRetry = { [weak self] in await self?.outbox.flush() }
        link.join(
            eventId: event.id, stream: "reg", initEvent: "reg:init",
            changeEvents: ["reg:upsert", "reg:remove", "reg:worker", "reg:worker-remove"],
            onInit: { [weak self] m in self?.regInit(m) },
            onChange: { [weak self] name, m in self?.regChange(name, m) })
        link.start()
        Task { await reload() }
    }

    func stop() { link.stop() }

    /// The full list over HTTP: the first load, and a fallback if the stream can't be joined.
    func reload() async {
        // The stream's snapshot is newer than an HTTP answer that arrives after it.
        if let list = try? await reader.entries(eventId: event.id), !heardStream { heard(list) }
    }

    /// Pull to refresh: the HTTP list wins unless a stream message came in while it loaded
    /// (that message is newer). Taps still waiting in the outbox stay on top either way.
    func refresh() async {
        let before = streamMessages
        if let list = try? await reader.entries(eventId: event.id), streamMessages == before {
            heard(list)
        }
    }

    func regInit(_ message: JSONValue) {
        guard case .array(let items)? = message["items"] else { return }
        heardStream = true
        streamMessages += 1
        outbox.streamUpdated()
        heard(items.compactMap { try? $0.decode(Entry.self) })
    }

    func regChange(_ name: String, _ message: JSONValue) {
        streamMessages += 1
        outbox.streamUpdated()
        switch name {
        case "reg:upsert":
            guard let entry = try? message["participant"]?.decode(Entry.self) else { return }
            var list = entries
            if let i = list.firstIndex(where: { $0.id == entry.id }) {
                list[i] = entry
            } else {
                list.append(entry)
            }
            heard(list)
        case "reg:remove":
            guard let id = message["id"]?.intValue else { return }
            heard(entries.filter { $0.id != id })
        default:
            break  // worker check-ins share the stream; tech doesn't need them
        }
    }
}

extension TechModel: Stoppable {}
