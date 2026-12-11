// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Where the volunteer is in the app.
enum Route: Hashable {
    case events
    case roles(Event)
    case coneCounter(Event)
    case carQueuer(Event)
    case tech(Event)
    case checkIn(Event)

    /// The screen for a signed-in role, nil when this app has none.
    static func screen(for role: String, event: Event) -> Route? {
        switch role {
        case "cone_counter": .coneCounter(event)
        case "car_queuer": .carQueuer(event)
        case "tech_inspector": .tech(event)
        case "registrar", "worker_checkin": .checkIn(event)
        default: nil
        }
    }
}

/// The app's state: which server it talks to and the navigation path.
@MainActor
@Observable
final class AppModel {
    var path: [Route] = []
    private(set) var server: ServerAddress?
    private(set) var client: RMClient?
    private(set) var serverVersion: String?
    private(set) var recent: [RecentServer]
    /// What this RM supports, from `GET /connect` (empty on an RM too old to have it).
    private(set) var capabilities: Set<String> = []
    /// What the signed-in role may do, from RM's sign-in answer.
    var permissions: Set<String> = []

    @ObservationIgnored private let recentStore: RecentServers

    init(recentStore: RecentServers = RecentServers()) {
        self.recentStore = recentStore
        self.recent = recentStore.load()
    }

    /// Checks that an RM server answers at this address before using it, then goes on to the
    /// event (from a QR code) or the event list.
    func connect(to address: ServerAddress) async throws {
        let client = RMClient(baseURL: address.baseURL)
        let health: Health
        do {
            health = try await client.health()
        } catch RMError.server(let status, _, _) where status == 404 {
            throw RMError.unexpected("Something answered at \(address.display), but it isn’t AXti.me RM.")
        }
        guard health.status == "ok" else {
            throw RMError.unexpected("The server at \(address.display) isn’t ready (\(health.status)).")
        }
        self.server = address
        self.client = client
        self.serverVersion = health.version
        self.capabilities = Set((try? await client.connectInfo())?.capabilities ?? [])
        recent = recentStore.remember(
            RecentServer(address: address, version: health.version, lastUsed: Date()))

        if let eventId = address.eventId, let event = try? await client.event(id: eventId) {
            path = [.events, .roles(event)]
        } else {
            path = [.events]
        }
    }

    /// The entry-code lookup when this RM has entry codes, else nil (scanning stays hidden).
    var entryCodes: EntryCodeLookup? {
        capabilities.contains("entry-codes") ? client : nil
    }

    func forget(_ server: RecentServer) {
        recent = recentStore.forget(server)
    }
}
