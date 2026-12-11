// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// Answers entry-code lookups like RM, or fails like a dropped Wi-Fi.
actor FakeLookup: EntryCodeLookup {
    var answers: [String: EntryCodeAnswer] = [:]
    var online = true
    private(set) var asked: [String] = []

    init(_ answers: [EntryCodeAnswer] = []) {
        for answer in answers { self.answers[answer.code] = answer }
    }

    func setOnline(_ value: Bool) { online = value }

    func entryCode(eventId: Int, code: String) async throws -> EntryCodeAnswer {
        asked.append(code)
        guard online else { throw RMError.network("offline") }
        guard let answer = answers[code] else {
            throw RMError.server(status: 404, code: "not_found", message: "That driver isn’t registered for this event.")
        }
        return answer
    }
}

func coded(_ e: Entry, _ code: String) -> Entry {
    var e = e
    e.entryCode = code
    return e
}

struct EntryCodeParserTests {
    static let readable: [(String, EntryCode)] = [
        ("AXT-12-345-0A7QK", EntryCode(eventId: 12, entryId: 345, check: "0A7QK")),
        ("axt-12-345-0a7qk", EntryCode(eventId: 12, entryId: 345, check: "0A7QK")),
        ("AXT:12:345:0A7QK", EntryCode(eventId: 12, entryId: 345, check: "0A7QK")),
        ("AXT_12_345_0A7QK", EntryCode(eventId: 12, entryId: 345, check: "0A7QK")),
        ("AXT/12/345/0A7QK", EntryCode(eventId: 12, entryId: 345, check: "0A7QK")),
        ("AXT 12 345 0A7QK", EntryCode(eventId: 12, entryId: 345, check: "0A7QK")),
        ("AXT12-345-0A7QK", EntryCode(eventId: 12, entryId: 345, check: "0A7QK")),
        ("AXT-12:345_0a7Qk", EntryCode(eventId: 12, entryId: 345, check: "0A7QK")),
        ("  AXT-8-1-ZZZZZ\n", EntryCode(eventId: 8, entryId: 1, check: "ZZZZZ")),
        ("AXT-012-0345-00000", EntryCode(eventId: 12, entryId: 345, check: "00000")),
        ("AXT-999999999-999999999-ABCDE", EntryCode(eventId: 999_999_999, entryId: 999_999_999, check: "ABCDE")),
    ]

    @Test(arguments: readable)
    func readsCodesLeniently(text: String, code: EntryCode) {
        #expect(EntryCode.parse(text) == code)
        #expect(EntryCode.parse(text)?.text == code.text)
    }

    @Test(arguments: [
        "", "AXT", "AXT-12-345", "AXT-12-345-0A7Q", "AXT-12-345-0A7QKX", "AXT-0-345-0A7QK",
        "AXT-12-0-0A7QK", "AXT-12-345-0A7Q!", "AXT--12-345-0A7QK", "AXT-12--345-0A7QK",
        "AXT-12-345-0A7QK-1", "XYZ-12-345-0A7QK", "AXT-1234567890-345-0A7QK", "AXT-12a-345-0A7QK",
        "AXT-12-345-0A7QÉ", "AXT-١٢-345-0A7QK", "24", "Kerry", "AXT-12-345-0A7QK " + String(repeating: "x", count: 40),
        "http://axtime.local:5181/events/12",
    ])
    func refusesWhatIsntACode(text: String) {
        #expect(EntryCode.parse(text) == nil)
    }

    @Test func printsTheCodeAsRMDoes() {
        #expect(EntryCode(eventId: 12, entryId: 345, check: "0A7QK").text == "AXT-12-345-0A7QK")
    }

    @Test(arguments: [
        ("AXT-12-345-0A7QK", "AXT-12-345-0A7QK"),
        ("24AXT-12-345-0A7QK", "AXT-12-345-0A7QK"),  // a scan after digits already typed
        ("axt 8", "axt 8"),  // half typed: still a code, not a search
        ("AXT12", "AXT12"),
    ])
    func findsTheScanInTypedText(text: String, scan: String) {
        #expect(EntryCode.scanned(in: text) == scan)
    }

    @Test(arguments: ["24", "Kerry", "Saxton", "AXT", "AXT-", "axtell 9"])
    func leavesOrdinarySearchesAlone(text: String) {
        #expect(EntryCode.scanned(in: text) == nil)
    }

    @Test func matchesAnEntryByItsCode() {
        let a = coded(entry(1, "24", "Kerry", "Marlowe"), "AXT-8-1-0A7QK")
        let b = coded(entry(2, "7", "Sam", "Ortiz"), "AXT-8-2-0B000")
        let old = entry(3, "9", "No", "Code")
        let entries = [old, a, b]
        #expect(EntryCode.parse("axt:8:2:0b000")?.match(in: entries) == b)
        #expect(EntryCode.parse("AXT-8-1-0A7QL")?.match(in: entries) == nil, "a removed entry's label")
    }
}

struct EntryScanTests {
    let a = coded(entry(1, "24", "Kerry", "Marlowe"), "AXT-8-1-0A7QK")

    @Test func refusesAnotherEventsLabelWithoutAskingRM() async {
        let lookup = FakeLookup()
        let result = await EntryScan.resolve("AXT-7-1-0A7QK", eventId: 8, entries: [a], lookup: lookup, askRM: true)
        #expect(result == .refused(EntryScan.otherEvent))
        #expect(await lookup.asked.isEmpty)
    }

    @Test func refusesTextThatIsntACode() async {
        let result = await EntryScan.resolve("AXT-8-1", eventId: 8, entries: [a], lookup: FakeLookup(), askRM: true)
        #expect(result == .refused(EntryScan.unreadable))
    }

    @Test func findsOnScreenWithoutRMWhenItNeedNotAsk() async {
        let lookup = FakeLookup()
        let result = await EntryScan.resolve("axt-8-1-0a7qk", eventId: 8, entries: [a], lookup: lookup, askRM: false)
        #expect(result == .found(a, queuedRunId: nil))
        #expect(await lookup.asked.isEmpty)
    }

    @Test func asksRMAndShowsItsRefusal() async {
        let lookup = FakeLookup([EntryCodeAnswer(code: a.entryCode!, full: false, entry: a, queuedRunId: 40)])
        #expect(await EntryScan.resolve("AXT 8 1 0A7QK", eventId: 8, entries: [], lookup: lookup, askRM: true)
            == .found(a, queuedRunId: 40))
        #expect(await lookup.asked == ["AXT-8-1-0A7QK"], "sends the code as RM prints it")
        #expect(await EntryScan.resolve("AXT-8-9-00000", eventId: 8, entries: [a], lookup: lookup, askRM: true)
            == .refused("That driver isn’t registered for this event."))
    }

    @Test func fallsBackToTheListWhenRMCantBeReached() async {
        let lookup = FakeLookup()
        await lookup.setOnline(false)
        #expect(await EntryScan.resolve("AXT-8-1-0A7QK", eventId: 8, entries: [a], lookup: lookup, askRM: true)
            == .found(a, queuedRunId: nil))
        #expect(await EntryScan.resolve("AXT-8-2-00000", eventId: 8, entries: [a], lookup: lookup, askRM: true)
            == .refused(EntryScan.offline))
    }

    @Test func onAnRMWithoutCodesOnlyTheListCounts() async {
        #expect(await EntryScan.resolve("AXT-8-1-0A7QK", eventId: 8, entries: [a], lookup: nil, askRM: true)
            == .found(a, queuedRunId: nil))
        #expect(await EntryScan.resolve("AXT-8-2-00000", eventId: 8, entries: [a], lookup: nil, askRM: true)
            == .refused(EntryScan.notHere))
    }
}

@MainActor
struct EntryCodeScreenTests {
    let a = coded(entry(1, "24", "Kerry", "Marlowe"), "AXT-8-1-0A7QK")
    let b = coded(entry(2, "7", "Sam", "Ortiz"), "AXT-8-2-0B000")

    func answer(_ e: Entry, queued: Int? = nil) -> EntryCodeAnswer {
        EntryCodeAnswer(code: e.entryCode!, full: false, entry: e, queuedRunId: queued)
    }

    /// Writes stay in the outbox, so a test can see what the screen meant to send.
    let offline: @Sendable (Any) async throws -> Void = { _ in throw RMError.network("offline") }

    // MARK: Car Queuer

    func queuer(_ lookup: FakeLookup?) -> CarQueuerModel {
        let m = CarQueuerModel(
            event: .sample, reader: FakeReader(), realtime: FakeRealtime(), codes: lookup, send: offline)
        m.setEntries([a, b])
        return m
    }

    @Test func aScanQueuesThatExactDriver() async {
        let m = queuer(FakeLookup([answer(a), answer(b)]))
        await m.scan("AXT-8-2-0B000")
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 2)])
        #expect(m.lastQueued == b)
        #expect(m.scanProblem == nil)
    }

    @Test func aWedgeScanInTheSearchQueuesOnReturn() async throws {
        let m = queuer(FakeLookup([answer(a)]))
        m.search = "2AXT-8-1-0A7QK"  // the scanner typed after a stray "2"
        m.addFromSearch()
        #expect(m.search.isEmpty)
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 1)])
    }

    @Test func doesntQueueADriverRMSaysIsQueued() async {
        let m = queuer(FakeLookup([answer(a, queued: 40)]))
        await m.scan("AXT-8-1-0A7QK")
        #expect(m.outbox.waiting.isEmpty)
        #expect(m.scanProblem == "#24 Kerry Marlowe is already in the queue.")
        #expect(m.refusals == 1)
    }

    @Test func doesntQueueADriverAlreadyShownQueued() async {
        let m = queuer(FakeLookup([answer(a)]))
        m.add(a)
        await m.scan("AXT-8-1-0A7QK")
        #expect(m.outbox.waiting.count == 1)
        #expect(m.scanProblem == "#24 Kerry Marlowe is already in the queue.")
    }

    @Test func refusesAnotherEventsLabel() async {
        let lookup = FakeLookup([answer(a)])
        let m = queuer(lookup)
        await m.scan("AXT-3-1-0A7QK")
        #expect(m.outbox.waiting.isEmpty)
        #expect(m.scanProblem == EntryScan.otherEvent)
        #expect(await lookup.asked.isEmpty)
    }

    @Test func showsRMsReasonForAnUnknownLabel() async {
        let m = queuer(FakeLookup())
        await m.scan("AXT-8-1-0A7QL")
        #expect(m.outbox.waiting.isEmpty)
        #expect(m.scanProblem == "That driver isn’t registered for this event.")
    }

    @Test func queuesADriverRegisteredSinceTheListLoaded() async {
        let late = coded(entry(9, "99", "Late", "Comer"), "AXT-8-9-00001")
        let m = queuer(FakeLookup([answer(late)]))
        await m.scan("AXT-8-9-00001")
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 9)])
        #expect(m.adding.map(\.id) == [9], "shown as waiting in line")
    }

    @Test func withoutEntryCodesACodeIsJustASearch() {
        let m = queuer(nil)
        #expect(!m.canScan)
        m.search = "AXT-8-1-0A7QK"
        m.addFromSearch()
        #expect(m.search == "AXT-8-1-0A7QK")
        #expect(m.outbox.waiting.isEmpty)
    }

    // MARK: Check-in

    func desk(_ lookup: FakeLookup?, entries: [Entry]) async -> CheckInModel {
        let m = CheckInModel(
            event: .sample, permissions: ["checkin.drivers"], reader: FakeReader(entries: entries),
            editor: FakeEditor(base: a), realtime: FakeRealtime(), codes: lookup,
            send: offline)
        await m.reload()
        return m
    }

    @Test func aScanChecksTheDriverInAndShowsTheirRow() async throws {
        var waiting = b
        waiting.checkedIn = false
        let m = await desk(FakeLookup(), entries: [a, waiting])
        m.search = "axt/8/2/0b000"
        m.submitSearch()
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.outbox.waiting.map(\.participantId) == [2])
        #expect(m.search == "7")
        #expect(m.filter == .all)
        #expect(m.list.first?.id == 2)
        #expect(m.list.first?.checkedIn == true)
        #expect(m.scanNotice == ScanNotice(text: "Checked in #7 Sam Ortiz.", ok: true))
        // Undo still works on the row.
        m.undoCheckIn(m.list[0])
        #expect(m.list.first?.checkedIn == false)
        #expect(m.scanNotice == nil)
    }

    @Test func aScanOfSomeoneCheckedInJustShowsThem() async {
        let m = await desk(FakeLookup(), entries: [a, b])
        await m.scan("AXT-8-1-0A7QK")
        #expect(m.outbox.waiting.isEmpty)
        #expect(m.scanNotice == ScanNotice(text: "#24 Kerry Marlowe is already checked in.", ok: true))
    }

    @Test func checkInRefusesAnotherEventsLabel() async {
        let m = await desk(FakeLookup(), entries: [a, b])
        await m.scan("AXT-80-1-0A7QK")
        #expect(m.outbox.waiting.isEmpty)
        #expect(m.scanNotice == ScanNotice(text: EntryScan.otherEvent, ok: false))
    }

    // MARK: Tech

    @Test func aScanFindsTheCarForTech() async {
        let m = TechModel(
            event: .sample, reader: FakeReader(entries: [a, b]), realtime: FakeRealtime(), codes: FakeLookup(),
            send: offline)
        await m.reload()
        m.filter = .passed
        await m.scan("AXT-8-2-0B000")
        #expect(m.filter == .all)
        #expect(m.list.map(\.id) == [2])
        #expect(m.outbox.waiting.isEmpty, "a scan only finds the car")
        #expect(m.scanNotice == ScanNotice(text: "#7 Sam Ortiz: not teched yet.", ok: true))
    }
}
