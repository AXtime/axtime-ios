// SPDX-License-Identifier: MPL-2.0
import Foundation

// Showing results that RM worked out. RM sends every place, gap and PAX time, so nothing here
// scores: it picks, sorts and formats, following the rules of RM's own results pages.

/// Which results a list shows.
enum ResultsView: String, CaseIterable, Identifiable, Sendable {
    case overall, pax, `class`, runs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overall: "Overall"
        case .pax: "PAX"
        case .class: "Class"
        case .runs: "Runs"
        }
    }
}

/// One line of a results list.
struct ResultRow: Identifiable, Hashable, Sendable {
    let driver: ResultDriver
    /// 0 when the driver has no time yet.
    let rank: Int
    /// The time this list ranks on.
    let timeMs: Int
    /// To the leader.
    let gapMs: Int
    /// To the driver ahead.
    let gapPrevMs: Int

    var id: Int { driver.id }
}

/// How much a results list's rows show. Chosen once for the whole list from its width, so every
/// row of a list matches (one row per driver deciding alone mixed the two on iPhone Duo).
enum ResultsRowLayout: Sendable, Equatable {
    /// The phone row: place, car and class over the name, the time and gap on the right.
    case narrow
    /// One line: place, car and class, name and car, Raw and PAX (an iPad in Split View, say).
    case compact
    /// `compact` with the gap (iPhone Duo open, beside the sidebar).
    case medium
    /// `medium` with the runs and cones too, as RM's results sheet has them.
    case full

    /// `width` is the list's width in points. Accessibility text sizes keep the phone rows.
    static func forList(width: Double, largeText: Bool) -> ResultsRowLayout {
        if largeText { return .narrow }
        if width >= 700 { return .full }
        // The open Duo's list beside the sidebar measured 547 pt: Gap fits there.
        if width >= 540 { return .medium }
        if width >= 470 { return .compact }
        return .narrow
    }

    /// Standings rows show every event's points on one line when they all fit: about 64 points a
    /// column, after place, name and total.
    static func standingsWide(width: Double, events: Int, largeText: Bool) -> Bool {
        !largeText && events > 0 && width >= 370 + Double(events) * 64
    }
}

enum ResultsBoard {
    /// A time as autocross results show it, seconds with three decimals (`45.123`); "" for none.
    static func time(_ ms: Int) -> String {
        guard ms > 0 else { return "" }
        let thousandths = ms % 1000
        return "\(ms / 1000)." + String(repeating: "0", count: thousandths < 10 ? 2 : thousandths < 100 ? 1 : 0) + "\(thousandths)"
    }

    /// A gap, `+0.512`; "" when there's none.
    static func gap(_ ms: Int) -> String { ms > 0 ? "+" + time(ms) : "" }

    /// What a run shows instead of, or beside, its time: DNF, OFF, RRN, or `+2` for cones.
    static func penalty(_ run: ResultRun) -> String {
        switch run.penalty {
        case "dnf": return "DNF"
        case "off": return "OFF"
        case "rerun": return "RRN"
        default: return run.cones > 0 ? "+\(run.cones)" : ""
        }
    }

    /// Cones by station when RM knows them, `1 @ Station 4, 1 @ Station 7`.
    static func coneDetail(_ run: ResultRun) -> String {
        if run.coneHits.isEmpty {
            return run.cones > 0 ? "\(run.cones) cone\(run.cones == 1 ? "" : "s")" : ""
        }
        return run.coneHits.map { "\($0.cones) @ Station \($0.station)" }.joined(separator: ", ")
    }

    /// The group a driver is placed in for class results: their PAX class when their class has
    /// one, else the class (RM leaves the colon of names like `S:STR` out of the group).
    static func classGroup(of d: ResultDriver) -> String {
        d.paxClass.isEmpty ? d.className.replacingOccurrences(of: ":", with: "") : d.paxClass
    }

    /// The class groups present, in name order (numbers in names sort as numbers).
    static func classGroups(_ drivers: [ResultDriver]) -> [String] {
        Set(drivers.map(classGroup)).filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The list for a view: placed drivers in order, then drivers with no time by car number.
    /// For `.class`, only the drivers of `group`, ranked on PAX time when any of them has a PAX
    /// class. FUN drivers have no PAX place.
    static func rows(_ drivers: [ResultDriver], view: ResultsView, group: String = "") -> [ResultRow] {
        var members = drivers
        var paxTimes = view == .pax
        if view == .class {
            members = drivers.filter { classGroup(of: $0) == group }
            paxTimes = members.contains { !$0.paxClass.isEmpty }
        }
        if view == .pax { members = members.filter { !$0.isFun } }
        let rows = members.map { d -> ResultRow in
            switch view {
            case .pax:
                ResultRow(driver: d, rank: d.rankPax, timeMs: d.bestPaxMs, gapMs: d.diffPaxMs, gapPrevMs: d.diffPrevPaxMs)
            case .class:
                ResultRow(driver: d, rank: d.rankClass, timeMs: paxTimes ? d.bestPaxMs : d.bestMs,
                          gapMs: d.diffClassMs, gapPrevMs: d.diffPrevClassMs)
            case .overall, .runs:
                ResultRow(driver: d, rank: d.rankOverall, timeMs: d.bestMs, gapMs: d.diffOverallMs, gapPrevMs: d.diffPrevOverallMs)
            }
        }
        return rows.sorted(by: placedFirst)
    }

    private static func placedFirst(_ a: ResultRow, _ b: ResultRow) -> Bool {
        let ra = a.rank > 0 ? a.rank : Int.max, rb = b.rank > 0 ? b.rank : Int.max
        if ra != rb { return ra < rb }
        let byNumber = a.driver.carNumber.localizedStandardCompare(b.driver.carNumber)
        if byNumber != .orderedSame { return byNumber == .orderedAscending }
        return a.driver.id < b.driver.id
    }

    /// Finished runs, newest first.
    static func recentRuns(_ runs: [ResultRun], limit: Int = 100) -> [ResultRun] {
        Array(runs.filter(\.isFinished).sorted { a, b in
            let fa = a.finishedAt ?? 0, fb = b.finishedAt ?? 0
            return fa != fb ? fa > fb : a.runNumber > b.runNumber
        }.prefix(limit))
    }

    /// A driver's finished runs, in their order.
    static func runs(of driverId: Int, in runs: [ResultRun]) -> [ResultRun] {
        runs.filter { $0.participantId == driverId && $0.isFinished }.sorted {
            $0.driverRunNumber != $1.driverRunNumber ? $0.driverRunNumber < $1.driverRunNumber : $0.runNumber < $1.runNumber
        }
    }

    /// Drivers whose name contains the text, or whose car number is exactly it.
    static func search(_ rows: [ResultRow], _ text: String) -> [ResultRow] {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return rows }
        return rows.filter { matches($0.driver, q) }
    }

    /// The driver's name contains the text, or their car number or class is exactly it.
    static func matches(_ d: ResultDriver, _ text: String) -> Bool {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return d.carNumber.caseInsensitiveCompare(q) == .orderedSame
            || d.name.localizedCaseInsensitiveContains(q)
            || d.className.caseInsensitiveCompare(q) == .orderedSame
    }

    // MARK: - Multi-day events

    /// The day a list of drivers is for, when they carry combined results (day 2 or later of a
    /// multi-day event): each driver has one best per day so far. 0 for a one-day event or day 1.
    static func combinedDay(_ drivers: [ResultDriver]) -> Int {
        let day = drivers.map(\.dayBestMs.count).max() ?? 0
        return day >= 2 ? day : 0
    }

    /// The combined results for a view, as RM placed them: placed drivers in order, then the
    /// unplaced by how many days they have a time on, then their partial total, then car number.
    /// `notBack` are earlier days' drivers who didn't come back (live only); they have no place.
    static func combinedRows(
        today: [ResultDriver], notBack: [ResultDriver], day: Int, view: ResultsView, group: String = ""
    ) -> [CombinedRow] {
        // A driver who registered later today is back (entry ids are unique across days).
        let back = Set(today.compactMap(\.previousDayId))
        let gone = notBack.filter { !back.contains($0.id) }
        var members = today.map { ($0, day) } + gone.map { ($0, $0.lastDay ?? 1) }
        var paxTimes = view == .pax
        if view == .class {
            members = members.filter { classGroup(of: $0.0) == group }
            paxTimes = members.contains { !$0.0.paxClass.isEmpty }
        }
        if view == .pax { members = members.filter { !$0.0.isFun } }
        let rows = members.map { d, lastDay -> CombinedRow in
            let bests = paxTimes ? d.dayBestPaxMs : d.dayBestMs
            // A driver who didn't come back has only their own days' bests (day 1: the day's best).
            let own = bests.isEmpty && lastDay == 1 ? [paxTimes ? d.bestPaxMs : d.bestMs] : bests
            let dayBests = (0..<day).map { $0 < own.count && $0 < lastDay ? max(0, own[$0]) : 0 }
            let here = lastDay == day
            var place = (0, 0, 0)
            if here {
                switch view {
                case .pax: place = (d.rankCombinedPax, d.diffCombinedPaxMs, d.diffPrevCombinedPaxMs)
                case .class: place = (d.rankCombinedClass, d.diffCombinedClassMs, d.diffPrevCombinedClassMs)
                case .overall, .runs: place = (d.rankCombinedOverall, d.diffCombinedOverallMs, d.diffPrevCombinedOverallMs)
                }
            }
            return CombinedRow(
                driver: d, rank: place.0, timeMs: here ? (paxTimes ? d.combinedPaxMs : d.combinedMs) : 0,
                gapMs: place.1, gapPrevMs: place.2, dayBests: dayBests, lastDay: lastDay, day: day,
                isClassList: view == .class)
        }
        return rows.sorted { a, b in
            let ra = a.rank > 0 ? a.rank : Int.max, rb = b.rank > 0 ? b.rank : Int.max
            if ra != rb { return ra < rb }
            if a.daysWithTime != b.daysWithTime { return a.daysWithTime > b.daysWithTime }
            if a.partialMs != b.partialMs { return a.partialMs < b.partialMs }
            let byNumber = a.driver.carNumber.localizedStandardCompare(b.driver.carNumber)
            if byNumber != .orderedSame { return byNumber == .orderedAscending }
            return a.id < b.id
        }
    }

    /// The class groups on a combined board: today's drivers' and those who didn't come back.
    static func combinedClassGroups(today: [ResultDriver], notBack: [ResultDriver]) -> [String] {
        classGroups(today + notBack)
    }

    /// Season points as RM shows them: points × 1000, with up to three decimals and no
    /// trailing zeros (`98.5`, `100`).
    static func points(_ e3: Int) -> String {
        let whole = e3 / 1000, rest = abs(e3 % 1000)
        guard rest != 0 else { return String(whole) }
        var decimals = String(rest)
        decimals = String(repeating: "0", count: 3 - decimals.count) + decimals
        while decimals.hasSuffix("0") { decimals.removeLast() }
        return "\(e3 < 0 && whole == 0 ? "-" : "")\(whole).\(decimals)"
    }
}

/// One line of a multi-day event's combined results.
struct CombinedRow: Identifiable, Hashable, Sendable {
    let driver: ResultDriver
    /// 0 when RM gave no combined place (missing a day, or didn't come back).
    let rank: Int
    /// The combined time this list ranks on; 0 when there's none.
    let timeMs: Int
    let gapMs: Int
    let gapPrevMs: Int
    /// The best of each day from day 1 to this one (0 = no time or not entered).
    let dayBests: [Int]
    /// The last day they drove: this one, or an earlier one for a driver who didn't come back.
    let lastDay: Int
    /// The day shown.
    let day: Int
    /// On a class list, where a driver who changed class has no place.
    var isClassList = false

    /// Unique on the board: an earlier day's entry is another event's.
    var id: String { "d\(lastDay)-\(driver.id)" }
    var cameBack: Bool { lastDay == day }
    var daysWithTime: Int { dayBests.filter { $0 > 0 }.count }
    var partialMs: Int { dayBests.reduce(0, +) }
    /// Changed class during the event: no combined class place.
    var classChanged: Bool { driver.combinedFlags & 1 != 0 }

    /// Why there's no combined place: "Day 1 only", "No time on day 1", or nil.
    var note: String? {
        if !cameBack { return lastDay == 1 ? "Day 1 only" : "Days 1–\(lastDay) only" }
        if isClassList, classChanged { return "Changed class, no combined place" }
        let missing = dayBests.indices.filter { dayBests[$0] == 0 }.map { $0 + 1 }
        guard !missing.isEmpty else { return nil }
        let days = missing.map(String.init).joined(separator: ", ")
        return "No time on day\(missing.count == 1 ? "" : "s") \(days)"
    }
}
