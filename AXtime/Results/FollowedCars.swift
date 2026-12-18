// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

/// The cars this device follows, per event: a driver in the results can be followed from their
/// sheet, and while that event's results are open the app shows a banner for each of their
/// finishes and cone changes. An event's own timing and its copy on live.axti.me share one list
/// once RM says where that copy is (entry ids are the same on both). No account and nothing sent
/// anywhere: it's a list on this device. Push notifications with the app closed come later (plan A5, native push).
@MainActor
@Observable
final class FollowedCars {
    static let shared = FollowedCars()

    /// Driver ids by event key (`EventResultsSource.followKey`).
    private(set) var byEvent: [String: [Int]]
    /// An event's key at its RM → its key on live.axti.me, where the shared list is kept.
    private var liveKeys: [String: String]
    @ObservationIgnored private let defaults: UserDefaults
    private static let storeKey = "AXtimeFollowedCars"
    /// Only the latest events are kept: a follow is for one event day.
    static let eventsKept = 20

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.storeKey).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        byEvent = saved?.byEvent ?? [:]
        order = saved?.order ?? []
        liveKeys = saved?.liveKeys ?? [:]
    }

    /// Events, oldest follow first, to drop old ones.
    @ObservationIgnored private var order: [String]

    private struct Saved: Codable {
        var byEvent: [String: [Int]]
        var order: [String]
        /// Missing in lists saved by an older version.
        var liveKeys: [String: String]?
    }

    private func listKey(_ event: String) -> String { liveKeys[event] ?? event }

    func followed(in event: String) -> Set<Int> { Set(byEvent[listKey(event)] ?? []) }

    func isFollowing(_ driver: Int, in event: String) -> Bool { byEvent[listKey(event)]?.contains(driver) == true }

    func toggle(_ driver: Int, in event: String) {
        let event = listKey(event)
        var list = byEvent[event] ?? []
        if let i = list.firstIndex(of: driver) { list.remove(at: i) } else { list.append(driver) }
        set(list, for: event)
        save()
    }

    /// The event at its RM is `live` on live.axti.me: from now on both use one list, starting
    /// with everyone followed on either.
    func share(_ local: String, with live: String) {
        guard local != live, liveKeys[local] != live else { return }
        let before = byEvent[listKey(local)] ?? []
        let there = byEvent[live] ?? []
        // Links of events whose lists are gone aren't needed: the event's screen makes it again.
        liveKeys = liveKeys.filter { byEvent[$0.value] != nil }
        liveKeys[local] = live
        // Before the shared list goes in, or this event would count twice and push out an older one.
        byEvent[local] = nil
        order.removeAll { $0 == local }
        if !before.isEmpty { set(there + before.filter { !there.contains($0) }, for: live) }
        save()
    }

    private func set(_ list: [Int], for event: String) {
        byEvent[event] = list.isEmpty ? nil : list
        order.removeAll { $0 == event }
        if !list.isEmpty { order.append(event) }
        while order.count > Self.eventsKept {
            byEvent[order.removeFirst()] = nil
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Saved(byEvent: byEvent, order: order, liveKeys: liveKeys)) {
            defaults.set(data, forKey: Self.storeKey)
        }
    }
}

/// A followed car's run that just finished, or one whose cones or penalty changed after.
struct FollowNotice: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case finished, changed }

    let id = UUID()
    let kind: Kind
    let run: ResultRun
}

/// Notices which followed cars' runs are new or changed, from one look at the runs to the next.
/// For the first seconds of watching it only remembers: that's the saved copy being replaced by
/// a fresh read, and older runs arriving, none of which happened while the person watched. A newly
/// followed car is only remembered too. A run that finished more than a few minutes before the
/// newest run is never announced as new (an older run read late). Times are compared with the
/// timing computer's own clock, never the phone's: an event laptop's clock is often off.
struct FollowWatch: Sendable {
    private struct Seen: Equatable, Sendable {
        var rawMs: Int
        var cones: Int
        var penalty: String
    }

    private var seen: [Int: Seen] = [:]
    private var watched: Set<Int>?
    private var startedAt: Date?
    /// The newest finish seen, in the timing computer's epoch ms.
    private var newest: Double = 0
    static let settle: TimeInterval = 10
    static let recent: TimeInterval = 5 * 60

    mutating func look(at runs: [ResultRun], following: Set<Int>, now: Date = Date()) -> [FollowNotice] {
        let newlyFollowed = following.subtracting(watched ?? following)
        watched = following
        let started = startedAt ?? now
        startedAt = started
        let settling = now.timeIntervalSince(started) < Self.settle
        newest = max(newest, runs.compactMap(\.finishedAt).max() ?? 0)
        var notices: [FollowNotice] = []
        for run in runs where run.isFinished && following.contains(run.participantId) {
            let state = Seen(rawMs: run.rawMs, cones: run.cones, penalty: run.penalty)
            let before = seen[run.id]
            seen[run.id] = state
            guard !settling, !newlyFollowed.contains(run.participantId) else { continue }
            if let before {
                if before != state { notices.append(FollowNotice(kind: .changed, run: run)) }
            } else if let at = run.finishedAt, (newest - at) / 1000 < Self.recent {
                notices.append(FollowNotice(kind: .finished, run: run))
            }
        }
        return notices.sorted { $0.run.runNumber < $1.run.runNumber }
    }
}

extension FollowNotice {
    /// "#42 STR · Run 3 · 48.512 +1 = 50.512 · 3rd in class", from what the results say now:
    /// the combined class place when the screen shows a multi-day event's combined results.
    func text(driver: ResultDriver?, combined: Bool = false) -> String {
        var parts: [String] = []
        if let d = driver { parts.append(["#\(d.carNumber)", d.className].filter { !$0.isEmpty }.joined(separator: " ")) }
        parts.append(kind == .changed ? "Run \(run.driverRunNumber) changed" : "Run \(run.driverRunNumber)")
        let penalty = ResultsBoard.penalty(run)
        var time = ResultsBoard.time(run.rawMs)
        if run.penalty.isEmpty, run.cones > 0 {
            time += " \(penalty) = \(ResultsBoard.time(run.totalMs))"
        } else if !penalty.isEmpty {
            time += " \(penalty)"
        }
        if !time.isEmpty { parts.append(time) }
        if let d = driver {
            let place = combined ? d.rankCombinedClass : d.rankClass
            if place > 0 { parts.append("\(ordinal(place)) in class") }
        }
        return parts.joined(separator: " · ")
    }
}

/// "1st", "2nd", in the person's language.
func ordinal(_ n: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .ordinal
    return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
}
