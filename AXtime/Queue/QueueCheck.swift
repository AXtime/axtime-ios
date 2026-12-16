// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Who an event lets the Car Queuer queue (RM's Event setup, **Who can be queued**; RMs with the
/// `queue-check` capability send it as the event's `queueCheck`). RM refuses the rest itself, so
/// this only lets the screen say so before a tap. Older RMs send nothing, which is `off`.
enum QueueCheck: String, Sendable {
    /// Anyone, unknown cars too.
    case off
    /// Registered drivers only.
    case registered
    /// Registered and checked in.
    case checkedIn = "checked_in"
    /// Checked in and passed tech.
    case teched

    init(_ raw: String?) { self = raw.flatMap(QueueCheck.init(rawValue:)) ?? .off }

    /// Why this driver would be refused, or nil when they can be queued. Says nothing when the
    /// entry list doesn't carry check-in (an RM without the check): RM decides on the tap.
    func block(for entry: Entry) -> QueueBlock? {
        switch self {
        case .off, .registered:
            // Every entry in the list is registered; only an "unknown car" isn't.
            return nil
        case .checkedIn, .teched:
            guard let checkedIn = entry.checkedIn else { return nil }
            if !checkedIn {
                return QueueBlock(
                    tag: "Not checked in",
                    message: "Car \(entry.carNumber) isn’t checked in yet. Send the driver to check-in.")
            }
            if self == .teched, entry.teched == false {
                return QueueBlock(
                    tag: "No tech",
                    message: "Car \(entry.carNumber) hasn’t passed tech yet. Send it to tech.")
            }
            return nil
        }
    }
}

/// A driver the event's queue check refuses: a short tag for their card and what to tell them.
struct QueueBlock: Equatable, Sendable {
    let tag: String
    let message: String
}
