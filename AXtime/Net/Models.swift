// SPDX-License-Identifier: MPL-2.0
import Foundation

// The parts of RM's API this app reads. Field names match RM's JSON; anything RM sends that
// isn't listed here is ignored, so newer servers keep working.

struct Health: Decodable, Sendable {
    let status: String
    let version: String
}

/// `GET /connect`: what this RM supports. `capabilities` only grows, so a missing name means an
/// older RM: hide that feature.
struct ConnectInfo: Decodable, Sendable {
    var capabilities: [String]?
}

struct Club: Decodable, Sendable, Identifiable, Hashable {
    let id: Int
    let name: String
    let shortName: String
    /// The club uses photos (RMs with `car-photos`).
    var photosEnabled: Bool?
}

struct Event: Codable, Sendable, Identifiable, Hashable {
    let id: Int
    let clubId: Int
    let name: String
    /// YYYY-MM-DD, the event's local day.
    let date: String
    let isLive: Bool
    let conePenaltyMs: Int
    /// The run group on course now, and the event's groups (both from newer RMs; may be absent).
    var currentRunGroupId: Int?
    var runGroups: [RunGroup]?
    var seasonId: Int?

    func runGroup(_ id: Int?) -> RunGroup? {
        guard let id else { return nil }
        return runGroups?.first { $0.id == id }
    }
}

struct RunGroup: Codable, Sendable, Identifiable, Hashable {
    let id: Int
    let name: String
    /// CSS hex colour, e.g. "#d32f2f".
    let color: String
}

struct WorkerRole: Decodable, Sendable, Identifiable, Hashable {
    let role: String
    let roleName: String
    var id: String { role }

    /// The roles this app has a screen for so far.
    var isSupported: Bool { Self.supported.contains(role) }

    static let supported: Set<String> = [
        "cone_counter", "car_queuer", "tech_inspector", "registrar", "worker_checkin",
    ]
}

/// A driver as the public entry list shows them (no contact details).
struct Driver: Decodable, Sendable, Hashable {
    let id: Int
    let carNumber: String
    let firstName: String
    let lastName: String
    let className: String
    var runGroupId: Int?

    var name: String { "\(firstName) \(lastName)" }
}

/// An entry in the event, from `GET /events/:id/participants` or the `reg` stream. Everyone
/// gets the public fields; the tech fields only come to roles that may see the full list (Tech
/// Inspector), so they're optional.
struct Entry: Codable, Sendable, Identifiable, Hashable {
    let id: Int
    let firstName: String
    let lastName: String
    let carNumber: String
    let className: String
    var runGroupId: Int?
    var carYear: Int?
    var carMake: String?
    var carModel: String?
    var carColor: String?
    /// An "UNKNOWN DRIVER" stand-in for a car queued before anyone found it.
    var isPlaceholder: Bool?
    var checkedIn: Bool?
    var paid: Bool?
    var teched: Bool?
    var techNote: String?
    /// The code on the car label, `AXT-<event>-<entry>-<check>` (RMs with `entry-codes`).
    var entryCode: String?
    /// The car's photo, when there is one this role may see (RMs with `car-photos`).
    var vehiclePhotoId: Int?

    var name: String { "\(firstName) \(lastName)" }

    /// "2019 Mazda Miata, red": what tech and the grid look at.
    var car: String {
        let model = [carYear.map(String.init), carMake, carModel]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " ")
        return [model, carColor ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A photo as RM describes it.
struct Photo: Decodable, Sendable, Identifiable, Hashable {
    let id: Int
}

/// A class of the event's season, for the class pickers.
struct SeasonClass: Decodable, Sendable, Identifiable, Hashable {
    let id: Int
    let name: String
    var description: String?
}

/// Where a queued car is: the front of the queue is on course (as many as the `chrono` stream
/// says have started), then the next one to start, then the rest of the line.
enum QueueSpot: Equatable, Sendable {
    case onCourse, next, inLine

    static func of(index: Int, onCourse: Int) -> QueueSpot {
        index < onCourse ? .onCourse : index == onCourse ? .next : .inLine
    }

    var label: String {
        switch self {
        case .onCourse: "On course"
        case .next: "Next up"
        case .inLine: "In line"
        }
    }
}

/// RM's run penalty: empty, DNF, off course or rerun.
enum Penalty: String, Codable, Sendable, CaseIterable {
    case none = ""
    case dnf
    case off
    case rerun

    var label: String {
        switch self {
        case .none: ""
        case .dnf: "DNF"
        case .off: "Off course"
        case .rerun: "Rerun"
        }
    }
}

struct ConeHit: Codable, Sendable, Hashable {
    let station: Int
    let cones: Int
}

/// A run from the `runs` or `queue` stream. Queue items also carry their driver.
struct Run: Decodable, Sendable, Identifiable, Hashable {
    let id: Int
    let participantId: Int
    let runNumber: Int
    /// "Q" queued (or on course), "F" finished.
    let status: String
    let rawMs: Int
    let cones: Int
    let coneHits: [ConeHit]
    let penalty: Penalty
    let finishedAt: Double?
    let driver: Driver?

    var isFinished: Bool { status == "F" }
    /// Cones RM has at station 0, where basic +1/−1 counting puts them.
    var stationZeroCones: Int { coneHits.first { $0.station == 0 }?.cones ?? 0 }
}

/// The error body RM sends: `{ error: { code, message } }`.
struct APIErrorBody: Decodable, Sendable {
    struct Inner: Decodable, Sendable {
        let code: String
        let message: String
        /// Which field is wrong and why, on validation and conflict errors.
        var fields: [String: String]?

        /// The field messages when there are any ("Already used by …"), as they say more than
        /// the general "Please check the highlighted fields".
        var bestMessage: String {
            guard let fields, !fields.isEmpty else { return message }
            return fields.keys.sorted().compactMap { fields[$0] }.joined(separator: " ")
        }
    }
    let error: Inner
}

/// Formats milliseconds as seconds for display only: 61234 → "61.234".
func formatSeconds(_ ms: Int) -> String {
    String(format: "%d.%03d", ms / 1000, ms % 1000)
}
