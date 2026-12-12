// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Changes waiting to reach the server. A volunteer out on course or at the grid loses Wi-Fi all
/// the time, so every change goes in here first and is sent in the order it was made. A network
/// failure leaves it waiting (shown as "waiting" on screen) and it's tried again; a refusal from
/// the server (the run was deleted, no permission, the queue changed) drops it and says why.
///
/// Each screen has its own kind of change (`ConeChange`, `QueueWrite`, `TechWrite`) and says how
/// to send one.
///
/// A change the server took stays on screen (`pending`) until the screen's stream shows it.
/// RM publishes a change before it answers the request, so the stream usually wins; when the
/// answer arrives first, dropping the change at once would show the old state for a moment (a
/// queued car looking unqueued, so it could be queued twice). The screen calls `streamUpdated()`
/// on every message of the stream its changes come back on.
@MainActor
@Observable
final class Outbox<Item: Identifiable & Equatable & Sendable> {
    private(set) var waiting: [Item] = []
    /// Changes the server took before the stream showed them, oldest first.
    var sent: [Item] { sentEntries.map(\.item) }
    /// What the screen lays over the server's data: taken but not yet seen, then waiting.
    var pending: [Item] { sent + waiting }
    /// The last change the server refused, for a message on screen.
    var lastRefusal: String?
    /// True while the oldest change keeps failing to send.
    private(set) var isStalled = false
    /// RM said the sign-in ended; changes wait until the volunteer signs in with the PIN again.
    private(set) var needsSignIn = false

    @ObservationIgnored private let send: @Sendable (Item) async throws -> Void
    @ObservationIgnored private var flushing = false
    private var sentEntries: [(item: Item, at: Date)] = []
    @ObservationIgnored private var streamMessages = 0
    @ObservationIgnored private let now: () -> Date
    /// Called whenever `waiting` changes, so a screen can keep its unsent changes on disk.
    @ObservationIgnored var onWaitingChange: (() -> Void)?
    /// How long a taken change stays on screen if the stream never shows it (a change that
    /// altered nothing, or a dropped socket that will resync anyway).
    static var sentLifetime: TimeInterval { 3 }

    init(now: @escaping () -> Date = Date.init, send: @escaping @Sendable (Item) async throws -> Void) {
        self.now = now
        self.send = send
    }

    /// The stream brought news: anything taken before now is in the server's data.
    func streamUpdated() {
        streamMessages += 1
        if !sentEntries.isEmpty { sentEntries.removeAll() }
    }

    func add(_ item: Item) {
        waiting.append(item)
        onWaitingChange?()
        Task { await flush() }
    }

    /// Puts back changes saved on the device before the app was closed. They go first, in the
    /// order they were made, and are sent on the next flush.
    func restore(_ items: [Item]) {
        guard !items.isEmpty else { return }
        waiting.insert(contentsOf: items.filter { item in !waiting.contains { $0.id == item.id } }, at: 0)
    }

    /// Sends waiting changes, oldest first, until one can't get through. Safe to call any
    /// time (on reconnect, on a timer); only one flush runs at once.
    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        let cutoff = now().addingTimeInterval(-Self.sentLifetime)
        if sentEntries.contains(where: { $0.at < cutoff }) { sentEntries.removeAll { $0.at < cutoff } }
        while let next = waiting.first {
            let heard = streamMessages
            do {
                try await send(next)
                isStalled = false
                needsSignIn = false
                waiting.removeFirst()
                onWaitingChange?()
                // No stream message while it was on its way: the stream hasn't shown it yet.
                if streamMessages == heard { sentEntries.append((next, now())) }
            } catch let error as RMError where error.needsSignIn {
                // The sign-in ended (often after a long time offline): keep every change until
                // the volunteer signs in again, rather than lose results made out of range.
                isStalled = true
                needsSignIn = true
                return
            } catch let error as RMError where !error.isTransient {
                lastRefusal = error.localizedDescription
                waiting.removeFirst()
                onWaitingChange?()
            } catch {
                isStalled = true
                return
            }
        }
    }
}
