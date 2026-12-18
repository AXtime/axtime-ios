// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

/// Where an event's results screen gets them. Both sources hand the screen the same things (RM's
/// drivers, runs and top times), so one screen shows either:
/// - `LiveEventModel`: published results from live.axti.me, for anyone anywhere.
/// - `LocalEventModel`: the event's own RM on the club's Wi-Fi, with no internet.
@MainActor
protocol EventResultsSource: AnyObject, Observable {
    var status: ResultsLoadStatus { get }
    var event: LiveEventInfo { get }
    var drivers: [ResultDriver] { get }
    var runs: [ResultRun] { get }
    var stats: EventStats? { get }
    /// When the shown results were received, if the source couldn't be reached since.
    var offlineSince: Date? { get }
    /// Following the source's changes right now.
    var isLive: Bool { get }
    /// The event's photos (empty where the source has none).
    var photos: [LivePhoto] { get }
    /// Day 2 or later of a multi-day event: earlier days' drivers who didn't come back (live
    /// works them out; empty elsewhere).
    var notBack: [ResultDriver] { get }
    /// Names this event for the cars followed in it (`FollowedCars`).
    var followKey: String { get }
    /// Counts each time the source starts following its server again (a join, a fresh snapshot):
    /// what changed before that isn't news for a followed car.
    var liveSessions: Int { get }
    /// Where the event is, which says when its day starts and ends.
    var timeZone: TimeZone { get }
    /// What the event announced.
    var announcements: AnnouncementFeed { get }

    func reload() async
    /// A screen showing this event appeared or went away.
    func attach()
    func detach()
}

/// How far an event's results have loaded.
enum ResultsLoadStatus: Equatable, Sendable {
    case loading
    /// Showing results; `offlineSince` says when they're a saved copy.
    case ready
    /// The event is gone (taken off live, or deleted in RM).
    case gone
    /// Nothing to show: no saved copy and the source can't be reached.
    case failed(String)
}

extension EventResultsSource {
    /// At the event, the phone is where the event is.
    var timeZone: TimeZone { .current }

    /// The day whose combined results the drivers carry (2 or more), 0 when there are none.
    var combinedDay: Int {
        let carried = ResultsBoard.combinedDay(drivers)
        // Live says which day this is; with nobody entered yet (early on day 2) the earlier
        // days' drivers still make a combined board. Drivers without combined results (an RM
        // that hasn't linked the days) keep the day's own board.
        if let multiDay = event.multiDay, multiDay.hasCombined, carried > 0 || drivers.isEmpty {
            return multiDay.dayNumber
        }
        return carried
    }

    /// The run group on course, while following the event on its day (the club's day, wherever the
    /// phone is).
    func runGroupOnCourse(now: Date = Date()) -> LiveRunGroup? {
        let today = now.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
        return isLive && event.date == today ? runGroup(event.currentRunGroupId) : nil
    }

    func driver(_ id: Int?) -> ResultDriver? {
        guard let id else { return nil }
        return drivers.first { $0.id == id }
    }

    func runGroup(_ id: Int?) -> LiveRunGroup? {
        guard let id else { return nil }
        return event.runGroups.first { $0.id == id }
    }
}
