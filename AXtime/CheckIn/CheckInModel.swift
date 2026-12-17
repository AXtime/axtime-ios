// SPDX-License-Identifier: MPL-2.0
import Foundation

/// One check-in desk tap waiting in the outbox: checked in or paid, on or off.
struct CheckInWrite: Identifiable, Equatable, Sendable {
    enum Flag: String, Sendable {
        case checkedIn = "check-in"
        case paid
    }

    let id: UUID
    let participantId: Int
    let flag: Flag
    let value: Bool

    init(id: UUID = UUID(), participantId: Int, flag: Flag, value: Bool) {
        self.id = id
        self.participantId = participantId
        self.flag = flag
        self.value = value
    }
}

extension RMClient {
    func send(_ write: CheckInWrite) async throws {
        try await setFlag(write.flag, participantId: write.participantId, value: write.value)
    }
}

/// What the desk may fix on an entry (`PATCH /participants/:id`). Only the fields that are set
/// are sent; RM lets check-in change the number, class, car and run group.
struct EntryFix: Encodable, Equatable, Sendable {
    var carNumber: String?
    var className: String?
    /// `nil` leaves the run group alone; `.some(nil)` clears it (sent as `null`).
    var runGroupId: Int?? = nil
    var carMake: String?
    var carModel: String?
    var carColor: String?

    var isEmpty: Bool { self == EntryFix() }

    private enum CodingKeys: String, CodingKey {
        case carNumber, className, runGroupId, carMake, carModel, carColor
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(carNumber, forKey: .carNumber)
        try c.encodeIfPresent(className, forKey: .className)
        if let group = runGroupId {
            if let id = group { try c.encode(id, forKey: .runGroupId) } else { try c.encodeNil(forKey: .runGroupId) }
        }
        try c.encodeIfPresent(carMake, forKey: .carMake)
        try c.encodeIfPresent(carModel, forKey: .carModel)
        try c.encodeIfPresent(carColor, forKey: .carColor)
    }
}

/// A driver who turns up without registering (`POST /events/:id/participants`).
struct WalkUp: Encodable, Equatable, Sendable {
    var firstName = ""
    var lastName = ""
    var carNumber = ""
    var className = ""
    var runGroupId: Int?
    var carMake = ""
    var carModel = ""
    var carColor = ""

    /// What's still missing, for the form's button.
    var isComplete: Bool {
        [firstName, lastName, carNumber, className].allSatisfy {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }
}

/// Registration check-in: every entry live from the `reg` stream, with this device's taps laid
/// on top until RM has them. Check-in and paid go through the outbox, like cones; fixing an
/// entry and adding a walk-up wait for RM's answer, since the desk needs to know at once if a
/// number is taken.
@MainActor
@Observable
final class CheckInModel {
    enum Filter: String, CaseIterable, Identifiable {
        case waiting = "Waiting"
        case checkedIn = "Checked in"
        case all = "All"
        var id: String { rawValue }
    }

    private(set) var event: Event
    let permissions: Set<String>
    let outbox: Outbox<CheckInWrite>
    private(set) var entries: [Entry] = []
    private(set) var classes: [SeasonClass] = []
    private(set) var problem: String?
    private(set) var taps = 0
    /// What the last scan found (or why not), until the next tap.
    private(set) var scanNotice: ScanNotice?
    /// Bumped when a scan is refused, for an error buzz.
    private(set) var refusals = 0
    var search = ""
    var filter: Filter = .waiting

    @ObservationIgnored private let reader: EventReader
    @ObservationIgnored private let codes: EntryCodeLookup?
    @ObservationIgnored private let editor: EntryEditor
    @ObservationIgnored let link: LiveLink
    @ObservationIgnored private var heardStream = false

    init(
        event: Event, permissions: Set<String>, reader: EventReader, editor: EntryEditor,
        realtime: RealtimeClient, codes: EntryCodeLookup? = nil,
        send: @escaping @Sendable (CheckInWrite) async throws -> Void
    ) {
        self.event = event
        self.permissions = permissions
        self.reader = reader
        self.codes = codes
        self.editor = editor
        self.link = LiveLink(realtime: realtime)
        self.outbox = Outbox(send: send)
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

    /// Walk-ups need the Registrar PIN; Worker Check-in can only check in and fix.
    var canAddWalkUps: Bool { permissions.contains("registration.manage") }
    /// Paid is a check-in desk flag in RM (`POST /participants/:id/paid`), for both PINs.
    var canMarkPaid: Bool {
        permissions.isEmpty || permissions.contains("checkin.drivers")
            || permissions.contains("registration.manage")
    }

    /// Real entries (not "unknown driver" stand-ins), with waiting taps applied.
    var shown: [Entry] {
        entries.filter { $0.isPlaceholder != true }.map { entry in
            var e = entry
            for write in outbox.pending where write.participantId == entry.id {
                switch write.flag {
                case .checkedIn: e.checkedIn = write.value
                case .paid: e.paid = write.value
                }
            }
            return e
        }
    }

    var checkedInCount: Int { shown.filter { $0.checkedIn == true }.count }
    var waitingCount: Int { shown.count - checkedInCount }

    /// The list for the chosen filter and search, by car number.
    var list: [Entry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return shown
            .filter { entry in
                switch filter {
                case .waiting: entry.checkedIn != true
                case .checkedIn: entry.checkedIn == true
                case .all: true
                }
            }
            .filter { entry in
                q.isEmpty || entry.carNumber.lowercased().hasPrefix(q) || entry.name.lowercased().contains(q)
                    || entry.lastName.lowercased().hasPrefix(q) || entry.className.lowercased() == q
            }
            .sorted { a, b in
                // While searching, an exact car number comes first.
                let ea = a.carNumber.lowercased() == q, eb = b.carNumber.lowercased() == q
                if ea != eb { return ea }
                return a.carNumber.localizedStandardCompare(b.carNumber) == .orderedAscending
            }
    }

    func isWaiting(_ entry: Entry) -> Bool { outbox.waiting.contains { $0.participantId == entry.id } }

    // MARK: - Changes

    func checkIn(_ entry: Entry) { record(entry, .checkedIn, true) }
    func undoCheckIn(_ entry: Entry) { record(entry, .checkedIn, false) }

    func setPaid(_ entry: Entry, _ value: Bool) {
        guard canMarkPaid else { return }
        record(entry, .paid, value)
    }

    private func record(_ entry: Entry, _ flag: CheckInWrite.Flag, _ value: Bool) {
        taps += 1
        scanNotice = nil
        outbox.add(CheckInWrite(participantId: entry.id, flag: flag, value: value))
    }

    /// Checks in the driver a car label names (camera, wedge scanner or typed code) and shows
    /// their row, so the desk sees who it was and can Undo or Fix.
    func scan(_ text: String) async {
        scanNotice = nil
        let result = await EntryScan.resolve(
            text, eventId: event.id, entries: entries, lookup: codes, askRM: false)
        switch result {
        case .refused(let why):
            scanNotice = ScanNotice(text: why, ok: false)
            refusals += 1
        case .found(let found, _):
            // Registered since the list loaded: RM sent the full entry (this role sees it).
            if !entries.contains(where: { $0.id == found.id }) { upsert(found) }
            let entry = shown.first { $0.id == found.id } ?? found
            search = entry.carNumber
            filter = .all
            if entry.checkedIn == true {
                scanNotice = ScanNotice(text: "#\(entry.carNumber) \(entry.name) is already checked in.", ok: true)
            } else {
                checkIn(entry)
                scanNotice = ScanNotice(text: "Checked in #\(entry.carNumber) \(entry.name).", ok: true)
            }
        }
    }

    /// The fields of `fix` that differ from the entry, so an unchanged class isn't re-sent.
    static func changes(_ fix: EntryFix, from entry: Entry) -> EntryFix {
        func changed(_ new: String?, _ old: String?) -> String? {
            guard let new = new?.trimmingCharacters(in: .whitespaces) else { return nil }
            return new == (old ?? "") ? nil : new
        }
        var out = EntryFix()
        out.carNumber = changed(fix.carNumber, entry.carNumber)
        if let cls = fix.className, cls.caseInsensitiveCompare(entry.className) != .orderedSame {
            out.className = cls
        }
        // The form always sends its picker's value, so nil there means "None": clear the group.
        if case .some(let group) = fix.runGroupId, group != entry.runGroupId { out.runGroupId = .some(group) }
        out.carMake = changed(fix.carMake, entry.carMake)
        out.carModel = changed(fix.carModel, entry.carModel)
        out.carColor = changed(fix.carColor, entry.carColor)
        return out
    }

    /// Saves a fix; throws RM's reason (e.g. "Already used by …") for the form to show.
    func fix(_ entry: Entry, with fix: EntryFix) async throws {
        let changes = Self.changes(fix, from: entry)
        guard !changes.isEmpty else { return }
        let saved = try await editor.updateEntry(id: entry.id, fix: changes)
        upsert(saved)
    }

    /// Registers a walk-up and checks them in: they're standing at the desk.
    @discardableResult
    func addWalkUp(_ walkUp: WalkUp) async throws -> Entry {
        let entry = try await editor.createEntry(eventId: event.id, walkUp: walkUp)
        upsert(entry)
        checkIn(entry)
        // Show them, wherever their number sorts.
        search = entry.carNumber
        filter = .all
        return entry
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

    /// The full list, the event (run groups) and the season's classes over HTTP.
    func reload() async {
        if let fresh = try? await reader.event(id: event.id) { event = fresh }
        // The stream's snapshot is newer than an HTTP answer that arrives after it.
        if let list = try? await reader.entries(eventId: event.id), !heardStream { entries = list }
        if let season = event.seasonId, let list = try? await reader.seasonClasses(seasonId: season) {
            classes = list
        }
    }

    func regInit(_ message: JSONValue) {
        guard case .array(let items)? = message["items"] else { return }
        heardStream = true
        outbox.streamUpdated()
        entries = items.compactMap { try? $0.decode(Entry.self) }
    }

    func regChange(_ name: String, _ message: JSONValue) {
        outbox.streamUpdated()
        switch name {
        case "reg:upsert":
            if let entry = try? message["participant"]?.decode(Entry.self) { upsert(entry) }
        case "reg:remove":
            guard let id = message["id"]?.intValue else { return }
            entries.removeAll { $0.id == id }
        default:
            break  // worker check-ins share the stream; the driver desk doesn't show them
        }
    }

    private func upsert(_ entry: Entry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[i] = entry
        } else {
            entries.append(entry)
        }
    }
}

extension CheckInModel: Stoppable {}
