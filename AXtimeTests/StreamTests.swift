// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

struct SeqTrackerTests {
    @Test func waitsForInitBeforeApplying() {
        var t = SeqTracker()
        #expect(t.check(5) == .waitingForInit)
    }

    @Test func appliesConsecutiveNumbers() {
        var t = SeqTracker()
        t.reset(to: 100)
        #expect(t.check(101) == .apply)
        #expect(t.check(102) == .apply)
        #expect(t.last == 102)
    }

    @Test func ignoresRepeats() {
        var t = SeqTracker()
        t.reset(to: 100)
        #expect(t.check(100) == .duplicate)
        #expect(t.check(99) == .duplicate)
        #expect(t.last == 100)
    }

    @Test func spotsGaps() {
        var t = SeqTracker()
        t.reset(to: 100)
        #expect(t.check(102) == .gap)
        #expect(t.last == 100, "a gap doesn't move the number on")
    }
}

/// Stands in for the socket: records requests and lets a test push server messages.
@MainActor
final class FakeRealtime: RealtimeClient {
    var state: RealtimeState = .connected
    var onConnect: (() -> Void)?
    var handlers: [String: (JSONValue) -> Void] = [:]
    var requests: [(String, JSONValue)] = []
    var ack: JSONValue = .object(["ok": .bool(true), "seq": .number(1), "upToDate": .bool(false)])

    func connect() {}
    func disconnect() {}
    func on(_ event: String, _ handler: @escaping (JSONValue) -> Void) { handlers[event] = handler }
    func request(_ event: String, _ payload: JSONValue) async throws -> JSONValue {
        requests.append((event, payload))
        return ack
    }
    func push(_ event: String, _ message: JSONValue) { handlers[event]?(message) }
}

@MainActor
struct StreamSubscriptionTests {
    func message(seq: Int, eventId: Int = 8) -> JSONValue {
        .object(["eventId": .number(Double(eventId)), "seq": .number(Double(seq)), "items": .array([])])
    }

    @Test func appliesInOrderAndRejoinsOnGap() async throws {
        let fake = FakeRealtime()
        var inits = 0
        var changes: [Int] = []
        let sub = StreamSubscription(
            client: fake, eventId: 8, stream: "runs", initEvent: "runs:init",
            changeEvents: ["runs:upsert", "runs:remove"],
            onInit: { _ in inits += 1 },
            onChange: { _, m in changes.append(m["seq"]?.intValue ?? -1) })

        fake.push("runs:upsert", message(seq: 9))  // before the snapshot: ignored
        fake.push("runs:init", message(seq: 10))
        fake.push("runs:upsert", message(seq: 11))
        fake.push("runs:remove", message(seq: 12))
        fake.push("runs:upsert", message(seq: 12))  // repeat: ignored
        fake.push("runs:upsert", message(seq: 13, eventId: 9))  // another event: ignored
        #expect(inits == 1)
        #expect(changes == [11, 12])

        fake.push("runs:upsert", message(seq: 14))  // 13 went missing
        #expect(changes == [11, 12])
        try await Task.sleep(for: .milliseconds(50))
        let join = try #require(fake.requests.last)
        #expect(join.0 == "stream:join")
        #expect(join.1["seq"] == nil, "a gap asks for a fresh snapshot")
        _ = sub
    }

    @Test func rejoinsWithLastSeq() async throws {
        let fake = FakeRealtime()
        let sub = StreamSubscription(
            client: fake, eventId: 8, stream: "queue", initEvent: "queue:init",
            changeEvents: ["queue:update"], onInit: { _ in }, onChange: { _, _ in })
        fake.push("queue:init", message(seq: 40))
        fake.push("queue:update", message(seq: 41))
        sub.join()
        try await Task.sleep(for: .milliseconds(50))
        #expect(fake.requests.last?.1["seq"]?.intValue == 41)
        #expect(fake.requests.last?.1["stream"]?.stringValue == "queue")
    }

    @Test func reportsRefusal() async throws {
        let fake = FakeRealtime()
        fake.ack = .object(["ok": .bool(false), "error": .string("forbidden")])
        let sub = StreamSubscription(
            client: fake, eventId: 8, stream: "runs", initEvent: "runs:init",
            changeEvents: [], onInit: { _ in }, onChange: { _, _ in })
        var failure: StreamSubscription.Failure?
        sub.onFailure = { failure = $0 }
        sub.join()
        try await Task.sleep(for: .milliseconds(50))
        #expect(failure == .refused("forbidden"))
    }
}
