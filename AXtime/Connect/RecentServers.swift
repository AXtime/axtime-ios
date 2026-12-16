// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A server this device connected to before, so next time it's one tap.
struct RecentServer: Codable, Hashable, Sendable, Identifiable {
    var address: ServerAddress
    var version: String
    var lastUsed: Date
    var id: String { address.baseURL.absoluteString }
}

/// The last few servers, newest first, kept in UserDefaults.
struct RecentServers {
    static let limit = 5
    private let defaults: UserDefaults
    private let key = "recentServers"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> [RecentServer] {
        guard let data = defaults.data(forKey: key),
            let list = try? JSONDecoder().decode([RecentServer].self, from: data)
        else { return [] }
        return list
    }

    @discardableResult
    func remember(_ server: RecentServer) -> [RecentServer] {
        var stored = server
        stored.address.eventId = nil  // an event is for one day; the server stays
        stored.address.clubShortName = nil  // Recent opens the server, which may have other clubs
        var list = load().filter { $0.id != stored.id }
        list.insert(stored, at: 0)
        list = Array(list.prefix(Self.limit))
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
        return list
    }

    @discardableResult
    func forget(_ server: RecentServer) -> [RecentServer] {
        let list = load().filter { $0.id != server.id }
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
        return list
    }
}
