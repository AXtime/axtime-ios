// SPDX-License-Identifier: MPL-2.0
import Foundation

/// One change a cone counter made to one run.
struct ConeChange: Equatable, Sendable, Identifiable {
    /// The body of `PUT /runs/:id/cones`.
    enum Body: Equatable, Sendable, Encodable {
        /// Basic counting: one cone on (+1) or off (−1).
        case delta(Int)
        /// Sets the count at a station and the run's penalty. Used for DNF and off course, with
        /// station 0 and the cones already there, so only the penalty changes.
        case station(station: Int, cones: Int, penalty: Penalty)

        private enum Keys: String, CodingKey { case delta, station, cones, penalty }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            switch self {
            case .delta(let d):
                try c.encode(d, forKey: .delta)
            case .station(let s, let cones, let penalty):
                try c.encode(s, forKey: .station)
                try c.encode(cones, forKey: .cones)
                try c.encode(penalty, forKey: .penalty)
            }
        }
    }

    let id: UUID
    let runId: Int
    let body: Body

    init(id: UUID = UUID(), runId: Int, body: Body) {
        self.id = id
        self.runId = runId
        self.body = body
    }
}

/// Sends a change to the server. `RMClient` does it for real; tests use a fake.
protocol ConeSender: Sendable {
    func send(_ change: ConeChange) async throws
}

extension RMClient: ConeSender {
    func send(_ change: ConeChange) async throws {
        try await setCones(runId: change.runId, change: change.body)
    }
}

extension Outbox where Item == ConeChange {
    convenience init(sender: ConeSender) {
        self.init(send: { try await sender.send($0) })
    }

    func waiting(for runId: Int) -> [ConeChange] {
        waiting.filter { $0.runId == runId }
    }

    /// Taken-but-not-yet-seen and waiting changes to one run, oldest first.
    func pending(for runId: Int) -> [ConeChange] {
        pending.filter { $0.runId == runId }
    }
}
