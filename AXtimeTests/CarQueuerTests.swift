// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// Reads for the queue and tech screens without a server.
struct FakeReader: EventReader {
    var event: Event = .sample
    var entries: [Entry] = []
    var classes: [SeasonClass] = []
    func event(id: Int) async throws -> Event { event }
    func entries(eventId: Int) async throws -> [Entry] { entries }
    func seasonClasses(seasonId: Int) async throws -> [SeasonClass] { classes }
}

/// Counts the reads a screen makes.
actor ReadCounter {
    private(set) var entries = 0
    func addEntries() { entries += 1 }
}

struct CountingReader: EventReader {
    let counter: ReadCounter
    func event(id: Int) async throws -> Event { .sample }
    func entries(eventId: Int) async throws -> [Entry] {
        await counter.addEntries()
        return []
    }
    func seasonClasses(seasonId: Int) async throws -> [SeasonClass] { [] }
}

/// Records what a screen sends; can be switched off like a dropped Wi-Fi.
actor FakeWrites<Item: Sendable> {
    var online = true
    private(set) var received: [Item] = []
    func setOnline(_ value: Bool) { online = value }
    func send(_ item: Item) throws {
        guard online else { throw RMError.network("offline") }
        received.append(item)
    }
}

extension Event {
    static let sample = Event(
        id: 8, clubId: 2, name: "Points Event #8", date: "2026-12-10", isLive: true,
        conePenaltyMs: 2000, currentRunGroupId: 15,
        runGroups: [RunGroup(id: 15, name: "Red", color: "#d32f2f"), RunGroup(id: 16, name: "Blue", color: "#1976d2")])
}

func entry(_ id: Int, _ number: String, _ first: String, _ last: String, cls: String = "CS", group: Int? = 15,
           placeholder: Bool = false, teched: Bool? = nil, note: String? = nil) -> Entry {
    Entry(id: id, firstName: first, lastName: last, carNumber: number, className: cls, runGroupId: group,
          carYear: 2019, carMake: "Mazda", carModel: "Miata", carColor: "Red", isPlaceholder: placeholder,
          checkedIn: true, teched: teched, techNote: note)
}

/// A queue item as RM sends it: the run with its driver.
func queued(_ runId: Int, _ e: Entry, runNumber: Int) -> JSONValue {
    .object([
        "id": .number(Double(runId)), "participantId": .number(Double(e.id)),
        "runNumber": .number(Double(runNumber)), "status": .string("Q"), "rawMs": .number(0),
        "cones": .number(0), "coneHits": .array([]), "penalty": .string(""), "finishedAt": .null,
        "driver": .object([
            "id": .number(Double(e.id)), "carNumber": .string(e.carNumber), "firstName": .string(e.firstName),
            "lastName": .string(e.lastName), "className": .string(e.className),
            "runGroupId": e.runGroupId.map { .number(Double($0)) } ?? .null,
        ]),
    ])
}

@MainActor
struct CarQueuerTests {
    let a = entry(1, "24", "Kerry", "Marlowe")
    let b = entry(2, "7", "Sam", "Ortiz")
    let c = entry(3, "247", "Ana", "Reyes", cls: "STR", group: 16)
    let d = entry(4, "12", "Lee", "Park")
    let unknown = entry(5, "0001", "UNKNOWN", "DRIVER", placeholder: true)

    func model(_ writes: FakeWrites<QueueWrite> = FakeWrites(), realtime: FakeRealtime = FakeRealtime()) -> CarQueuerModel {
        let m = CarQueuerModel(event: .sample, reader: FakeReader(), realtime: realtime, send: { try await writes.send($0) })
        m.setEntries([a, b, c, d, unknown])
        return m
    }

    func queueMessage(_ items: [JSONValue], seq: Int = 1) -> JSONValue {
        .object(["eventId": .number(8), "seq": .number(Double(seq)), "items": .array(items)])
    }

    func chrono(_ starts: Int, seq: Int = 1) -> JSONValue {
        .object([
            "eventId": .number(8), "seq": .number(Double(seq)),
            "onCourse": .array(Array(repeating: .object(["at": .number(1)]), count: starts)),
        ])
    }

    /// The queue's first message arriving while the list is still loading doesn't read it again.
    @Test func theListIsReadOnceWhileALoadIsUnderWay() async {
        let counter = ReadCounter()
        let m = CarQueuerModel(
            event: .sample, reader: CountingReader(counter: counter), realtime: FakeRealtime(), send: { _ in })
        m.setQueue(queueMessage([]))
        m.setQueue(queueMessage([], seq: 2))
        for _ in 0..<50 { await Task.yield() }
        #expect(await counter.entries == 1)
    }

    @Test func searchesByNumberFirstThenName() {
        let all = [a, b, c, d, unknown]
        #expect(CarQueuerModel.matches(for: "24", in: all).map(\.id) == [1, 3], "exact number first")
        #expect(CarQueuerModel.matches(for: "ort", in: all).map(\.id) == [2])
        #expect(CarQueuerModel.matches(for: "str", in: all).map(\.id) == [3], "a class name")
        #expect(CarQueuerModel.matches(for: "000", in: all).isEmpty, "unknown drivers are left out")
        #expect(CarQueuerModel.matches(for: "  ", in: all).isEmpty)
    }

    @Test func splitsTheQueueIntoOnCourseAndLine() {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        fake.push("queue:init", queueMessage([queued(10, a, runNumber: 1), queued(11, b, runNumber: 2), queued(12, d, runNumber: 3)]))
        fake.push("chrono:state", chrono(1))
        #expect(m.onCourse.map(\.id) == [10])
        #expect(m.line.map(\.id) == [11, 12])
        #expect(m.spot(of: m.line[0]) == .next)
        #expect(m.spot(of: m.line[1]) == .inLine)
        fake.push("chrono:state", chrono(0, seq: 2))
        #expect(m.onCourse.isEmpty)
    }

    @Test func queuesACarOnceAndShowsItWaiting() async throws {
        let writes = FakeWrites<QueueWrite>()
        await writes.setOnline(false)
        let fake = FakeRealtime()
        let m = model(writes, realtime: fake)
        m.start()
        fake.push("queue:init", queueMessage([queued(10, a, runNumber: 1)]))
        m.search = "7"
        m.addFromSearch()
        #expect(m.search.isEmpty)
        #expect(m.lastQueued == b)
        #expect(m.adding == [b])
        #expect(m.isQueued(b))
        m.add(b)  // a second tap does nothing
        m.add(a)  // already in the queue
        #expect(m.outbox.waiting.count == 1)
        #expect(m.outbox.waiting.first?.change == .add(participantId: 2))

        await writes.setOnline(true)
        await m.outbox.flush()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await writes.received.map(\.change) == [.add(participantId: 2)])
        // Once RM's queue has the car, it's no longer "adding".
        fake.push("queue:update", queueMessage([queued(10, a, runNumber: 1), queued(11, b, runNumber: 2)], seq: 2))
        #expect(m.adding.isEmpty)
        #expect(m.line.map(\.participantId) == [1, 2])
    }

    @Test func returnNeedsOneClearMatch() {
        let m = model()
        m.search = "2"  // 24, 247, 12 … no exact number
        m.addFromSearch()
        #expect(m.outbox.waiting.isEmpty)
        m.search = "24"  // exactly one car 24, though 247 matches too
        m.addFromSearch()
        #expect(m.outbox.waiting.first?.change == .add(participantId: 1))
    }

    @Test func reordersOnlyTheLineAndSendsWhatItSaw() async throws {
        let writes = FakeWrites<QueueWrite>()
        let fake = FakeRealtime()
        let m = model(writes, realtime: fake)
        m.start()
        fake.push("queue:init", queueMessage([queued(10, a, runNumber: 1), queued(11, b, runNumber: 2), queued(12, d, runNumber: 3)]))
        fake.push("chrono:state", chrono(1))
        await writes.setOnline(false)

        m.move(m.line[1], by: -1)  // car 12 ahead of car 7
        #expect(m.shownRuns.map(\.id) == [10, 12, 11], "shown at once")
        #expect(!m.canReorder, "no second move until RM has the first")
        m.move(m.line[1], by: -1)
        #expect(m.outbox.waiting.count == 1)
        #expect(m.outbox.waiting.first?.change == .reorder(runIds: [10, 12, 11], from: [10, 11, 12]))

        await writes.setOnline(true)
        await m.outbox.flush()
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.canReorder)
    }

    @Test func dragWithinTheLine() {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        fake.push("queue:init", queueMessage([queued(10, a, runNumber: 1), queued(11, b, runNumber: 2), queued(12, d, runNumber: 3), queued(13, c, runNumber: 4)]))
        fake.push("chrono:state", chrono(1))
        m.moveInLine(from: [2], to: 0)  // last waiting car to the front of the line
        #expect(m.outbox.waiting.first?.change == .reorder(runIds: [10, 13, 11, 12], from: [10, 11, 12, 13]))
    }

    @Test func dragWithTheBackOfTheLineOnTop() {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        fake.push("queue:init", queueMessage([queued(10, a, runNumber: 1), queued(11, b, runNumber: 2), queued(12, d, runNumber: 3), queued(13, c, runNumber: 4)]))
        fake.push("chrono:state", chrono(1))
        // Shown 13, 12, 11: dragging the bottom row (11, next up) to the top sends it to the back.
        m.moveInLine(from: [2], to: 0, shownAs: .backFirst)
        #expect(m.outbox.waiting.first?.change == .reorder(runIds: [10, 12, 13, 11], from: [10, 11, 12, 13]))
    }

    @Test func removesWaitingCarsButNotOnesOnCourse() {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        fake.push("queue:init", queueMessage([queued(10, a, runNumber: 1), queued(11, b, runNumber: 2)]))
        fake.push("chrono:state", chrono(1))
        m.remove(m.onCourse[0])
        #expect(m.outbox.waiting.isEmpty)
        m.remove(m.line[0])
        #expect(m.outbox.waiting.first?.change == .remove(runId: 11))
        #expect(m.line.isEmpty, "hidden while the removal is waiting")
    }

    @Test func warnsAboutOtherRunGroups() {
        let m = model()
        #expect(m.otherGroup(of: a) == nil)
        #expect(m.otherGroup(of: c)?.name == "Blue")
    }

    @Test func followsTheRunGroupOnCourse() {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        fake.push("system:status", .object([
            "liveEvent": .object(["id": .number(8), "currentRunGroup": .object(["id": .number(16)])]),
        ]))
        #expect(m.otherGroup(of: c) == nil)
        #expect(m.otherGroup(of: a)?.name == "Red")
    }

    @Test func asksBeforeQueuingACarFromAnotherRunGroup() {
        let m = model()
        m.search = "247"
        m.addFromSearch()
        #expect(m.askingOutOfGroup == c)
        #expect(m.outbox.waiting.isEmpty)
        #expect(m.search.isEmpty)
        // Cancel: the alert clears the question and nothing goes.
        m.askingOutOfGroup = nil
        #expect(m.outbox.waiting.isEmpty)
        m.add(c)
        m.queueOutOfGroup(c)
        #expect(m.askingOutOfGroup == nil)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 3)])
        #expect(m.lastQueued == c)
    }

    @Test func aCarFromTheRunGroupOnCourseIsNotAsked() {
        let m = model()
        m.add(a)
        #expect(m.askingOutOfGroup == nil)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 1)])
    }

    @Test func aRunGroupSwitchClosesTheQuestionAndQueuesTheCar() {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        m.add(c)
        #expect(m.askingOutOfGroup == c)
        fake.push("system:status", .object([
            "liveEvent": .object(["id": .number(8), "currentRunGroup": .object(["id": .number(16)])]),
        ]))
        #expect(m.askingOutOfGroup == nil)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 3)])
    }

    @Test func aFreshLookAtTheEventClosesTheQuestion() async {
        // The page's copy says Red; RM says Blue is on course since (not the live event, so no push).
        var switched = Event.sample
        switched.currentRunGroupId = 16
        let m = CarQueuerModel(
            event: .sample, reader: FakeReader(event: switched), realtime: FakeRealtime(),
            send: { _ in throw RMError.network("offline") })
        m.setEntries([a, b, c, d])
        m.add(c)
        #expect(m.askingOutOfGroup == c)
        await m.reload()
        #expect(m.askingOutOfGroup == nil)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 3)])
    }

    @Test func aDriverMovedToTheRunGroupOnCourseClosesTheQuestion() {
        let m = model()
        m.add(c)
        var moved = c
        moved.runGroupId = 15
        m.setEntries([a, b, moved, d])
        #expect(m.askingOutOfGroup == nil)
        #expect(m.outbox.waiting.map(\.change) == [.add(participantId: 3)])
    }

    @Test func noRunGroupOnCourseClosesTheQuestionWithoutQueuing() {
        let fake = FakeRealtime()
        let m = model(realtime: fake)
        m.start()
        m.add(c)
        fake.push("system:status", .object([
            "liveEvent": .object(["id": .number(8), "currentRunGroup": .null]),
        ]))
        #expect(m.askingOutOfGroup == nil)
        #expect(m.outbox.waiting.isEmpty)
    }

    @Test func aNewRunGroupOnCourseIsLoaded() async throws {
        let fake = FakeRealtime()
        var withGreen = Event.sample
        withGreen.runGroups?.append(RunGroup(id: 17, name: "Green", color: "#388e3c"))
        withGreen.currentRunGroupId = 17
        let m = CarQueuerModel(event: .sample, reader: FakeReader(event: withGreen), realtime: fake, send: { _ in })
        m.start()
        fake.push("system:status", .object([
            "liveEvent": .object(["id": .number(8), "currentRunGroup": .object(["id": .number(17)])]),
        ]))
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.runningGroup?.name == "Green")
    }

    @Test func showsTheSessionAndRunGroupOnCourse() {
        let fake = FakeRealtime()
        var event = Event.sample
        event.currentSession = 1
        event.sessions = 2
        let m = CarQueuerModel(event: event, reader: FakeReader(event: event), realtime: fake, send: { _ in })
        m.start()
        #expect(m.runningGroup?.name == "Red")
        fake.push("system:status", .object([
            "liveEvent": .object([
                "id": .number(8), "sessions": .number(2), "currentSession": .number(2),
                "currentRunGroup": .object(["id": .number(16)]),
            ]),
        ]))
        #expect(m.event.currentSession == 2)
        #expect(m.runningGroup?.name == "Blue")
    }

    @Test func movingItemsMatchesListOnMove() {
        var x = [1, 2, 3, 4]
        x.moveItems(from: [0], to: 3)
        #expect(x == [2, 3, 1, 4])
        x = [1, 2, 3, 4]
        x.moveItems(from: [3], to: 0)
        #expect(x == [4, 1, 2, 3])
        x = [1, 2, 3, 4]
        x.moveItems(from: [1], to: 4)
        #expect(x == [1, 3, 4, 2])
    }
}

/// The line's order on screen and the number pad.
struct QueueOrderTests {
    @Test func backFirstShowsTheLineReversed() {
        #expect(QueueOrder.frontFirst.shown([1, 2, 3]) == [1, 2, 3])
        #expect(QueueOrder.backFirst.shown([1, 2, 3]) == [3, 2, 1])
        #expect(QueueOrder.backFirst.shown(QueueOrder.backFirst.shown([1, 2, 3])) == [1, 2, 3])
    }

    @Test func padKeysEditTheSearch() {
        #expect(SearchKey.digit(4).apply(to: "12") == "124")
        #expect(SearchKey.delete.apply(to: "124") == "12")
        #expect(SearchKey.delete.apply(to: "") == "")
        #expect(SearchKey.queue.apply(to: "12") == "12")
        for pad in [SearchKey.phonePad, SearchKey.widePad] {
            #expect(pad.count == 12)
            #expect(Set(pad.compactMap { if case .digit(let d) = $0 { d } else { nil } }) == Set(0...9))
        }
        #expect(Array(SearchKey.widePad.suffix(3)) == [.digit(0), .delete, .queue], "0 follows 9, then delete and Return")
        #expect(Array(SearchKey.phonePad.suffix(3)) == [.delete, .digit(0), .queue])
    }
}

/// Search and queue side by side only where both fit (iPad, iPhone Duo open in landscape).
struct CarQueuerLayoutTests {
    @Test(arguments: [
        (390.0, false),   // a phone
        (626.0, false),   // iPhone Duo open, portrait: "regular", but too narrow for both
        (699.0, false),
        (700.0, true),
        (890.0, true),    // iPhone Duo open, landscape
    ])
    func sideBySideFromStacked(width: Double, side: Bool) {
        #expect(CarQueuerLayout.sideBySide(width: width, was: false) == side)
        #expect(CarQueuerLayout.sideBySide(width: width, was: nil) == side)
    }

    @Test func staysSideBySideUntilClearlyNarrower() {
        #expect(CarQueuerLayout.sideBySide(width: 690, was: true), "a wobble while turning doesn't flip it")
        #expect(CarQueuerLayout.sideBySide(width: 680, was: true))
        #expect(!CarQueuerLayout.sideBySide(width: 679, was: true))
        #expect(!CarQueuerLayout.sideBySide(width: 669, was: true), "iPhone Duo turned back upright stacks again")
        #expect(!CarQueuerLayout.sideBySide(width: 690, was: false))
    }

    @Test("At the accessibility text sizes only a wide iPad has room for two columns")
    func sideBySideNeedsRoomForLargeText() {
        #expect(!CarQueuerLayout.sideBySide(width: 744, was: nil, largeText: true))
        #expect(CarQueuerLayout.sideBySide(width: 1376, was: nil, largeText: true))
        #expect(CarQueuerLayout.sideBySide(width: 990, was: true, largeText: true), "the same margin")
        #expect(!CarQueuerLayout.sideBySide(width: 990, was: false, largeText: true))
    }

    @Test func searchColumnTakesAboutAThird() {
        #expect(CarQueuerLayout.searchColumnWidth(for: 744) == 280)    // iPad mini, upright
        #expect(CarQueuerLayout.searchColumnWidth(for: 1000) == 350)
        #expect(CarQueuerLayout.searchColumnWidth(for: 1366) == 400)   // iPad Pro: stops at 400
    }

    /// Search rows stack the name under the number only in a narrow column, the same for the
    /// whole list.
    @Test func searchRowsStackInANarrowColumn() {
        #expect(CarQueuerLayout.stackedResults(columnWidth: 311))   // beside the queue, Duo open
        #expect(CarQueuerLayout.stackedResults(columnWidth: 280))   // beside the queue, iPad mini
        #expect(CarQueuerLayout.stackedResults(columnWidth: 375))   // iPhone SE
        #expect(!CarQueuerLayout.stackedResults(columnWidth: 393))  // iPhone held upright
        #expect(!CarQueuerLayout.stackedResults(columnWidth: 400))  // beside the queue, big iPad
        #expect(!CarQueuerLayout.stackedResults(columnWidth: 466))  // Duo closed
    }
}
