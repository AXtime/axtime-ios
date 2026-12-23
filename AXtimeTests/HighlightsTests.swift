// SPDX-License-Identifier: MPL-2.0
import Testing
@testable import AXtime

/// What glows when a live list changes.
@MainActor
struct HighlightsTests {
    @Test func firstLookLightsNothing() {
        let lights = Highlights<Int>(settle: .zero)
        lights.update([1: 10, 2: 20])
        #expect(lights.lit.isEmpty)
    }

    @Test func changedAndNewRowsLight() {
        let lights = Highlights<Int>(settle: .zero)
        lights.update([1: 10, 2: 20])
        lights.update([1: 10, 2: 21, 3: 30])
        #expect(lights.lit == [2, 3])
    }

    @Test func whatArrivesWhileSettlingIsRemembered() {
        let lights = Highlights<Int>()
        lights.update([:])
        lights.update([1: 10])
        lights.update([1: 10, 2: 20])
        #expect(lights.lit.isEmpty, "the snapshot and more pages right after opening")
    }

    @Test func anEmptyListIsAStart() {
        let lights = Highlights<Int>(settle: .zero)
        lights.update([:])
        lights.update([1: 10])
        #expect(lights.lit == [1], "the first car on an empty line")
    }

    @Test func clearedForAReloadIsNotNews() {
        let lights = Highlights<Int>(settle: .zero)
        lights.update([1: 10])
        lights.update([:])
        lights.update([1: 10])
        #expect(lights.lit.isEmpty)
    }

    @Test func quietRowsAreOnlyRemembered() {
        let lights = Highlights<Int>(settle: .zero)
        lights.update([1: 10])
        lights.update([1: 10, 2: 20, 3: 30], quiet: [2])
        #expect(lights.lit == [3])
    }

    @Test func restartLightsNothing() {
        let lights = Highlights<Int>(settle: .zero)
        lights.update([1: 1, 2: 2])
        lights.restart(from: [1: 2, 2: 1])
        #expect(lights.lit.isEmpty, "another list's places, not a change")
        lights.update([1: 3, 2: 1])
        #expect(lights.lit == [1], "and changes after it light")
    }

    @Test func fadesAfterAMoment() async throws {
        let lights = Highlights<Int>(settle: .zero)
        lights.update([1: 10])
        lights.update([1: 11])
        #expect(lights.lit == [1])
        try await Task.sleep(for: .seconds(2.5))
        #expect(lights.lit.isEmpty)
    }
}
