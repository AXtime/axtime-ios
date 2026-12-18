// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A message from the Time Keeper or an admin to everyone at the event, or to one run group.
/// The same shape from RM's `announcements` stream and in live.axti.me's event.
struct Announcement: Codable, Sendable, Identifiable, Hashable {
    /// RM's number for it. It can name another message after RM restores a backup, so `id` adds
    /// the time it was sent.
    let number: Int
    let text: String
    /// The run group it's for, nil for everyone.
    var runGroupId: Int?
    /// That group's name and colour. RM sends them; from live they're looked up in the event.
    var runGroup: RunGroup?
    /// When it was sent, and until when it's news, in milliseconds by RM's clock.
    let at: Int
    let showUntil: Int

    /// The same at the event and on live.axti.me, so one closed in one place is closed in both.
    var id: String { "\(number):\(at)" }

    enum CodingKeys: String, CodingKey { case number = "id", text, runGroupId, runGroup, at, showUntil }
}

/// The messages this phone closed. Shared, so a message closed on a job's screen doesn't come
/// back on the Results tab.
@MainActor
@Observable
final class ClosedAnnouncements {
    static let shared = ClosedAnnouncements()
    private static let key = "AXtimeClosedAnnouncements"
    private static let most = 100

    private(set) var ids: [String]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ids = defaults.stringArray(forKey: Self.key) ?? []
    }

    func close(_ announcement: Announcement) {
        guard !ids.contains(announcement.id) else { return }
        ids = Array((ids + [announcement.id]).suffix(Self.most))
        defaults.set(ids, forKey: Self.key)
    }
}

/// An event's announcements as they arrive, from RM's stream or live.axti.me's event.
@MainActor
@Observable
final class AnnouncementFeed {
    /// Newest first, as both send them.
    private(set) var items: [Announcement] = []
    /// The newest message that came in while following, for a haptic and VoiceOver.
    private(set) var arrived: Announcement?

    /// RM's clock less this phone's, in milliseconds: an event laptop's clock can be off.
    private var clockOffset = 0
    @ObservationIgnored private var seen: Set<String>?

    /// A message older than this when it comes in (the phone was away) is shown quietly.
    static let fresh = 5 * 60_000

    /// - Parameter serverTime: RM's clock now, when the sender says it.
    func show(_ list: [Announcement], serverTime: Int? = nil, now: Date = Date()) {
        clockOffset = serverTime.map { $0 - now.milliseconds } ?? 0
        items = list
        // What was there when the screen opened isn't an arrival.
        if let seen, let newest = list.first(where: { !seen.contains($0.id) }),
           newest.at > time(now) - Self.fresh, newest.showUntil > time(now) {
            arrived = newest
        }
        seen = Set(list.map(\.id))
    }

    /// What's shown is a saved copy: the first list from the server is what was already there.
    func startOver() { seen = nil }

    /// A message of RM's `announcements` stream, which is always the whole list.
    func receive(_ message: JSONValue) {
        guard case .array(let list)? = message["items"] else { return }
        show(list.compactMap { try? $0.decode(Announcement.self) }, serverTime: message["serverTime"]?.intValue)
    }

    /// Those to show as news: not past their time, not closed here.
    func news(at date: Date, closed: [String]) -> [Announcement] {
        items.filter { $0.showUntil > time(date) && !closed.contains($0.id) }
    }

    /// Those worth listing: from the last day. An old event's are no use to anyone.
    func recent(at date: Date) -> [Announcement] {
        items.filter { $0.at > time(date) - 24 * 3_600_000 }
    }

    /// When a message was sent, by this phone's clock.
    func sent(_ announcement: Announcement) -> Date {
        Date(timeIntervalSince1970: Double(announcement.at - clockOffset) / 1000)
    }

    /// RM's clock at a moment of this phone's.
    private func time(_ date: Date) -> Int { date.milliseconds + clockOffset }
}

private extension Date {
    var milliseconds: Int { Int(timeIntervalSince1970 * 1000) }
}
