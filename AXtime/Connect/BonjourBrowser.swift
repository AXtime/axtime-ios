// SPDX-License-Identifier: MPL-2.0
import Foundation
import Network

/// Looks for RM servers that announce `_axtime._tcp` on the local network.
///
/// RM doesn't announce this service yet (it answers only for `axtime.local`), so for now this
/// usually finds nothing and the volunteer scans the QR code or types the address.
@MainActor
@Observable
final class BonjourBrowser {
    struct Found: Identifiable, Hashable {
        let name: String
        let endpoint: NWEndpoint
        var id: String { name }
    }

    private(set) var found: [Found] = []
    private(set) var isBrowsing = false
    @ObservationIgnored private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_axtime._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let list = results.compactMap { result -> Found? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return Found(name: name, endpoint: result.endpoint)
            }
            Task { @MainActor in self?.found = list.sorted { $0.name < $1.name } }
        }
        browser.stateUpdateHandler = { [weak self] state in
            let browsing: Bool
            switch state {
            case .ready: browsing = true
            default: browsing = false
            }
            Task { @MainActor in self?.isBrowsing = browsing }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    /// Turns a found service into an address by connecting to it once and reading where the
    /// connection went.
    static func resolve(_ endpoint: NWEndpoint) async -> ServerAddress? {
        let connection = NWConnection(to: endpoint, using: .tcp)
        let address: ServerAddress? = await withCheckedContinuation { cont in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var result: ServerAddress?
                    if case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint {
                        var text = "\(host)"
                        if let zone = text.firstIndex(of: "%") { text = String(text[..<zone]) }
                        result = ServerAddress(scheme: "http", host: text, port: Int(port.rawValue))
                    }
                    once.run { cont.resume(returning: result) }
                case .failed, .cancelled:
                    once.run { cont.resume(returning: nil) }
                default: break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                once.run { cont.resume(returning: nil) }
            }
        }
        connection.cancel()
        return address
    }
}

/// Runs a closure at most once, from any thread.
private final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}
