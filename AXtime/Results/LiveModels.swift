// SPDX-License-Identifier: MPL-2.0
import Foundation

// What live.axti.me's public read API sends (rm-live `conversion/sync-protocol.md` and its
// `server/src/api/live.js`, `events.js`, `standings.js`). Results are what RM worked out: the app
// only sorts and formats them, it never scores. Every field has a default, because events sent by
// RM 2.3 or by an older RM 3 can leave some out, and the server may add more.

/// A club in live.axti.me's directory (`GET /live/clubs` on the platform address).
struct LiveClub: Codable, Sendable, Identifiable, Hashable {
    let slug: String
    let name: String
    var shortName: String = ""
    /// The club's own address, e.g. `https://bmw-sf.axti.me/`. Its events and standings are read
    /// from there.
    let url: URL

    var id: String { slug }
}

/// One of today's events in any club (`GET /live/today`).
struct LiveTodayEvent: Codable, Sendable, Identifiable, Hashable {
    struct ClubRef: Codable, Sendable, Hashable {
        let slug: String
        let name: String
    }

    let club: ClubRef
    let name: String
    var seasonName: String = ""
    var eventNumber: Int = 0
    var locationName: String = ""
    let date: String
    /// The event's page, `https://<club>.axti.me/e/<pathId>`.
    let url: URL

    var id: String { url.absoluteString }

    /// The event's address on its club's site: the last part of its page.
    var pathId: String { url.lastPathComponent }

    /// The club's own address, from the event's page.
    var clubURL: URL? {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.path = "/"
        c.query = nil
        return c.url
    }
}

/// An event in a club's list (`GET /events` on the club's address), newest first.
struct LiveEventSummary: Codable, Sendable, Identifiable, Hashable {
    let pathId: String
    var name: String = ""
    let date: String
    var seasonName: String = ""
    var eventNumber: Int = 0
    var locationName: String = ""
    var updatedAt: Double = 0

    var id: String { pathId }

    /// The name, or the season and number when the event has none.
    var title: String { eventTitle(name: name, seasonName: seasonName, eventNumber: eventNumber) }
}

/// "Points Event #4", or the season and number when RM sent no name.
func eventTitle(name: String, seasonName: String, eventNumber: Int) -> String {
    if !name.isEmpty { return name }
    let number = eventNumber > 0 ? "#\(eventNumber)" : ""
    let title = [seasonName, number].filter { !$0.isEmpty }.joined(separator: " ")
    return title.isEmpty ? "Event" : title
}

/// A run group as RM names it.
struct LiveRunGroup: Codable, Sendable, Identifiable, Hashable {
    let id: Int
    var name: String = ""
    var color: String = ""
    var label: String = ""
}

/// The event's own fields, as RM sends them.
struct LiveEventInfo: Codable, Sendable, Hashable {
    var name: String = ""
    var date: String = ""
    var seasonName: String = ""
    var eventNumber: Int = 0
    var locationName: String = ""
    var conePenaltyMs: Int = 0
    var maxRunsPerDriver: Int = 0
    var sessions: Int = 0
    var currentSession: Int = 0
    var runGroups: [LiveRunGroup] = []

    var title: String { eventTitle(name: name, seasonName: seasonName, eventNumber: eventNumber) }

    /// "Championship #4 · Candlestick · 2027-04-11", leaving out what's missing.
    var subtitle: String {
        let season = !seasonName.isEmpty && eventNumber > 0 && !name.isEmpty ? "\(seasonName) #\(eventNumber)" : ""
        return [season, locationName, date].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// A driver in an event, with the places and gaps RM worked out.
struct ResultDriver: Codable, Sendable, Identifiable, Hashable {
    let id: Int
    var firstName: String = ""
    var lastName: String = ""
    var carNumber: String = ""
    var carYear: Int?
    var carMake: String = ""
    var carModel: String = ""
    var carColor: String = ""
    var className: String = ""
    var paxClass: String = ""
    var paxIndexE4: Int = 0
    var isLadies: Bool = false
    var isFun: Bool = false
    var isRookie: Bool = false
    var runGroupId: Int?
    var bestMs: Int = 0
    var bestPaxMs: Int = 0
    var totalRuns: Int = 0
    var countedRuns: Int = 0
    var totalCones: Int = 0
    var rankOverall: Int = 0
    var diffOverallMs: Int = 0
    var diffPrevOverallMs: Int = 0
    var rankPax: Int = 0
    var diffPaxMs: Int = 0
    var diffPrevPaxMs: Int = 0
    var rankClass: Int = 0
    var diffClassMs: Int = 0
    var diffPrevClassMs: Int = 0

    var name: String { "\(firstName) \(lastName)".trimmingCharacters(in: .whitespaces) }

    /// "2019 Red Mazda Miata", leaving out what's missing.
    var car: String {
        [carYear.map(String.init) ?? "", carColor, carMake, carModel].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// One run, queued (`Q`) or finished (`F`).
struct ResultRun: Codable, Sendable, Identifiable, Hashable {
    struct ConeHit: Codable, Sendable, Hashable {
        var station: Int = 0
        var cones: Int = 0
    }

    let id: Int
    var participantId: Int = 0
    var runNumber: Int = 0
    var driverRunNumber: Int = 0
    var session: Int = 0
    var status: String = "F"
    var rawMs: Int = 0
    var cones: Int = 0
    /// `""`, `dnf`, `off` or `rerun`.
    var penalty: String = ""
    var totalMs: Int = 0
    var paxMs: Int = 0
    var coneHits: [ConeHit] = []
    /// Epoch ms.
    var finishedAt: Double?
    var timeOffBestMs: Int = 0

    var isFinished: Bool { status == "F" }
}

/// Top times: a category's driver and time (or count), `participantId` nil when nobody has one.
struct EventStats: Codable, Sendable, Hashable {
    struct Entry: Codable, Sendable, Hashable {
        var participantId: Int?
        var ms: Int?
        var count: Int?
    }

    var ttod: Entry?
    var pax: Entry?
    var mens: Entry?
    var womens: Entry?
    var fun: Entry?
    var coneKiller: Entry?
}

/// `GET /events/:pathId` on the club's address: the whole event and the update number live's
/// pushes continue from.
struct LiveEventSnapshot: Codable, Sendable {
    var event: LiveEventInfo
    var seq: Int
    var participants: [ResultDriver]
    var runs: [ResultRun]
    var stats: EventStats?
}

/// One push from live (`update`): rows that changed, or `full` (reload) or `removed`.
struct LiveUpdate: Decodable, Sendable {
    struct Row: Decodable, Sendable {
        let kind: String
        let id: Int
        /// Null when the row was removed.
        let data: JSONValue?
    }

    let pathId: String
    let seq: Int
    var full: Bool = false
    var removed: Bool = false
    var event: JSONValue?
    var rows: [Row] = []
    /// Some rows couldn't be read (a shape this app doesn't know).
    var hasUnreadableRows = false
    /// The event's photos changed: read their list again (live L19).
    var photos = false
}

// MARK: - Season standings

/// A season the club has standings for (`GET /standings`), newest first.
struct StandingsSeason: Codable, Sendable, Identifiable, Hashable {
    let year: Int
    var name: String = ""
    var updatedAt: Double = 0

    var id: Int { year }
    var title: String { name.isEmpty ? String(year) : name }
}

/// `GET /standings/:year`: what RM worked out, by board.
struct SeasonStandings: Codable, Sendable {
    struct Season: Codable, Sendable {
        var name: String = ""
        var classMaxEvents: Int = 0
        var paxMaxEvents: Int = 0
        var eventsToQualify: Int = 0
    }

    struct EventColumn: Codable, Sendable, Hashable {
        var date: String = ""
        var name: String = ""
        var eventNumber: Int = 0
    }

    struct Entry: Codable, Sendable, Hashable {
        var name: String = ""
        var classKey: String = ""
        var rank: Int = 0
        var priorRank: Int?
        var totalE3: Int = 0
        var totalWithDropsE3: Int = 0
        var eventCount: Int = 0
        var qualified: Bool = false
        /// One per event column: points × 1000, nil where the driver didn't enter.
        var points: [Int?] = []
        /// Indexes into the event columns left out of the total with drops.
        var dropped: [Int] = []
    }

    struct Boards: Codable, Sendable {
        var `class`: [Entry] = []
        var pax: [Entry] = []
        var ladies: [Entry] = []
        var rookie: [Entry] = []
    }

    let year: Int
    var season: Season = Season()
    var events: [EventColumn] = []
    var boards: Boards = Boards()
    var updatedAt: Double = 0
}

// The defaults above only apply to Swift code that makes these values; JSON missing a key would
// still fail with the decoder Swift writes. These decoders use the defaults for missing keys.

extension KeyedDecodingContainer {
    fileprivate func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

extension LiveClub {
    enum CodingKeys: String, CodingKey { case slug, name, shortName, url }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        name = c.value(.name, slug)
        shortName = c.value(.shortName, "")
        url = try c.decode(URL.self, forKey: .url)
    }
}

extension LiveTodayEvent {
    enum CodingKeys: String, CodingKey { case club, name, seasonName, eventNumber, locationName, date, url }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        club = try c.decode(ClubRef.self, forKey: .club)
        name = c.value(.name, "")
        seasonName = c.value(.seasonName, "")
        eventNumber = c.value(.eventNumber, 0)
        locationName = c.value(.locationName, "")
        date = c.value(.date, "")
        url = try c.decode(URL.self, forKey: .url)
    }
}

extension LiveEventSummary {
    enum CodingKeys: String, CodingKey { case pathId, name, date, seasonName, eventNumber, locationName, updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pathId = try c.decode(String.self, forKey: .pathId)
        name = c.value(.name, "")
        date = c.value(.date, "")
        seasonName = c.value(.seasonName, "")
        eventNumber = c.value(.eventNumber, 0)
        locationName = c.value(.locationName, "")
        updatedAt = c.value(.updatedAt, 0)
    }
}

extension LiveRunGroup {
    enum CodingKeys: String, CodingKey { case id, name, color, label }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = c.value(.name, "")
        color = c.value(.color, "")
        label = c.value(.label, "")
    }
}

extension LiveEventInfo {
    enum CodingKeys: String, CodingKey {
        case name, date, seasonName, eventNumber, locationName, conePenaltyMs, maxRunsPerDriver
        case sessions, currentSession, runGroups
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.value(.name, "")
        date = c.value(.date, "")
        seasonName = c.value(.seasonName, "")
        eventNumber = c.value(.eventNumber, 0)
        locationName = c.value(.locationName, "")
        conePenaltyMs = c.value(.conePenaltyMs, 0)
        maxRunsPerDriver = c.value(.maxRunsPerDriver, 0)
        sessions = c.value(.sessions, 0)
        currentSession = c.value(.currentSession, 0)
        runGroups = c.value(.runGroups, [])
    }
}

extension ResultDriver {
    enum CodingKeys: String, CodingKey {
        case id, firstName, lastName, carNumber, carYear, carMake, carModel, carColor, className
        case paxClass, paxIndexE4, isLadies, isFun, isRookie, runGroupId, bestMs, bestPaxMs
        case totalRuns, countedRuns, totalCones, rankOverall, diffOverallMs, diffPrevOverallMs
        case rankPax, diffPaxMs, diffPrevPaxMs, rankClass, diffClassMs, diffPrevClassMs
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        firstName = c.value(.firstName, "")
        lastName = c.value(.lastName, "")
        carNumber = c.value(.carNumber, "")
        carYear = c.value(.carYear, nil as Int?)
        carMake = c.value(.carMake, "")
        carModel = c.value(.carModel, "")
        carColor = c.value(.carColor, "")
        className = c.value(.className, "")
        paxClass = c.value(.paxClass, "")
        paxIndexE4 = c.value(.paxIndexE4, 0)
        isLadies = c.value(.isLadies, false)
        isFun = c.value(.isFun, false)
        isRookie = c.value(.isRookie, false)
        runGroupId = c.value(.runGroupId, nil as Int?)
        bestMs = c.value(.bestMs, 0)
        bestPaxMs = c.value(.bestPaxMs, 0)
        totalRuns = c.value(.totalRuns, 0)
        countedRuns = c.value(.countedRuns, 0)
        totalCones = c.value(.totalCones, 0)
        rankOverall = c.value(.rankOverall, 0)
        diffOverallMs = c.value(.diffOverallMs, 0)
        diffPrevOverallMs = c.value(.diffPrevOverallMs, 0)
        rankPax = c.value(.rankPax, 0)
        diffPaxMs = c.value(.diffPaxMs, 0)
        diffPrevPaxMs = c.value(.diffPrevPaxMs, 0)
        rankClass = c.value(.rankClass, 0)
        diffClassMs = c.value(.diffClassMs, 0)
        diffPrevClassMs = c.value(.diffPrevClassMs, 0)
    }
}

extension ResultRun.ConeHit {
    enum CodingKeys: String, CodingKey { case station, cones }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        station = c.value(.station, 0)
        cones = c.value(.cones, 0)
    }
}

extension ResultRun {
    enum CodingKeys: String, CodingKey {
        case id, participantId, runNumber, driverRunNumber, session, status, rawMs, cones, penalty
        case totalMs, paxMs, coneHits, finishedAt, timeOffBestMs
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        participantId = c.value(.participantId, 0)
        runNumber = c.value(.runNumber, 0)
        driverRunNumber = c.value(.driverRunNumber, 0)
        session = c.value(.session, 0)
        status = c.value(.status, "F")
        rawMs = c.value(.rawMs, 0)
        cones = c.value(.cones, 0)
        penalty = c.value(.penalty, "")
        totalMs = c.value(.totalMs, 0)
        paxMs = c.value(.paxMs, 0)
        coneHits = c.value(.coneHits, [])
        finishedAt = c.value(.finishedAt, nil as Double?)
        timeOffBestMs = c.value(.timeOffBestMs, 0)
    }
}

extension StandingsSeason {
    enum CodingKeys: String, CodingKey { case year, name, updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        year = try c.decode(Int.self, forKey: .year)
        name = c.value(.name, "")
        updatedAt = c.value(.updatedAt, 0)
    }
}

extension SeasonStandings.Season {
    enum CodingKeys: String, CodingKey { case name, classMaxEvents, paxMaxEvents, eventsToQualify }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.value(.name, "")
        classMaxEvents = c.value(.classMaxEvents, 0)
        paxMaxEvents = c.value(.paxMaxEvents, 0)
        eventsToQualify = c.value(.eventsToQualify, 0)
    }
}

extension SeasonStandings.EventColumn {
    enum CodingKeys: String, CodingKey { case date, name, eventNumber }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = c.value(.date, "")
        name = c.value(.name, "")
        eventNumber = c.value(.eventNumber, 0)
    }
}

extension SeasonStandings.Entry {
    enum CodingKeys: String, CodingKey {
        case name, classKey, rank, priorRank, totalE3, totalWithDropsE3, eventCount, qualified
        case points, dropped
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.value(.name, "")
        classKey = c.value(.classKey, "")
        rank = c.value(.rank, 0)
        priorRank = c.value(.priorRank, nil as Int?)
        totalE3 = c.value(.totalE3, 0)
        totalWithDropsE3 = c.value(.totalWithDropsE3, 0)
        eventCount = c.value(.eventCount, 0)
        qualified = c.value(.qualified, false)
        points = c.value(.points, [] as [Int?])
        dropped = c.value(.dropped, [])
    }
}

extension SeasonStandings.Boards {
    enum CodingKeys: String, CodingKey { case `class`, pax, ladies, rookie }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        `class` = c.value(.`class`, [])
        pax = c.value(.pax, [])
        ladies = c.value(.ladies, [])
        rookie = c.value(.rookie, [])
    }
}

extension SeasonStandings {
    enum CodingKeys: String, CodingKey { case year, season, events, boards, updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        year = try c.decode(Int.self, forKey: .year)
        season = c.value(.season, Season())
        events = c.value(.events, [])
        boards = c.value(.boards, Boards())
        updatedAt = c.value(.updatedAt, 0)
    }
}

extension LiveUpdate {
    enum CodingKeys: String, CodingKey { case pathId, seq, full, removed, event, rows, photos }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pathId = try c.decode(String.self, forKey: .pathId)
        seq = try c.decode(Int.self, forKey: .seq)
        full = c.value(.full, false)
        removed = c.value(.removed, false)
        event = c.value(.event, nil as JSONValue?)
        // Row by row, so one row the app can't read is noticed instead of emptying the list.
        let raw: [JSONValue] = c.value(.rows, [])
        rows = raw.compactMap { try? $0.decode(Row.self) }
        hasUnreadableRows = rows.count != raw.count
        photos = c.value(.photos, false)
    }
}
