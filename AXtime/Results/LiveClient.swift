// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Where published results come from: live.axti.me. A launch argument or setting
/// (`-AXtimeLiveServer http://live.lvh.me:3000`) points the app at another live server for
/// development; `lvh.me` names always lead back to this computer, and clubs are subdomains of it.
enum LiveSite {
    static let defaultURL = URL(string: "https://live.axti.me")!

    static var platformURL: URL {
        if let text = UserDefaults.standard.string(forKey: "AXtimeLiveServer"),
           let url = URL(string: text), url.scheme == "https" || url.scheme == "http", url.host != nil {
            return url
        }
        return defaultURL
    }

    /// Saved copies are kept per server, so a developer's local live never shows as production's.
    static var cacheTag: String { cacheTag(platformURL) }

    /// An address as part of a file name: host and port.
    static func cacheTag(_ url: URL) -> String {
        (url.host() ?? "live") + (url.port.map { "-\($0)" } ?? "")
    }
}

extension LiveClub {
    var cacheTag: String { LiveSite.cacheTag(url) }
}

/// live.axti.me's public read API. Every call is a plain GET with no sign-in. Clubs are read on
/// the platform address; a club's events and standings on the club's own address, which the
/// server tells apart by host name.
struct LiveClient: Sendable {
    /// The platform (`https://live.axti.me`) or a club's address (`https://bmw-sf.axti.me/`).
    let baseURL: URL
    var session: URLSession = .shared

    // MARK: On the platform address

    func clubs() async throws -> [LiveClub] {
        struct List: Decodable { let clubs: [LiveClub] }
        return try decode(List.self, try await data("live/clubs")).clubs
    }

    func today() async throws -> [LiveTodayEvent] {
        struct List: Decodable { let events: [LiveTodayEvent] }
        return try decode(List.self, try await data("live/today")).events
    }

    // MARK: On a club's address

    /// The club's time zone, which its event dates are in.
    func timeZone() async throws -> TimeZone? {
        struct Site: Decodable {
            struct Club: Decodable { let timeZone: String? }
            let club: Club?
        }
        return try decode(Site.self, try await data("site")).club?.timeZone.flatMap(TimeZone.init(identifier:))
    }

    func events(limit: Int = 100) async throws -> [LiveEventSummary] {
        struct List: Decodable { let events: [LiveEventSummary] }
        return try decode(List.self, try await data("events", query: [URLQueryItem(name: "limit", value: String(limit))])).events
    }

    /// The whole event, with the update number live's pushes continue from.
    func event(pathId: String) async throws -> LiveEventSnapshot {
        try decode(LiveEventSnapshot.self, try await data("events/\(pathId)"))
    }

    func standingsSeasons() async throws -> [StandingsSeason] {
        struct List: Decodable { let seasons: [StandingsSeason] }
        return try decode(List.self, try await data("standings")).seasons
    }

    func standings(year: Int) async throws -> SeasonStandings {
        try decode(SeasonStandings.self, try await data("standings/\(year)"))
    }

    // MARK: Plumbing

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw RMError.unexpected("live.axti.me’s answer wasn’t what the app expected. An app update may help.")
        }
    }

    /// A GET, or with `body` a JSON write (live's only one the app makes is a photo report).
    func data(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) async throws -> Data {
        var url = baseURL.appending(path: "api/v1/\(path)")
        if !query.isEmpty { url = url.appending(queryItems: query) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw RMError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw RMError.unexpected("No HTTP answer.") }
        guard (200..<300).contains(http.statusCode) else {
            if let body = try? JSONDecoder().decode(APIErrorBody.self, from: data) {
                throw RMError.server(status: http.statusCode, code: body.error.code, message: body.error.bestMessage)
            }
            throw RMError.server(status: http.statusCode, code: "http_\(http.statusCode)",
                                 message: "live.axti.me answered \(http.statusCode).")
        }
        return data
    }
}

extension RMError {
    /// The thing asked for isn't on live (an event taken down, a season removed).
    var isNotFound: Bool {
        if case .server(let status, _, _) = self { return status == 404 }
        return false
    }
}
