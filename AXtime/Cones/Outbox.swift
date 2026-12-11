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

/// Taps waiting to reach the server. A cone counter out on course loses Wi-Fi all the time, so
/// every change goes in here first and is sent in the order it was made. A network failure
/// leaves it waiting (shown as "waiting" on the car) and it's tried again; a refusal from the
/// server (the run was deleted, no permission) drops it and says why.
@MainActor
@Observable
final class Outbox {
    private(set) var waiting: [ConeChange] = []
    /// The last change the server refused, for a message on screen.
    var lastRefusal: String?
    /// True while the oldest change keeps failing to send.
    private(set) var isStalled = false

    @ObservationIgnored private let sender: ConeSender
    @ObservationIgnored private var flushing = false

    init(sender: ConeSender) {
        self.sender = sender
    }

    func add(_ change: ConeChange) {
        waiting.append(change)
        Task { await flush() }
    }

    /// Sends waiting changes, oldest first, until one can't get through. Safe to call any
    /// time (on reconnect, on a timer); only one flush runs at once.
    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while let next = waiting.first {
            do {
                try await sender.send(next)
                isStalled = false
                waiting.removeFirst()
            } catch let error as RMError where !error.isTransient {
                lastRefusal = error.localizedDescription
                waiting.removeFirst()
            } catch {
                isStalled = true
                return
            }
        }
    }

    func waiting(for runId: Int) -> [ConeChange] {
        waiting.filter { $0.runId == runId }
    }
}
