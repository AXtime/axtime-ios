// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Keeps a stream's messages in order. RM numbers every message of a stream (`seq`, per event
/// and stream); a missed number means the client's copy is stale and it must ask for a fresh
/// snapshot (`<stream>:init`) instead of applying later changes on top.
struct SeqTracker: Equatable, Sendable {
    enum Verdict: Equatable { case apply, duplicate, gap, waitingForInit }

    private(set) var last: Int?

    mutating func reset(to seq: Int) { last = seq }
    mutating func forget() { last = nil }

    mutating func check(_ seq: Int) -> Verdict {
        guard let last else { return .waitingForInit }
        if seq <= last { return .duplicate }
        if seq == last + 1 {
            self.last = seq
            return .apply
        }
        return .gap
    }
}

/// One joined stream of one event (`runs`, `queue`, …): joins on every (re)connect with the
/// last `seq` it saw, applies the snapshot and changes in order, and rejoins for a fresh
/// snapshot when it notices a gap.
@MainActor
final class StreamSubscription {
    enum Failure: Equatable { case refused(String), closed(String) }

    let eventId: Int
    let stream: String
    private let client: RealtimeClient
    private var tracker = SeqTracker()
    private let initEvent: String
    private let onInit: (JSONValue) -> Void
    private let onChange: (String, JSONValue) -> Void
    var onFailure: ((Failure) -> Void)?

    /// - Parameters:
    ///   - initEvent: the snapshot message, e.g. `runs:init`.
    ///   - changeEvents: every other message of the stream. All of them must be listed, even
    ///     ones the screen ignores, or their numbers look like gaps.
    init(
        client: RealtimeClient, eventId: Int, stream: String, initEvent: String,
        changeEvents: [String], onInit: @escaping (JSONValue) -> Void,
        onChange: @escaping (String, JSONValue) -> Void
    ) {
        self.client = client
        self.eventId = eventId
        self.stream = stream
        self.initEvent = initEvent
        self.onInit = onInit
        self.onChange = onChange

        client.on(initEvent) { [weak self] message in self?.receiveInit(message) }
        for name in changeEvents {
            client.on(name) { [weak self] message in self?.receive(name, message) }
        }
    }

    /// Asks to join. Call on every connect; RM forgets rooms when a socket drops.
    func join(fresh: Bool = false) {
        if fresh { tracker.forget() }
        var request: [String: JSONValue] = ["eventId": .number(Double(eventId)), "stream": .string(stream)]
        if let last = tracker.last { request["seq"] = .number(Double(last)) }
        Task {
            guard let ack = try? await client.request("stream:join", .object(request)) else { return }
            if ack["ok"]?.boolValue == true {
                // Up to date: nothing follows, carry on from the server's number.
                if ack["upToDate"]?.boolValue == true, let seq = ack["seq"]?.intValue {
                    tracker.reset(to: seq)
                }
            } else {
                onFailure?(.refused(ack["error"]?.stringValue ?? "unknown"))
            }
        }
    }

    func handleClosed(_ message: JSONValue) {
        guard message["eventId"]?.intValue == eventId, message["stream"]?.stringValue == stream else {
            return
        }
        tracker.forget()
        onFailure?(.closed(message["error"]?.stringValue ?? "closed"))
    }

    private func receiveInit(_ message: JSONValue) {
        guard message["eventId"]?.intValue == eventId, let seq = message["seq"]?.intValue else { return }
        tracker.reset(to: seq)
        onInit(message)
    }

    private func receive(_ name: String, _ message: JSONValue) {
        guard message["eventId"]?.intValue == eventId, let seq = message["seq"]?.intValue else { return }
        switch tracker.check(seq) {
        case .apply: onChange(name, message)
        case .duplicate, .waitingForInit: break
        case .gap: join(fresh: true)
        }
    }
}
