// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

@MainActor
struct TechTests {
    func model(
        _ writes: FakeWrites<TechWrite> = FakeWrites(), realtime: FakeRealtime = FakeRealtime(),
        reader: FakeReader = FakeReader()
    ) -> TechModel {
        TechModel(event: .sample, reader: reader, realtime: realtime, send: { try await writes.send($0) })
    }

    func json(_ e: Entry) throws -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .number(Double(e.id)), "firstName": .string(e.firstName), "lastName": .string(e.lastName),
            "carNumber": .string(e.carNumber), "className": .string(e.className),
            "isPlaceholder": .bool(e.isPlaceholder ?? false), "teched": .bool(e.teched ?? false),
            "techNote": .string(e.techNote ?? ""), "checkedIn": .bool(true),
            "paid": .bool(true),  // RM sends more than the app reads
        ]
        o["carMake"] = .string(e.carMake ?? "")
        return .object(o)
    }

    func regInit(_ entries: [Entry]) throws -> JSONValue {
        .object(["eventId": .number(8), "seq": .number(1), "items": .array(try entries.map(json)), "workers": .array([])])
    }

    @Test func followsTheRegStream() async throws {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        try await Task.sleep(for: .milliseconds(50))
        let join = fake.requests.first { $0.1["stream"]?.stringValue == "reg" }
        #expect(join != nil, "joins the reg stream")

        try fake.push("reg:init", regInit([
            entry(1, "24", "Kerry", "Marlowe", teched: true),
            entry(2, "7", "Sam", "Ortiz", teched: false),
            entry(3, "0001", "UNKNOWN", "DRIVER", placeholder: true),
        ]))
        #expect(m.shown.count == 2, "unknown drivers are left out")
        #expect(m.passedCount == 1)
        #expect(m.list.map(\.carNumber) == ["7"])

        // A worker check-in shares the stream's numbers: it must not look like a gap.
        fake.push("reg:worker", .object(["eventId": .number(8), "seq": .number(2), "checkin": .object([:])]))
        try fake.push("reg:upsert", .object([
            "eventId": .number(8), "seq": .number(3),
            "participant": try json(entry(2, "7", "Sam", "Ortiz", teched: true)),
        ]))
        #expect(m.passedCount == 2)
        fake.push("reg:remove", .object(["eventId": .number(8), "seq": .number(4), "id": .number(1)]))
        #expect(m.shown.map(\.id) == [2])
        try await Task.sleep(for: .milliseconds(50))
        #expect(fake.requests.filter { $0.0 == "stream:join" }.count == 1, "no gap, no rejoin")
    }

    @Test func passAndFailShowAtOnceAndSend() async throws {
        let writes = FakeWrites<TechWrite>()
        await writes.setOnline(false)
        let fake = FakeRealtime()
        let m = model(writes, realtime: fake)
        m.start()
        try fake.push("reg:init", regInit([entry(1, "24", "Kerry", "Marlowe"), entry(2, "7", "Sam", "Ortiz")]))

        m.pass(m.shown[0])
        m.fail(m.shown[1], note: "   ")  // a fail needs a note
        #expect(m.outbox.waiting.count == 1)
        m.fail(m.shown[1], note: " Loose battery ")
        #expect(m.passedCount == 1)
        #expect(m.shown[1].techNote == "Loose battery")
        #expect(TechModel.failed(m.shown[1]))
        #expect(m.isWaiting(m.shown[0]))

        await writes.setOnline(true)
        await m.outbox.flush()
        try await Task.sleep(for: .milliseconds(50))
        let sent = await writes.received
        #expect(sent.map(\.passed) == [true, false])
        #expect(sent.map(\.note) == [nil, "Loose battery"])
    }

    @Test func listsFailedCarsFirstAndSearches() throws {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        try fake.push("reg:init", regInit([
            entry(1, "24", "Kerry", "Marlowe"),
            entry(2, "7", "Sam", "Ortiz", note: "No helmet"),
            entry(3, "12", "Lee", "Park", teched: true),
        ]))
        #expect(m.list.map(\.carNumber) == ["7", "24"])
        m.filter = .all
        #expect(m.list.map(\.carNumber) == ["7", "12", "24"])
        m.search = "park"
        #expect(m.list.map(\.carNumber) == ["12"])
        m.search = "mazda"
        #expect(m.list.count == 3, "searches the car too")
    }

    @Test func encodesTheBodyAsRMExpects() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let pass = String(decoding: try encoder.encode(TechWrite(participantId: 1, passed: true, note: nil)), as: UTF8.self)
        #expect(pass == #"{"value":true}"#)
        let fail = String(decoding: try encoder.encode(TechWrite(participantId: 1, passed: false, note: "Loose battery")), as: UTF8.self)
        #expect(fail == #"{"note":"Loose battery","value":false}"#)
    }

    @Test func pullToRefreshAppliesTheHTTPList() async throws {
        let fake = FakeRealtime()
        let m = model(realtime: fake, reader: FakeReader(entries: [entry(1, "24", "Kerry", "Marlowe", teched: true)]))
        m.start()
        try fake.push("reg:init", regInit([entry(1, "24", "Kerry", "Marlowe")]))
        #expect(m.passedCount == 0)
        await m.refresh()
        #expect(m.passedCount == 1, "refresh replaces the list after the stream was heard")
    }

    @Test func describesTheCar() {
        #expect(entry(1, "24", "A", "B").car == "2019 Mazda Miata, Red")
        let bare = Entry(id: 1, firstName: "A", lastName: "B", carNumber: "1", className: "CS")
        #expect(bare.car == "")
    }
}
