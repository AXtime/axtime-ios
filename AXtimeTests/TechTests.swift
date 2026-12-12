// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

@MainActor
struct TechTests {
    func model(
        _ writes: FakeWrites<TechWrite> = FakeWrites(), realtime: FakeRealtime = FakeRealtime(),
        reader: FakeReader = FakeReader(), store: TechStore? = nil, now: @escaping () -> Date = Date.init
    ) -> TechModel {
        TechModel(
            event: .sample, reader: reader, realtime: realtime, store: store, now: now,
            send: { try await writes.send($0) })
    }

    func tempStore() -> TechStore {
        TechStore(url: FileManager.default.temporaryDirectory.appending(path: "tech-\(UUID().uuidString).json"))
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

    @Test func storeKeepsTheListAndUnsentResults() throws {
        let store = tempStore()
        defer { store.delete() }
        #expect(store.load() == nil)
        let saved = TechSnapshot(
            entries: [entry(1, "24", "Kerry", "Marlowe", note: "Loose battery")],
            unsent: [StoredTechWrite(TechWrite(participantId: 1, passed: true, note: nil))],
            syncedAt: Date(timeIntervalSince1970: 1_800_000_000))
        store.save(saved)
        #expect(store.load() == saved)
        let a = TechStore(server: URL(string: "http://10.0.0.5:5181")!, eventId: 8, directory: URL.temporaryDirectory)
        let b = TechStore(server: URL(string: "http://10.0.0.6:5181")!, eventId: 8, directory: URL.temporaryDirectory)
        #expect(a.url != b.url, "one file per server and event")
        let dash = TechStore(server: URL(string: "http://a-b:5181")!, eventId: 8, directory: URL.temporaryDirectory)
        let dot = TechStore(server: URL(string: "http://a.b:5181")!, eventId: 8, directory: URL.temporaryDirectory)
        #expect(dash.url != dot.url, "similar names don't share a file")
    }

    @Test func worksOutOfRangeAndAfterTheAppIsClosed() async throws {
        let store = tempStore()
        defer { store.delete() }
        let synced = Date(timeIntervalSince1970: 1_800_000_000)

        // At the trailer: the list arrives.
        let first = FakeRealtime()
        let m = model(realtime: first, store: store, now: { synced })
        m.start()
        try first.push("reg:init", regInit([entry(1, "24", "Kerry", "Marlowe"), entry(2, "7", "Sam", "Ortiz")]))
        #expect(m.syncedAt == synced)

        // Out of range: results wait, and are on disk.
        let offline = FakeWrites<TechWrite>()
        await offline.setOnline(false)
        let walking = model(offline, realtime: FakeRealtime(), store: store)
        #expect(walking.shown.count == 2, "the list opens with no network")
        #expect(walking.syncedAt == synced)
        walking.pass(walking.shown[0])
        walking.fail(walking.shown[1], note: "Loose battery")
        await walking.outbox.flush()
        #expect(walking.outbox.waiting.count == 2)
        #expect(store.load()?.unsent.map(\.participantId) == [1, 2])
        walking.stop()

        // iOS closed the app; back in range it opens again and sends them, in order.
        let back = FakeWrites<TechWrite>()
        let fake = FakeRealtime()
        let reopened = model(back, realtime: fake, store: store)
        #expect(reopened.passedCount == 1, "saved results still show")
        #expect(reopened.shown[1].techNote == "Loose battery")
        await reopened.outbox.flush()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await back.received.map(\.participantId) == [1, 2])
        #expect(await back.received.map(\.note) == [nil, "Loose battery"])
        #expect(store.load()?.unsent.isEmpty == true)

        // And the fresh list brings a walk-up who registered meanwhile.
        reopened.start()
        try fake.push("reg:init", regInit([
            entry(1, "24", "Kerry", "Marlowe", teched: true), entry(2, "7", "Sam", "Ortiz", note: "Loose battery"),
            entry(3, "88", "Jo", "New"),
        ]))
        #expect(reopened.shown.count == 3)
        #expect(store.load()?.entries.count == 3)
    }

    @Test func describesTheCar() {
        #expect(entry(1, "24", "A", "B").car == "2019 Mazda Miata, Red")
        let bare = Entry(id: 1, firstName: "A", lastName: "B", carNumber: "1", className: "CS")
        #expect(bare.car == "")
    }
}
