// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// The event's "Who can be queued" check on the Car Queuer: tags, refusals and Queue anyway.
@MainActor
struct QueueCheckTests {
    let ready = entry(1, "41", "Ellis", "Kane", teched: true)
    let notTeched = entry(2, "43", "Robin", "Hale", teched: false)
    var notIn: Entry {
        var e = entry(3, "42", "Frankie", "Lowe", teched: false)
        e.checkedIn = false
        return e
    }

    func event(_ check: String?) -> Event {
        var e = Event.sample
        e.queueCheck = check
        return e
    }

    func model(_ check: String?, canOverride: Bool = false, writes: FakeWrites<QueueWrite> = FakeWrites())
        -> CarQueuerModel
    {
        let list = [ready, notTeched, notIn]
        let m = CarQueuerModel(
            event: event(check), reader: FakeReader(event: event(check), entries: list), realtime: FakeRealtime(),
            canOverride: { canOverride }, send: { try await writes.send($0) })
        m.setEntries(list)
        return m
    }

    @Test func eachCheckTagsWhatItShould() {
        #expect(QueueCheck(nil) == .off)
        #expect(QueueCheck("nonsense") == .off)
        #expect(QueueCheck("off").block(for: notIn) == nil)
        #expect(QueueCheck("registered").block(for: notIn) == nil)
        #expect(QueueCheck("checked_in").block(for: notIn)?.tag == "Not checked in")
        #expect(QueueCheck("checked_in").block(for: notTeched) == nil)
        #expect(QueueCheck("teched").block(for: notTeched)?.tag == "No tech")
        #expect(QueueCheck("teched").block(for: notIn)?.tag == "Not checked in")
        #expect(QueueCheck("teched").block(for: ready) == nil)
        // A list without check-in (an older RM, or a role not told): RM decides on the tap.
        var unknown = notIn
        unknown.checkedIn = nil
        #expect(QueueCheck("checked_in").block(for: unknown) == nil)
    }

    @Test func aCarQueuerIsToldWhyAndNothingIsSent() {
        let m = model("checked_in")
        m.search = "42"
        m.addFromSearch()
        #expect(m.outbox.waiting.isEmpty)
        #expect(m.scanProblem == "Car 42 isn’t checked in yet. Send the driver to check-in.")
        #expect(m.refusals == 1)
        #expect(m.search.isEmpty)
        #expect(m.askingToOverride == nil)
        m.add(ready)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 1)])
        #expect(m.scanProblem == nil)
    }

    @Test func someoneWhoMayOverrideIsAskedThenItGoesWithOverride() async throws {
        let writes = FakeWrites<QueueWrite>()
        let m = model("teched", canOverride: true, writes: writes)
        m.add(notTeched)
        #expect(m.askingToOverride == notTeched)
        #expect(m.outbox.waiting.isEmpty)
        #expect(m.refusals == 0)
        m.queueAnyway(notTeched)
        #expect(m.askingToOverride == nil)
        await m.outbox.flush()
        #expect(await writes.received.map(\.change) == [.add(participantId: 2, overrideCheck: true)])
    }

    @Test func theRunGroupQuestionComesBeforeTheOverride() async throws {
        let writes = FakeWrites<QueueWrite>()
        let m = model("teched", canOverride: true, writes: writes)
        var blueNotTeched = notTeched
        blueNotTeched.runGroupId = 16
        m.setEntries([ready, blueNotTeched, notIn])
        m.add(blueNotTeched)
        #expect(m.askingOutOfGroup == blueNotTeched)
        #expect(m.askingToOverride == nil)
        m.queueOutOfGroup(blueNotTeched)
        #expect(m.askingToOverride == blueNotTeched)
        m.queueAnyway(blueNotTeched)
        #expect(m.askingOutOfGroup == nil)
        await m.outbox.flush()
        #expect(await writes.received.map(\.change) == [.add(participantId: 2, overrideCheck: true)])
    }

    @Test func aDriverCheckedInMeanwhileDropsOutOfTheQuestion() {
        let m = model("checked_in", canOverride: true)
        m.add(notIn)
        #expect(m.askingToOverride == notIn)
        var nowIn = notIn
        nowIn.checkedIn = true
        m.setEntries([ready, notTeched, nowIn])
        #expect(m.askingToOverride == nil)
        m.add(nowIn)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 3)])
    }

    @Test func aScanUsesRMsFreshCopy() async {
        // The list says not checked in; RM's answer to the scan says checked in since.
        let listed = coded(notIn, "AXT-8-3-00001")
        var fresh = listed
        fresh.checkedIn = true
        let lookup = FakeLookup([EntryCodeAnswer(code: "AXT-8-3-00001", full: false, entry: fresh, queuedRunId: nil)])
        let m = CarQueuerModel(
            event: event("checked_in"), reader: FakeReader(event: event("checked_in")), realtime: FakeRealtime(),
            codes: lookup, send: { _ in throw RMError.network("offline") })
        m.setEntries([ready, listed])
        await m.scan("AXT-8-3-00001")
        #expect(m.scanProblem == nil)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 3)])
        #expect(m.entry(3)?.checkedIn == true)
    }

    @Test func offQueuesAnyoneAsBefore() {
        let m = model(nil)
        m.add(notIn)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 3)])
    }
}
