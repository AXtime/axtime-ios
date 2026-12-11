// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Changes waiting to reach the server. A volunteer out on course or at the grid loses Wi-Fi all
/// the time, so every change goes in here first and is sent in the order it was made. A network
/// failure leaves it waiting (shown as "waiting" on screen) and it's tried again; a refusal from
/// the server (the run was deleted, no permission, the queue changed) drops it and says why.
///
/// Each screen has its own kind of change (`ConeChange`, `QueueWrite`, `TechWrite`) and says how
/// to send one.
@MainActor
@Observable
final class Outbox<Item: Identifiable & Equatable & Sendable> {
    private(set) var waiting: [Item] = []
    /// The last change the server refused, for a message on screen.
    var lastRefusal: String?
    /// True while the oldest change keeps failing to send.
    private(set) var isStalled = false

    @ObservationIgnored private let send: @Sendable (Item) async throws -> Void
    @ObservationIgnored private var flushing = false

    init(send: @escaping @Sendable (Item) async throws -> Void) {
        self.send = send
    }

    func add(_ item: Item) {
        waiting.append(item)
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
                try await send(next)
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
}
