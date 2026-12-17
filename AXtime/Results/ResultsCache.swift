// SPDX-License-Identifier: MPL-2.0
import Foundation
import Observation

/// The last results read from live, kept on this device so they can still be read with no
/// connection (in the paddock, on a plane). Files in the caches folder, which iOS may clear when
/// space runs low; that only means reading them again next time.
struct ResultsCache: Sendable {
    let folder: URL

    static let shared = ResultsCache(
        folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Results", directoryHint: .isDirectory))

    /// A value and when it was read from live.
    struct Saved<T: Codable & Sendable>: Codable, Sendable {
        let savedAt: Date
        let value: T
    }

    func save<T: Codable & Sendable>(_ value: T, key: String, at date: Date = Date()) {
        guard let data = try? JSONEncoder().encode(Saved(savedAt: date, value: value)) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(key), options: .atomic)
    }

    func load<T: Codable & Sendable>(_ type: T.Type, key: String) -> Saved<T>? {
        guard let data = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode(Saved<T>.self, from: data)
    }

    func remove(key: String) {
        try? FileManager.default.removeItem(at: file(key))
    }

    /// Keys are built from club slugs, event addresses and years, which are already safe as file
    /// names; anything else is replaced to be sure.
    private func file(_ key: String) -> URL {
        let safe = String(key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return folder.appending(path: "\(safe).json")
    }
}

/// One thing read from live, with the saved copy standing in while offline.
@MainActor
@Observable
final class CachedResource<T: Codable & Sendable> {
    private(set) var value: T?
    /// When the shown value was read, if it came from the saved copy because live couldn't be
    /// reached; nil when it's fresh.
    private(set) var offlineSince: Date?
    private(set) var error: String?
    private(set) var loading = false
    /// Live answered that the thing isn't there (404).
    private(set) var notFound = false

    @ObservationIgnored private let key: String
    @ObservationIgnored private let cache: ResultsCache
    @ObservationIgnored private let fetch: @Sendable () async throws -> T

    init(key: String, cache: ResultsCache = .shared, fetch: @escaping @Sendable () async throws -> T) {
        self.key = key
        self.cache = cache
        self.fetch = fetch
        if let saved = cache.load(T.self, key: key) {
            value = saved.value
            offlineSince = saved.savedAt
        }
    }

    func load() async {
        loading = true
        defer { loading = false }
        do {
            let fresh = try await fetch()
            value = fresh
            offlineSince = nil
            error = nil
            notFound = false
            cache.save(fresh, key: key)
        } catch is CancellationError {
            return
        } catch {
            let rm = error as? RMError
            notFound = rm?.isNotFound ?? false
            // Live says it's gone (a season or club taken off): the saved copy goes too. Otherwise
            // it stays on screen, and the note says it's from earlier.
            if notFound {
                value = nil
                offlineSince = nil
                cache.remove(key: key)
            }
            self.error = error.localizedDescription
        }
    }
}

/// Clubs starred on this device, shown first. Kept whole, so they show with no connection.
struct FavoriteClubs {
    static let key = "AXtimeFavoriteClubs"

    static func load(from defaults: UserDefaults = .standard) -> [LiveClub] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([LiveClub].self, from: $0) } ?? []
    }

    static func save(_ clubs: [LiveClub], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(clubs) { defaults.set(data, forKey: key) }
    }

    /// Adds the club, or takes it out if it's already there.
    static func toggled(_ club: LiveClub, in clubs: [LiveClub]) -> [LiveClub] {
        if clubs.contains(where: { $0.slug == club.slug }) { return clubs.filter { $0.slug != club.slug } }
        return (clubs + [club]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension Date {
    /// "Saved 10 Dec, 2:41 PM" style text for the offline note.
    var savedText: String {
        "Saved " + formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}
