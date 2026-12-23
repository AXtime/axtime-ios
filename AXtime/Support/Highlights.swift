// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Which rows of a live list just changed, so they can glow for a moment: a run that finished, a
/// car someone else queued, a driver checked in at another desk. RM's web screens do the same,
/// with the same look and the same idea of what a change is.
///
/// Feed it what each row shows (`update`) every time the data changes. The first data it sees is
/// only remembered, so opening a screen, scrolling and a snapshot that changed nothing light
/// nothing. After that, a new row or one whose value differs lights up, also what differs after
/// a reconnect. Feed it all the rows, not the ones a search or filter leaves, so those light nothing.
@MainActor @Observable
final class Highlights<ID: Hashable> {
    private(set) var lit: Set<ID> = []
    @ObservationIgnored private var last: [ID: Int]?
    /// Each row's latest change, so an earlier one's fade-out doesn't cut a newer one short.
    @ObservationIgnored private var generation: [ID: Int] = [:]

    /// How long a row stays lit before it fades.
    static var hold: Duration { .milliseconds(600) }

    func update(_ now: [ID: Int]) {
        // An empty list (still loading, or cleared for a reload) is no starting point: everything
        // after it would look new.
        guard !now.isEmpty else { return }
        defer { last = now }
        guard let last else { return }
        let changed = now.compactMap { id, value in last[id] == value ? nil : id }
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

    /// Start again from what's shown next, e.g. after switching from Overall to PAX, where every
    /// place changes but nothing happened.
    func reset() {
        last = nil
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
