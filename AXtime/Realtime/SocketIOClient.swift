// SPDX-License-Identifier: MPL-2.0
import Foundation

enum RealtimeState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
}

/// What screens need from a live connection. `SocketIOClient` is the one in use; a test fake or
/// another library can stand in for it.
@MainActor
protocol RealtimeClient: AnyObject {
    var state: RealtimeState { get }
    /// Called each time the connection is (re)established, after the socket.io handshake.
    var onConnect: (() -> Void)? { get set }
    func connect()
    func disconnect()
    /// Listens for a server event. One handler per name; a second call replaces the first.
    func on(_ event: String, _ handler: @escaping (JSONValue) -> Void)
    /// Sends an event and waits for the server's ack (its first argument).
    func request(_ event: String, _ payload: JSONValue) async throws -> JSONValue
}

enum RealtimeError: Error {
    case notConnected
    case timedOut
}

/// A small socket.io v4 client over `URLSessionWebSocketTask`: WebSocket transport only (RM
/// accepts it without long-polling first), the default namespace, events and acks. It reconnects
/// with backoff for as long as it's wanted, which suits phones walking in and out of Wi-Fi.
@MainActor
@Observable
final class SocketIOClient: RealtimeClient {
    private(set) var state: RealtimeState = .disconnected
    @ObservationIgnored var onConnect: (() -> Void)?

    @ObservationIgnored private let url: URL
    @ObservationIgnored private let baseURL: URL
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var handlers: [String: (JSONValue) -> Void] = [:]
    @ObservationIgnored private var pendingAcks: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    @ObservationIgnored private var nextAckId = 0
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var attempt = 0
    /// Bumped on every new connection so callbacks from an old one are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var lastHeard = Date()
    @ObservationIgnored private var silenceLimit: TimeInterval = 45

    /// - Parameter baseURL: the RM server, e.g. `http://192.168.1.20:5181`.
    init(baseURL: URL, session: URLSession = .shared) {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        c.path = "/socket.io/"
        c.queryItems = [.init(name: "EIO", value: "4"), .init(name: "transport", value: "websocket")]
        self.url = c.url!
        self.baseURL = baseURL
        self.session = session
    }

    func connect() {
        wanted = true
        guard state == .disconnected else { return }
        open()
    }

    func disconnect() {
        wanted = false
        close(reconnect: false)
    }

    func on(_ event: String, _ handler: @escaping (JSONValue) -> Void) {
        handlers[event] = handler
    }

    func request(_ event: String, _ payload: JSONValue) async throws -> JSONValue {
        guard state == .connected, let task else { throw RealtimeError.notConnected }
        let id = nextAckId
        nextAckId += 1
        let frame = EnginePacket.message(
            SocketPacket.event(namespace: "/", name: event, args: [payload], ackId: id).encoded
        ).encoded
        return try await withCheckedThrowingContinuation { cont in
            pendingAcks[id] = cont
            task.send(.string(frame)) { [weak self] error in
                guard error != nil else { return }
                Task { @MainActor in self?.failAck(id, RealtimeError.notConnected) }
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.failAck(id, RealtimeError.timedOut)
            }
        }
    }

    // MARK: - Connection

    private func open() {
        generation += 1
        let gen = generation
        state = .connecting
        let task = session.webSocketTask(with: handshake())
        self.task = task
        task.resume()
        receive(on: task, gen: gen)
    }

    /// The WebSocket request, with the worker session cookie: RM checks it when joining a
    /// private stream such as `reg`. Set by hand so it's sent the same way on every iOS version.
    private func handshake() -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let cookies = HTTPCookieStorage.shared.cookies(for: baseURL) ?? []
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private func receive(on task: URLSessionWebSocketTask, gen: Int) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch result {
                case .success(.string(let text)):
                    self.handle(frame: text)
                    self.receive(on: task, gen: gen)
                case .success:
                    self.receive(on: task, gen: gen)  // binary frames: RM doesn't send them
                case .failure:
                    self.close(reconnect: true)
                }
            }
        }
    }

    private func close(reconnect: Bool) {
        generation += 1
        watchdog?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        state = .disconnected
        for (id, _) in pendingAcks { failAck(id, RealtimeError.notConnected) }
        guard reconnect, wanted else { return }
        // 0.5 s, 1 s, 2 s, 4 s, then every 5 s, like RM's web app.
        let delay = min(5.0, 0.5 * pow(2.0, Double(attempt)))
        attempt += 1
        let gen = generation
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.wanted, gen == self.generation, self.state == .disconnected else {
                return
            }
            self.open()
        }
    }

    private func handle(frame: String) {
        lastHeard = Date()
        switch EnginePacket.decode(frame) {
        case .open(let info)?:
            silenceLimit = Double(info.pingInterval + info.pingTimeout) / 1000 + 2
            startWatchdog()
            sendFrame(EnginePacket.message(SocketPacket.connect(namespace: "/", data: nil).encoded))
        case .ping(let data)?:
            sendFrame(.pong(data))
        case .close?:
            close(reconnect: true)
        case .message(let text)?:
            handle(socket: SocketPacket.decode(text))
        default:
            break
        }
    }

    private func handle(socket packet: SocketPacket?) {
        switch packet {
        case .connect?:
            state = .connected
            attempt = 0
            onConnect?()
        case .event(_, let name, let args, _)?:
            handlers[name]?(args.first ?? .null)
        case .ack(_, let args, let id)?:
            if let cont = pendingAcks.removeValue(forKey: id) { cont.resume(returning: args.first ?? .null) }
        case .disconnect?, .connectError?:
            close(reconnect: true)
        case nil:
            break
        }
    }

    private func sendFrame(_ packet: EnginePacket) {
        task?.send(.string(packet.encoded)) { _ in }
    }

    private func failAck(_ id: Int, _ error: Error) {
        pendingAcks.removeValue(forKey: id)?.resume(throwing: error)
    }

    /// The server pings every `pingInterval`; hearing nothing for longer means the Wi-Fi went
    /// away without the socket noticing, which phones do. Start again.
    private func startWatchdog() {
        watchdog?.cancel()
        let gen = generation
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, gen == self.generation else { return }
                if Date().timeIntervalSince(self.lastHeard) > self.silenceLimit {
                    self.close(reconnect: true)
                    return
                }
            }
        }
    }
}
