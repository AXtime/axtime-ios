// SPDX-License-Identifier: MPL-2.0
import Foundation

// The parts of RM's API this app reads. Field names match RM's JSON; anything RM sends that
// isn't listed here is ignored, so newer servers keep working.

struct Health: Decodable, Sendable {
    let status: String
    let version: String
}

struct Club: Decodable, Sendable, Identifiable, Hashable {
    let id: Int
    let name: String
    let shortName: String
}

struct Event: Decodable, Sendable, Identifiable, Hashable {
    let id: Int
    let clubId: Int
    let name: String
    /// YYYY-MM-DD, the event's local day.
    let date: String
    let isLive: Bool
    let conePenaltyMs: Int
}

struct WorkerRole: Decodable, Sendable, Identifiable, Hashable {
    let role: String
    let roleName: String
    var id: String { role }

    /// The roles this app has a screen for so far.
    var isSupported: Bool { role == "cone_counter" }
}

/// A driver as the public entry list shows them (no contact details).
struct Driver: Decodable, Sendable, Hashable {
    let id: Int
    let carNumber: String
    let firstName: String
    let lastName: String
    let className: String

    var name: String { "\(firstName) \(lastName)" }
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
    }
    let error: Inner
}

/// Formats milliseconds as seconds for display only: 61234 → "61.234".
func formatSeconds(_ ms: Int) -> String {
    String(format: "%d.%03d", ms / 1000, ms % 1000)
}
