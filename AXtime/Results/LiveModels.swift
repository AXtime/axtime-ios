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
    /// The multi-day event this is a day of (live L22), nil for a one-day event.
    var multiDay: LiveMultiDay?
    /// On day 2 or later: who leads the combined results.
    var combinedTop: CombinedLeader?

    var id: String { pathId }

    /// The name, or the season and number when the event has none.
    var title: String { eventTitle(name: name, seasonName: seasonName, eventNumber: eventNumber) }
}

/// The days of a multi-day event (RM 3's phase 14), as live shows them on a day's page: each day
/// by its address on the club's site, `pathId` nil for a day that isn't on live.
struct LiveMultiDay: Codable, Sendable, Hashable {
    struct Day: Codable, Sendable, Hashable {
        var dayNumber: Int = 0
        var date: String = ""
        var name: String = ""
        var pathId: String?
    }

    var name: String = ""
    var dayNumber: Int = 0
    var dayCount: Int = 0
    /// `combined` (one points event, scored on the last day) or `each_day`.
    var pointsFrom: String = ""
    /// `unranked` (drivers without a time on every day get no combined place) or `after`.
    var missingDay: String = ""
    var days: [Day] = []

    /// Day 2 or later: there are combined results to show.
    var hasCombined: Bool { dayNumber >= 2 }

    /// How drivers without a time on every day are placed, as a list's footnote.
    var missingDayRule: String? {
        switch missingDay {
        case "unranked": "A combined place needs a time on every day."
        case "after": "Drivers without a time on every day are placed after those with one."
        default: nil
        }
    }

    /// "Spring Weekend · Day 2 of 2".
    var title: String {
        let day = "Day \(dayNumber) of \(max(dayCount, days.count))"
        return name.isEmpty ? day : "\(name) · \(day)"
    }
}

/// A line of a club's list of events: an event, or the days of one multi-day event together.
struct EventListItem: Identifiable, Hashable, Sendable {
    /// The day the line opens: the newest one on live, which shows the combined results.
    let event: LiveEventSummary
    /// Every day of the multi-day event on live, newest first; empty for a one-day event.
    let days: [LiveEventSummary]

    var id: String { event.pathId }

    /// The days of a multi-day event share one line, where its newest day was in the list
    /// (newest first, as live lists them).
    static func group(_ events: [LiveEventSummary]) -> [EventListItem] {
        var order: [String] = []
        var byKey: [String: [LiveEventSummary]] = [:]
        for e in events {
            let key = e.multiDay.map { "multi:\($0.name)|\($0.days.first?.date ?? e.date)" } ?? "one:\(e.pathId)"
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(e)
        }
        return order.compactMap { key in
            guard let list = byKey[key], let newest = list.first else { return nil }
            return EventListItem(event: newest, days: newest.multiDay == nil ? [] : list)
        }
    }

    var title: String { event.multiDay.map { $0.name.isEmpty ? event.title : $0.name } ?? event.title }

    /// "2 days · 2027-04-11 – 2027-04-12 · Candlestick", or the date and place of one day.
    var subtitle: String {
        guard let multi = event.multiDay else {
            return [event.date, event.locationName].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        let dates = multi.days.map(\.date).filter { !$0.isEmpty }
        let span = dates.count > 1 ? "\(dates.first!) – \(dates.last!)" : event.date
        let count = max(multi.dayCount, multi.days.count)
        return ["\(count) days", span, event.locationName].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Who leads a multi-day event's combined results, for the club's list of events.
struct CombinedLeader: Codable, Sendable, Hashable {
    var firstName: String = ""
    var lastName: String = ""
    var carNumber: String = ""
    var className: String = ""
    var ms: Int = 0

    var name: String { "\(firstName) \(lastName)".trimmingCharacters(in: .whitespaces) }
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
    /// The run group on course (RMs with announcements).
    var currentRunGroupId: Int?
    /// What the event announced, newest first (from live.axti.me; RM has its own stream).
    var announcements: [Announcement] = []
    /// The multi-day event this is a day of, nil for a one-day event (or on RM's own copy).
    var multiDay: LiveMultiDay?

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

    // Day 2 and later of a multi-day event: the combined results RM worked out (a place of 0
    // means none), and each day's best from day 1 to this one (0 for no time or not entered).
    var combinedMs: Int = 0
    var combinedPaxMs: Int = 0
    var combinedDays: Int = 0
    var rankCombinedOverall: Int = 0
    var diffCombinedOverallMs: Int = 0
    var diffPrevCombinedOverallMs: Int = 0
    var rankCombinedPax: Int = 0
    var diffCombinedPaxMs: Int = 0
    var diffPrevCombinedPaxMs: Int = 0
    var rankCombinedClass: Int = 0
    var diffCombinedClassMs: Int = 0
    var diffPrevCombinedClassMs: Int = 0
    /// Bit 1: changed class (no combined class place); bit 2: missing a day.
    var combinedFlags: Int = 0
    var dayBestMs: [Int] = []
    var dayBestPaxMs: [Int] = []
    /// RM's id of the same driver's entry on the day before, nil when not linked.
    var previousDayId: Int?
    /// For a driver of an earlier day who didn't come back (live's `notBack`): the last day they
    /// drove, and that day's address on live.
    var lastDay: Int?
    var lastDayPathId: String?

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
    /// Day 2 or later: the earlier days' drivers who didn't come back, for the combined results.
    var notBack: [ResultDriver] = []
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
    enum CodingKeys: String, CodingKey {
        case pathId, name, date, seasonName, eventNumber, locationName, updatedAt, multiDay, combinedTop
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pathId = try c.decode(String.self, forKey: .pathId)
        name = c.value(.name, "")
        date = c.value(.date, "")
        seasonName = c.value(.seasonName, "")
        eventNumber = c.value(.eventNumber, 0)
        locationName = c.value(.locationName, "")
        updatedAt = c.value(.updatedAt, 0)
        multiDay = c.value(.multiDay, nil as LiveMultiDay?)
        combinedTop = c.value(.combinedTop, nil as CombinedLeader?)
    }
}

extension LiveMultiDay.Day {
    enum CodingKeys: String, CodingKey { case dayNumber, date, name, pathId }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dayNumber = c.value(.dayNumber, 0)
        date = c.value(.date, "")
        name = c.value(.name, "")
        pathId = c.value(.pathId, nil as String?)
    }
}

extension LiveMultiDay {
    enum CodingKeys: String, CodingKey { case name, dayNumber, dayCount, pointsFrom, missingDay, days }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.value(.name, "")
        dayNumber = c.value(.dayNumber, 0)
        days = c.value(.days, [])
        dayCount = c.value(.dayCount, days.count)
        pointsFrom = c.value(.pointsFrom, "")
        missingDay = c.value(.missingDay, "")
    }
}

extension CombinedLeader {
    enum CodingKeys: String, CodingKey { case firstName, lastName, carNumber, className, ms }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        firstName = c.value(.firstName, "")
        lastName = c.value(.lastName, "")
        carNumber = c.value(.carNumber, "")
        className = c.value(.className, "")
        ms = c.value(.ms, 0)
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
        case sessions, currentSession, runGroups, currentRunGroupId, announcements, multiDay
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
        currentRunGroupId = c.value(.currentRunGroupId, nil as Int?)
        announcements = c.value(.announcements, [])
        multiDay = c.value(.multiDay, nil as LiveMultiDay?)
    }
}

extension ResultDriver {
    enum CodingKeys: String, CodingKey {
        case id, firstName, lastName, carNumber, carYear, carMake, carModel, carColor, className
        case paxClass, paxIndexE4, isLadies, isFun, isRookie, runGroupId, bestMs, bestPaxMs
        case totalRuns, countedRuns, totalCones, rankOverall, diffOverallMs, diffPrevOverallMs
        case rankPax, diffPaxMs, diffPrevPaxMs, rankClass, diffClassMs, diffPrevClassMs
        case combinedMs, combinedPaxMs, combinedDays, rankCombinedOverall, diffCombinedOverallMs
        case diffPrevCombinedOverallMs, rankCombinedPax, diffCombinedPaxMs, diffPrevCombinedPaxMs
        case rankCombinedClass, diffCombinedClassMs, diffPrevCombinedClassMs, combinedFlags
        case dayBestMs, dayBestPaxMs, previousDayId
        // live's `notBack` names these `dayNumber` and `pathId`; kept under those names.
        case lastDay = "dayNumber", lastDayPathId = "pathId"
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
        combinedMs = c.value(.combinedMs, 0)
        combinedPaxMs = c.value(.combinedPaxMs, 0)
        combinedDays = c.value(.combinedDays, 0)
        rankCombinedOverall = c.value(.rankCombinedOverall, 0)
        diffCombinedOverallMs = c.value(.diffCombinedOverallMs, 0)
        diffPrevCombinedOverallMs = c.value(.diffPrevCombinedOverallMs, 0)
        rankCombinedPax = c.value(.rankCombinedPax, 0)
        diffCombinedPaxMs = c.value(.diffCombinedPaxMs, 0)
        diffPrevCombinedPaxMs = c.value(.diffPrevCombinedPaxMs, 0)
        rankCombinedClass = c.value(.rankCombinedClass, 0)
        diffCombinedClassMs = c.value(.diffCombinedClassMs, 0)
        diffPrevCombinedClassMs = c.value(.diffPrevCombinedClassMs, 0)
        combinedFlags = c.value(.combinedFlags, 0)
        dayBestMs = c.value(.dayBestMs, [])
        dayBestPaxMs = c.value(.dayBestPaxMs, [])
        previousDayId = c.value(.previousDayId, nil as Int?)
        lastDay = c.value(.lastDay, nil as Int?)
        lastDayPathId = c.value(.lastDayPathId, nil as String?)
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

extension LiveEventSnapshot {
    enum CodingKeys: String, CodingKey { case event, seq, participants, runs, stats, notBack }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        event = try c.decode(LiveEventInfo.self, forKey: .event)
        seq = try c.decode(Int.self, forKey: .seq)
        participants = try c.decode([ResultDriver].self, forKey: .participants)
        runs = try c.decode([ResultRun].self, forKey: .runs)
        stats = c.value(.stats, nil as EventStats?)
        // Live before L22, and copies saved before it, have none.
        notBack = c.value(.notBack, [])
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
