// SPDX-License-Identifier: MPL-2.0
import Foundation

/// One change the Car Queuer made to the queue, waiting in the outbox until RM has it.
struct QueueWrite: Identifiable, Equatable, Sendable {
    enum Change: Equatable, Sendable {
        /// Put a driver at the back of the queue; `overrideCheck` past the event's queue check.
        case add(participantId: Int, overrideCheck: Bool = false)
        /// Take a queued run out.
        case remove(runId: Int)
        /// The queue's new order, and the order this screen saw when the car was moved.
        case reorder(runIds: [Int], from: [Int])
    }

    let id: UUID
    let eventId: Int
    let change: Change

    init(id: UUID = UUID(), eventId: Int, change: Change) {
        self.id = id
        self.eventId = eventId
        self.change = change
    }
}

extension RMClient {
    func send(_ write: QueueWrite) async throws {
        switch write.change {
        case .add(let participantId, let overrideCheck):
            try await queueAdd(eventId: write.eventId, participantId: participantId, overrideCheck: overrideCheck)
        case .remove(let runId):
            try await queueRemove(runId: runId)
        case .reorder(let runIds, let from):
            try await queueOrder(eventId: write.eventId, runIds: runIds, from: from)
        }
    }
}
