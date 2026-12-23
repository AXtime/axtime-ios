// SPDX-License-Identifier: MPL-2.0
import Testing
@testable import AXtime

/// What glows when a live list changes.
@MainActor
struct HighlightsTests {
    @Test func firstLookLightsNothing() {
        let lights = Highlights<Int>()
        lights.update([1: 10, 2: 20])
        #expect(lights.lit.isEmpty)
    }

    @Test func changedAndNewRowsLight() {
        let lights = Highlights<Int>()
        lights.update([1: 10, 2: 20])
        lights.update([1: 10, 2: 21, 3: 30])
        #expect(lights.lit == [2, 3])
    }

    @Test func loadingFirstIsNoStartingPoint() {
        let lights = Highlights<Int>()
        lights.update([:])
        lights.update([1: 10])
        #expect(lights.lit.isEmpty, "the first data after an empty list is only remembered")
        // Cleared for a reload, then the same again: nothing happened.
        lights.update([:])
        lights.update([1: 10])
        #expect(lights.lit.isEmpty)
    }

    @Test func resetStartsAgain() {
        let lights = Highlights<Int>()
        lights.update([1: 1, 2: 2])
        lights.reset()
        lights.update([1: 2, 2: 1])
        #expect(lights.lit.isEmpty, "another list's places, not a change")
    }

    @Test func fadesAfterAMoment() async throws {
        let lights = Highlights<Int>()
        lights.update([1: 10])
        lights.update([1: 11])
        #expect(lights.lit == [1])
        try await Task.sleep(for: .seconds(2.5))
        #expect(lights.lit.isEmpty)
    }
}
