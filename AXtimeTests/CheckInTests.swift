// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// Answers fixes and walk-ups like RM: car 7 is taken.
actor FakeEditor: EntryEditor {
    private(set) var fixes: [EntryFix] = []
    private(set) var walkUps: [WalkUp] = []
    var base: Entry

    init(base: Entry) { self.base = base }

    func updateEntry(id: Int, fix: EntryFix) async throws -> Entry {
        if fix.carNumber == "7" {
            throw RMError.server(status: 409, code: "conflict", message: "Already used by Sam Ortiz (CS)")
        }
        fixes.append(fix)
        let e = base
        return Entry(id: id, firstName: e.firstName, lastName: e.lastName, carNumber: fix.carNumber ?? e.carNumber,
                  className: fix.className ?? e.className, runGroupId: fix.runGroupId ?? e.runGroupId,
                  checkedIn: e.checkedIn, paid: e.paid)
    }

    func createEntry(eventId: Int, walkUp: WalkUp) async throws -> Entry {
        walkUps.append(walkUp)
        return Entry(id: 99, firstName: walkUp.firstName, lastName: walkUp.lastName, carNumber: walkUp.carNumber,
                     className: walkUp.className, runGroupId: walkUp.runGroupId, checkedIn: false, paid: false)
    }
}

@MainActor
struct CheckInTests {
    let a = entry(1, "24", "Kerry", "Marlowe")
    let b = entry(2, "7", "Sam", "Ortiz")

    func model(
        _ writes: FakeWrites<CheckInWrite> = FakeWrites(), permissions: Set<String> = ["checkin.drivers"],
        realtime: FakeRealtime = FakeRealtime(), editor: FakeEditor? = nil
    ) -> CheckInModel {
        CheckInModel(
            event: .sample, permissions: permissions, reader: FakeReader(),
            editor: editor ?? FakeEditor(base: a), realtime: realtime, send: { try await writes.send($0) })
    }

    func regInit(_ entries: [(Entry, Bool)]) -> JSONValue {
        .object([
            "eventId": .number(8), "seq": .number(1), "workers": .array([]),
            "items": .array(entries.map { (e, checkedIn) -> JSONValue in
                var o: [String: JSONValue] = [
                    "id": .number(Double(e.id)), "firstName": .string(e.firstName), "lastName": .string(e.lastName),
                    "carNumber": .string(e.carNumber), "className": .string(e.className),
                    "checkedIn": .bool(checkedIn), "paid": .bool(e.id != 2), "isPlaceholder": .bool(false),
                ]
                if let group = e.runGroupId { o["runGroupId"] = .number(Double(group)) }
                return .object(o)
            }),
        ])
    }

    @Test func checksInAndUndoesThroughTheOutbox() async throws {
        let writes = FakeWrites<CheckInWrite>()
        await writes.setOnline(false)
        let fake = FakeRealtime()
        let m = model(writes, realtime: fake)
        m.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(fake.requests.contains { $0.1["stream"]?.stringValue == "reg" })
        fake.push("reg:init", regInit([(a, false), (b, true)]))
        #expect(m.checkedInCount == 1)
        #expect(m.list.map(\.carNumber) == ["24"], "waiting by default")

        m.checkIn(m.list[0])
        #expect(m.checkedInCount == 2, "shown at once")
        #expect(m.isWaiting(m.shown[0]))
        m.undoCheckIn(m.shown[1])
        #expect(m.checkedInCount == 1)

        await writes.setOnline(true)
        await m.outbox.flush()
        try await Task.sleep(for: .milliseconds(50))
        let sent = await writes.received
        #expect(sent.map(\.participantId) == [1, 2])
        #expect(sent.map(\.value) == [true, false])
        #expect(sent.allSatisfy { $0.flag == .checkedIn })
    }

    @Test func searchFindsNumbersAndNames() {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        fake.push("reg:init", regInit([(a, false), (b, false), (entry(3, "247", "Ana", "Reyes"), false)]))
        m.search = "24"
        #expect(m.list.map(\.carNumber) == ["24", "247"], "exact number first")
        m.search = "ortiz"
        #expect(m.list.map(\.carNumber) == ["7"])
    }

    @Test func paidIsADeskFlag() async throws {
        let writes = FakeWrites<CheckInWrite>()
        let fake = FakeRealtime()
        let m = model(writes, realtime: fake)
        m.start()
        fake.push("reg:init", regInit([(a, false), (b, false)]))
        #expect(m.canMarkPaid)
        #expect(m.shown[1].paid == false)
        m.setPaid(m.shown[1], true)
        #expect(m.shown[1].paid == true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await writes.received.first?.flag == .paid)
    }

    @Test func walkUpsNeedTheRegistrarPin() async throws {
        let checkin = model(permissions: ["checkin.drivers", "checkin.workers"])
        #expect(!checkin.canAddWalkUps)

        let editor = FakeEditor(base: a)
        let writes = FakeWrites<CheckInWrite>()
        let registrar = model(writes, permissions: ["registration.manage", "checkin.drivers"], editor: editor)
        #expect(registrar.canAddWalkUps)
        var walkUp = WalkUp(firstName: "Jo", lastName: "New", carNumber: "500")
        #expect(!walkUp.isComplete)
        walkUp.className = "CS"
        #expect(walkUp.isComplete)
        let added = try await registrar.addWalkUp(walkUp)
        #expect(added.id == 99)
        #expect(registrar.shown.first { $0.id == 99 }?.checkedIn == true, "checked in as they're added")
        #expect(registrar.list.map(\.id) == [99], "and shown")
        #expect(await editor.walkUps == [walkUp])
        try await Task.sleep(for: .milliseconds(50))
        #expect(await writes.received.map(\.participantId) == [99])
    }

    @Test func fixSendsOnlyWhatChanged() async throws {
        let editor = FakeEditor(base: a)
        let fake = FakeRealtime()
        let m = model(realtime: fake, editor: editor)
        m.start()
        fake.push("reg:init", regInit([(a, false)]))
        let current = m.shown[0]

        try await m.fix(current, with: EntryFix(carNumber: "24", className: "cs"))
        #expect(await editor.fixes.isEmpty, "nothing changed, nothing sent")

        try await m.fix(current, with: EntryFix(carNumber: " 42 ", className: "STR"))
        #expect(await editor.fixes == [EntryFix(carNumber: "42", className: "STR")])
        #expect(m.shown[0].carNumber == "42")

        await #expect(throws: RMError.server(status: 409, code: "conflict", message: "Already used by Sam Ortiz (CS)")) {
            try await m.fix(m.shown[0], with: EntryFix(carNumber: "7"))
        }    }

    @Test func fixCanClearTheRunGroup() async throws {
        var grouped = a
        grouped.runGroupId = 16
        let editor = FakeEditor(base: grouped)
        let fake = FakeRealtime()
        let m = model(realtime: fake, editor: editor)
        m.start()
        fake.push("reg:init", regInit([(grouped, false)]))
        let current = m.shown[0]
        #expect(current.runGroupId == 16)

        try await m.fix(current, with: EntryFix(runGroupId: .some(16)))
        #expect(await editor.fixes.isEmpty, "same group, nothing sent")

        // The form picked "None".
        let none: Int? = nil
        try await m.fix(current, with: EntryFix(runGroupId: none))
        #expect(await editor.fixes == [EntryFix(runGroupId: .some(nil))])
        #expect(m.shown[0].runGroupId == nil)
    }

    @Test func encodesBodiesAsRMExpects() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let fix = String(decoding: try encoder.encode(EntryFix(carNumber: "42", runGroupId: 16)), as: UTF8.self)
        #expect(fix == #"{"carNumber":"42","runGroupId":16}"#)
        let clear = String(decoding: try encoder.encode(EntryFix(runGroupId: .some(nil))), as: UTF8.self)
        #expect(clear == #"{"runGroupId":null}"#)
        let walkUp = String(decoding: try encoder.encode(WalkUp(firstName: "Jo", lastName: "New", carNumber: "500", className: "CS")), as: UTF8.self)
        #expect(walkUp == #"{"carColor":"","carMake":"","carModel":"","carNumber":"500","className":"CS","firstName":"Jo","lastName":"New"}"#)
    }

    @Test func showsRMsFieldMessages() throws {
        let body = try JSONDecoder().decode(APIErrorBody.self, from: Data(#"""
            {"error":{"code":"conflict","message":"Car 7 is already registered","fields":{"carNumber":"Already used by Sam Ortiz (CS)"}}}
            """#.utf8))
        #expect(body.error.bestMessage == "Already used by Sam Ortiz (CS)")
        let plain = try JSONDecoder().decode(APIErrorBody.self, from: Data(#"{"error":{"code":"forbidden","message":"No"}}"#.utf8))
        #expect(plain.error.bestMessage == "No")
    }

    @Test func routesBothDeskRoles() {
        #expect(Route.screen(for: "registrar", event: .sample) == .checkIn(.sample))
        #expect(Route.screen(for: "worker_checkin", event: .sample) == .checkIn(.sample))
        #expect(Route.screen(for: "time_keeper", event: .sample) == nil)
    }
}
