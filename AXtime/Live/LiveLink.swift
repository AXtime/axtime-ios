// SPDX-License-Identifier: MPL-2.0
import Foundation

/// The live part every event-day screen shares: the socket, the streams it joins, and a timer
/// that retries changes waiting in the screen's outbox. It rejoins every stream when the socket
/// comes back, and turns a refused or closed stream into a short message for the screen.
@MainActor
final class LiveLink {
    let realtime: RealtimeClient
    /// Called with a message when a stream stops, and with nil once the socket is back.
    var onProblem: ((String?) -> Void)?
    /// Called on every (re)connect and every few seconds: send what's waiting.
    var onRetry: (() async -> Void)?

    /// The event's announcements, for the screen to show (`.announcements(_:)`). Empty unless
    /// `announcementsOf` is set.
    let announcements = AnnouncementFeed()
    /// Set before `start()` to follow this event's announcements, on an RM that has them.
    var announcementsOf: Int?

    private var subscriptions: [StreamSubscription] = []
    private var retryTimer: Task<Void, Never>?

    init(realtime: RealtimeClient) {
        self.realtime = realtime
    }

    var isLive: Bool { realtime.state == .connected }

    /// Joins `stream` of the event and hands its snapshot and changes to the screen.
    /// - Parameter changeEvents: every other message of the stream, even ones the screen ignores
    ///   (see `StreamSubscription`).
    func join(
        eventId: Int, stream: String, initEvent: String, changeEvents: [String] = [],
        onInit: @escaping (JSONValue) -> Void,
        onChange: @escaping (String, JSONValue) -> Void = { _, _ in }
    ) {
        let s = StreamSubscription(
            client: realtime, eventId: eventId, stream: stream, initEvent: initEvent,
            changeEvents: changeEvents, onInit: onInit, onChange: onChange)
        s.onFailure = { [weak self] failure in
            switch failure {
            case .refused(let code), .closed(let code):
                self?.onProblem?(Self.message(for: code))
            }
        }
        subscriptions.append(s)
        if realtime.state == .connected { s.join() }
    }

    /// Asks for a fresh snapshot of `stream`, when a change couldn't be applied.
    func resync(stream: String) {
        guard realtime.state == .connected else { return }
        subscriptions.filter { $0.stream == stream }.forEach { $0.join(fresh: true) }
    }

    func start() {
        realtime.on("stream:closed") { [weak self] m in
            self?.subscriptions.forEach { $0.handleClosed(m) }
        }
        realtime.onConnect = { [weak self] in
            guard let self else { return }
            self.onProblem?(nil)
            self.subscriptions.forEach { $0.join() }
            Task { await self.onRetry?() }
        }
        if let id = announcementsOf {
            join(
                eventId: id, stream: "announcements", initEvent: "announcements:init",
                changeEvents: ["announcements:update"],
                onInit: { [weak self] m in self?.announcements.receive(m) },
                onChange: { [weak self] _, m in self?.announcements.receive(m) })
        }
        realtime.connect()
        // Changes that couldn't get through are tried again every few seconds.
        retryTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await self?.onRetry?()
            }
        }
    }

    func stop() {
        retryTimer?.cancel()
        realtime.disconnect()
        subscriptions = []
    }

    static func message(for code: String) -> String {
        code == "forbidden" || code == "unauthorized"
            ? "Your sign-in ended. Sign in again with the PIN." : "Live updates stopped (\(code))."
    }
}
