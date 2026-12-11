// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

@MainActor
struct ConeCounterTests {
    /// Queued cars used to all say "Not finished"; now they say where they are.
    @Test func queuedCarsShowWhereTheyAre() {
        let fake = FakeRealtime()
        let m = ConeCounterModel(
            event: .sample, client: RMClient(baseURL: URL(string: "http://127.0.0.1:9")!),
            realtime: fake, sender: FakeSender())
        m.start()
        let a = entry(1, "24", "Kerry", "Marlowe"), b = entry(2, "7", "Sam", "Ortiz"), c = entry(3, "12", "Lee", "Park")
        fake.push("queue:init", .object([
            "eventId": .number(8), "seq": .number(1),
            "items": .array([queued(10, a, runNumber: 1), queued(11, b, runNumber: 2), queued(12, c, runNumber: 3)]),
        ]))
        // Before the chrono stream is heard: the first three cars, no place yet.
        #expect(m.tiles.count == 3)
        #expect(m.spot(of: m.queue[0]) == nil)

        fake.push("chrono:state", .object([
            "eventId": .number(8), "seq": .number(1), "onCourse": .array([.object(["at": .number(1)])]),
        ]))
        #expect(m.spot(of: m.queue[0]) == .onCourse)
        #expect(m.spot(of: m.queue[1]) == .next)
        #expect(m.tiles.map(\.id) == [11, 10], "the car on course and the next one up")
        m.stop()
    }
}
