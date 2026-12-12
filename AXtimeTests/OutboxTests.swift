// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// A server that can be switched off (Wi-Fi drop) and refuses some runs.
actor FakeSender: ConeSender {
    var online = true
    var refused: Set<Int> = []
    private(set) var received: [ConeChange] = []

    func setOnline(_ value: Bool) { online = value }
    func refuse(_ runId: Int) { refused.insert(runId) }

    func send(_ change: ConeChange) async throws {
        guard online else { throw RMError.network("offline") }
        if refused.contains(change.runId) {
            throw RMError.server(status: 404, code: "not_found", message: "Run not found")
        }
        received.append(change)
    }
}

@MainActor
struct OutboxTests {
    @Test func sendsInOrder() async {
        let server = FakeSender()
        let outbox = Outbox(sender: server)
        let a = ConeChange(runId: 1, body: .delta(1))
        let b = ConeChange(runId: 2, body: .delta(1))
        let c = ConeChange(runId: 1, body: .delta(-1))
        for change in [a, b, c] { outbox.add(change) }
        await outbox.flush()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await server.received == [a, b, c])
        #expect(outbox.waiting.isEmpty)
    }

    @Test func waitsWhileOfflineThenSends() async {
        let server = FakeSender()
        await server.setOnline(false)
        let outbox = Outbox(sender: server)
        let a = ConeChange(runId: 1, body: .delta(1))
        let b = ConeChange(runId: 1, body: .station(station: 0, cones: 1, penalty: .dnf))
        outbox.add(a)
        outbox.add(b)
        await outbox.flush()
        #expect(outbox.waiting == [a, b])
        #expect(outbox.isStalled)
        #expect(outbox.waiting(for: 1).count == 2)
        #expect(outbox.waiting(for: 2).isEmpty)

        await server.setOnline(true)
        await outbox.flush()
        #expect(await server.received == [a, b])
        #expect(outbox.waiting.isEmpty)
        #expect(!outbox.isStalled)
    }

    @Test func dropsRefusedChangesAndCarriesOn() async {
        let server = FakeSender()
        await server.refuse(7)
        let outbox = Outbox(sender: server)
        let gone = ConeChange(runId: 7, body: .delta(1))
        let ok = ConeChange(runId: 8, body: .delta(1))
        outbox.add(gone)
        outbox.add(ok)
        await outbox.flush()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await server.received == [ok])
        #expect(outbox.lastRefusal == "Run not found")
        #expect(outbox.waiting.isEmpty)
    }

    @Test func keepsChangesWhenTheSignInEnded() async {
        let outbox = Outbox<ConeChange>(send: { _ in
            throw RMError.server(status: 401, code: "unauthorized", message: "Sign in first")
        })
        let a = ConeChange(runId: 1, body: .delta(1))
        outbox.add(a)
        await outbox.flush()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(outbox.waiting == [a], "kept for after the PIN sign-in")
        #expect(outbox.needsSignIn)
        #expect(outbox.lastRefusal == nil)
    }

    @Test func keepsATakenChangeUntilTheStreamShowsIt() async {
        let outbox = Outbox<ConeChange>(send: { _ in })
        let a = ConeChange(runId: 1, body: .delta(1))
        outbox.add(a)
        await outbox.flush()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(outbox.waiting.isEmpty)
        #expect(outbox.pending == [a], "the answer came first: still shown")
        #expect(outbox.pending(for: 1) == [a])
        outbox.streamUpdated()
        #expect(outbox.pending.isEmpty, "the stream has it now")
    }

    @Test func dropsATakenChangeTheStreamAlreadyShowed() async {
        let ref = OutboxRef()
        let outbox = Outbox<ConeChange>(send: { _ in await MainActor.run { ref.outbox?.streamUpdated() } })
        ref.outbox = outbox
        outbox.add(ConeChange(runId: 1, body: .delta(1)))
        await outbox.flush()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(outbox.pending.isEmpty, "the stream message beat the answer, so nothing is laid on top")
    }

    @Test func forgetsATakenChangeTheStreamNeverShows() async {
        let clock = TestClock()
        let outbox = Outbox<ConeChange>(now: { clock.now }, send: { _ in })
        outbox.add(ConeChange(runId: 1, body: .delta(1)))
        await outbox.flush()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(outbox.sent.count == 1)
        clock.now = clock.now.addingTimeInterval(Outbox<ConeChange>.sentLifetime + 1)
        await outbox.flush()
        #expect(outbox.sent.isEmpty)
    }

    @Test func encodesBodiesAsRMExpects() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let delta = String(decoding: try encoder.encode(ConeChange.Body.delta(-1)), as: UTF8.self)
        #expect(delta == #"{"delta":-1}"#)
        let station = String(
            decoding: try encoder.encode(ConeChange.Body.station(station: 0, cones: 2, penalty: .off)),
            as: UTF8.self)
        #expect(station == #"{"cones":2,"penalty":"off","station":0}"#)
        let cleared = String(
            decoding: try encoder.encode(ConeChange.Body.station(station: 0, cones: 0, penalty: .none)),
            as: UTF8.self)
        #expect(cleared == #"{"cones":0,"penalty":"","station":0}"#)
    }
}

@MainActor final class OutboxRef { var outbox: Outbox<ConeChange>? }

@MainActor final class TestClock { var now = Date(timeIntervalSince1970: 1_800_000_000) }
