// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Which rows of a live list just changed, so they can glow for a moment: a run that finished, a
/// car someone else queued, a driver checked in at another desk. RM's web screens do the same,
/// with the same look and the same idea of what a change is.
///
/// Feed it what each row shows (`update`) every time the data changes, all the rows, not the
/// ones a search or filter leaves, so those light nothing. What arrives while the screen settles
/// (its first data and whatever follows within `settle`: a saved copy, then the snapshot, then
/// more pages) is only remembered. After that, a new row or one whose value differs lights up,
/// also what differs after a reconnect. An empty list is a fine start: the first car queued on
/// an empty line lights up.
@MainActor @Observable
final class Highlights<ID: Hashable> {
    private(set) var lit: Set<ID> = []
    @ObservationIgnored private var last: [ID: Int]?
    @ObservationIgnored private var startedAt: ContinuousClock.Instant?
    /// Each row's latest change, so an earlier one's fade-out doesn't cut a newer one short.
    @ObservationIgnored private var generation: [ID: Int] = [:]
    @ObservationIgnored private let settle: Duration

    /// How long a row stays lit before it fades.
    static var hold: Duration { .milliseconds(600) }

    init(settle: Duration = .seconds(3)) {
        self.settle = settle
    }

    /// `quiet` rows are remembered without lighting even if they're new to it, e.g. older runs
    /// read page by page.
    func update(_ now: [ID: Int], quiet: Set<ID> = []) {
        let clock = ContinuousClock()
        guard let last, let startedAt else {
            last = now
            startedAt = clock.now
            return
        }
        // Cleared for a reload: the same rows coming back aren't news.
        if now.isEmpty && !last.isEmpty { return }
        self.last = now
        guard clock.now - startedAt >= settle else { return }
        let changed = now.compactMap { id, value -> ID? in
            guard let before = last[id] else { return quiet.contains(id) ? nil : id }
            return before == value ? nil : id
        }
        guard !changed.isEmpty else { return }
        // With Reduce Motion: the same glow for the same time, without fading in and out.
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { lit.formUnion(changed) }
        for id in changed {
            let mine = (generation[id] ?? 0) + 1
            generation[id] = mine
            Task { [weak self] in
                try? await Task.sleep(for: reduceMotion ? Self.hold + .milliseconds(1400) : Self.hold)
                guard let self, self.generation[id] == mine else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 1.2)) { _ = self.lit.remove(id) }
            }
        }
    }

    /// Start again from `now`, lighting nothing, e.g. after switching from Overall to PAX, where
    /// every place changes but nothing happened.
    func restart(from now: [ID: Int]) {
        last = now
        lit = []
    }

    /// Each item's whole value as what's shown, for rows that show most of what they hold.
    func update<T: Identifiable & Hashable>(_ items: [T]) where T.ID == ID {
        update(Dictionary(items.map { ($0.id, $0.hashValue) }, uniquingKeysWith: { a, _ in a }))
    }
}

extension View {
    /// The glow behind a row of a `List` that just changed.
    func highlightedRow(_ lit: Bool) -> some View {
        listRowBackground(
            ZStack {
                Color(.secondarySystemGroupedBackground)
                Color.accentColor.opacity(lit ? 0.25 : 0)
            })
    }

    /// The glow behind a tile or a piece of text that just changed, in its own shape.
    func highlighted(_ lit: Bool, in shape: some InsettableShape = RoundedRectangle(cornerRadius: 6)) -> some View {
        background(Color.accentColor.opacity(lit ? 0.25 : 0), in: shape)
    }
}
