// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Which end of the line the Car Queuer shows at the top. Some queuers stand at the grid's exit
/// and watch the front; others stand where cars join and watch the back. Kept per device.
enum QueueOrder: String, CaseIterable, Sendable {
    /// Next up at the top, the last car to join at the bottom (as RM keeps it).
    case frontFirst
    /// The last car to join at the top, next up at the bottom, just above the cars on course.
    case backFirst

    /// The line as shown. Applying it twice gives the line back, so it also turns a shown
    /// order into RM's.
    func shown<T>(_ line: [T]) -> [T] {
        self == .frontFirst ? line : line.reversed()
    }

    var menuTitle: String {
        switch self {
        case .frontFirst: "Front of the line"
        case .backFirst: "Back of the line"
        }
    }

    /// Short, for the In line header.
    var headerTitle: String {
        switch self {
        case .frontFirst: "Front on top"
        case .backFirst: "Back on top"
        }
    }
}

/// A key on the Car Queuer's number pad. Car numbers are mostly digits, so a pad on the screen
/// is quicker than the keyboard; the search box still takes names and letters, and its own
/// button clears it.
enum SearchKey: Hashable, Sendable {
    case digit(Int)
    case delete
    /// Return: queues the car when the number matches one driver.
    case queue

    /// Phone order for three across: 1 2 3 / 4 5 6 / 7 8 9 / delete 0 queue.
    static let phonePad: [SearchKey] = (1...9).map(SearchKey.digit) + [.delete, .digit(0), .queue]
    /// Two rows of six, digits in order: 1-6 / 7 8 9 0 delete queue.
    static let widePad: [SearchKey] = (1...9).map(SearchKey.digit) + [.digit(0), .delete, .queue]

    /// The search after a digit or delete (`queue` leaves it as it is).
    func apply(to text: String) -> String {
        switch self {
        case .digit(let d): text + String(d)
        case .delete: String(text.dropLast())
        case .queue: text
        }
    }
}
