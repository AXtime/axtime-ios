// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// A club's season standings as RM worked them out: Class (by class), PAX, Ladies and Rookie.
struct StandingsView: View {
    let club: LiveClub
    @State private var seasons: CachedResource<[StandingsSeason]>
    @State private var year: Int?
    @State private var standings: CachedResource<SeasonStandings>?
    @State private var board: Board = .class
    @State private var search = ""
    @State private var selected: SeasonStandings.Entry?
    /// The list's width, which decides whether rows show every event's points.
    @State private var listWidth: Double = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    enum Board: String, CaseIterable, Identifiable {
        case `class`, pax, ladies, rookie
        var id: String { rawValue }
        var title: String {
            switch self {
            case .class: "Class"
            case .pax: "PAX"
            case .ladies: "Ladies"
            case .rookie: "Rookie"
            }
        }
    }

    init(club: LiveClub) {
        self.club = club
        let client = LiveClient(baseURL: club.url)
        _seasons = State(initialValue: CachedResource(key: "seasons-\(club.cacheTag)") { try await client.standingsSeasons() })
    }

    var body: some View {
        List {
            Section {
                if let list = seasons.value, list.count > 1 {
                    Picker("Season", selection: $year) {
                        ForEach(list) { Text($0.title).tag(Optional($0.year)) }
                    }
                }
                if boards.count > 1 {
                    Picker("Board", selection: $board) {
                        ForEach(boards) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                if let note = note { ResultsOfflineNote(text: note) }
            }

            if board == .class && search.isEmpty {
                ForEach(classGroups, id: \.self) { key in
                    Section(key.isEmpty ? "No class" : key) {
                        ForEach(entries.filter { $0.classKey == key }, id: \.self) { entryRow($0) }
                    }
                }
            } else {
                Section {
                    ForEach(shown, id: \.self) { entryRow($0) }
                } footer: {
                    if let s = standings?.value, s.season.eventsToQualify > 0 {
                        Text("Drivers need \(s.season.eventsToQualify) events to qualify.")
                    }
                }
            }
        }
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { listWidth = $0 }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Driver or class")
        .overlay { overlay }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload() }
        .task { await loadSeasons() }
        .onChange(of: year) { _, _ in Task { await loadStandings() } }
        .sheet(item: $selected) { entry in
            if let s = standings?.value { StandingsEntrySheet(entry: entry, standings: s) }
        }
    }

    private var title: String {
        if let s = standings?.value { return s.season.name.isEmpty ? "\(s.year) standings" : s.season.name }
        return "Season standings"
    }

    private var note: String? {
        guard let standings, standings.error != nil, let since = standings.offlineSince else { return nil }
        return "Can’t reach live.axti.me. \(since.savedText)."
    }

    private func list(_ board: Board) -> [SeasonStandings.Entry] {
        guard let b = standings?.value?.boards else { return [] }
        switch board {
        case .class: return b.class
        case .pax: return b.pax
        case .ladies: return b.ladies
        case .rookie: return b.rookie
        }
    }

    /// Boards with anyone on them.
    private var boards: [Board] { Board.allCases.filter { !list($0).isEmpty } }

    private var entries: [SeasonStandings.Entry] { list(board) }

    private var classGroups: [String] {
        var seen = Set<String>()
        return entries.map(\.classKey).filter { seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var shown: [SeasonStandings.Entry] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return entries }
        return entries.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.classKey.caseInsensitiveCompare(q) == .orderedSame
        }
    }

    private func entryRow(_ e: SeasonStandings.Entry) -> some View {
        Button {
            selected = e
        } label: {
            // Where the list has room (iPad, iPhone Duo open), every event's points sit in the row,
            // as RM's standings sheet has them. Decided once for the list, so all rows match.
            Group {
                if wide { wideRow(e) } else { narrowRow(e) }
            }
            .accessibilityElement(children: .combine)
        }
        .foregroundStyle(.primary)
    }

    private var wide: Bool {
        ResultsRowLayout.standingsWide(
            width: listWidth, events: standings?.value?.events.count ?? 0, largeText: typeSize.isAccessibilitySize)
    }

    private func narrowRow(_ e: SeasonStandings.Entry) -> some View {
        AdaptiveRow(alignment: .firstTextBaseline, spacing: 12) {
            rank(e)
            VStack(alignment: .leading, spacing: 2) {
                nameAndClass(e)
                eventCount(e)
            }
            Spacer(minLength: 8)
            total(e)
        }
    }

    private func wideRow(_ e: SeasonStandings.Entry) -> some View {
        let events = standings?.value?.events ?? []
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            rank(e)
            VStack(alignment: .leading, spacing: 2) {
                nameAndClass(e)
                eventCount(e)
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            ForEach(Array(events.enumerated()), id: \.offset) { index, event in
                let points = index < e.points.count ? e.points[index] : nil
                let dropped = e.dropped.contains(index)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(points.map(ResultsBoard.points) ?? "–")
                        .font(.subheadline.monospacedDigit())
                        .strikethrough(dropped)
                        .foregroundStyle(dropped || points == nil ? HierarchicalShapeStyle.secondary : .primary)
                    Text("#\(event.eventNumber > 0 ? event.eventNumber : index + 1)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                // Sized to the points, never cut off.
                .fixedSize()
                .frame(minWidth: 52, alignment: .trailing)
            }
            total(e).frame(minWidth: 64, alignment: .trailing)
        }
    }

    private func rank(_ e: SeasonStandings.Entry) -> some View {
        Text(e.rank > 0 ? "\(e.rank)" : "–")
            .font(.headline.monospacedDigit())
            .frame(minWidth: 28, alignment: .trailing)
    }

    private func nameAndClass(_ e: SeasonStandings.Entry) -> some View {
        AdaptiveRow(spacing: 6) {
            Text(e.name)
            if board != .class && !e.classKey.isEmpty {
                Text(e.classKey).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func eventCount(_ e: SeasonStandings.Entry) -> some View {
        Text("\(e.eventCount) event\(e.eventCount == 1 ? "" : "s")\(e.qualified ? "" : " · not qualified yet")")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func total(_ e: SeasonStandings.Entry) -> some View {
        Text(ResultsBoard.points(e.totalWithDropsE3))
            .font(.body.monospacedDigit().weight(.semibold))
    }

    @ViewBuilder private var overlay: some View {
        if seasons.value?.isEmpty == true {
            ContentUnavailableView("No standings yet", systemImage: "trophy", description: Text("\(club.name) hasn’t published season standings."))
        } else if standings?.value == nil {
            if let error = standings?.error ?? seasons.error {
                ContentUnavailableView("Can’t load standings", systemImage: "wifi.slash", description: Text(error))
            } else {
                ProgressView()
            }
        } else if !search.isEmpty && shown.isEmpty {
            ContentUnavailableView.search(text: search)
        }
    }

    private func loadSeasons() async {
        await seasons.load()
        if year == nil { year = seasons.value?.first?.year }
        // The newest season is picked once its list is in; `onChange(of: year)` loads it.
    }

    private func loadStandings() async {
        guard let year else { return }
        let client = LiveClient(baseURL: club.url)
        let resource = CachedResource(key: "standings-\(club.cacheTag)-\(year)") { try await client.standings(year: year) }
        standings = resource
        await resource.load()
        if !boards.contains(board), let first = boards.first { board = first }
    }

    private func reload() async {
        if year == nil {
            // The first read of the seasons failed: picking one loads its standings.
            await loadSeasons()
        } else {
            await seasons.load()
            await standings?.load()
        }
    }
}

extension SeasonStandings.Entry: Identifiable {
    var id: String { "\(classKey)|\(name)|\(rank)" }
}

/// A driver's season, event by event, from a tap on their row.
struct StandingsEntrySheet: View {
    let entry: SeasonStandings.Entry
    let standings: SeasonStandings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Place", value: entry.rank > 0 ? "\(entry.rank)" : "–")
                    if let prior = entry.priorRank, prior > 0 {
                        LabeledContent("Before the last event", value: "\(prior)")
                    }
                    LabeledContent("Points", value: ResultsBoard.points(entry.totalWithDropsE3))
                    if entry.totalE3 != entry.totalWithDropsE3 {
                        LabeledContent("Before drops", value: ResultsBoard.points(entry.totalE3))
                    }
                    LabeledContent("Events", value: "\(entry.eventCount)")
                }
                Section("Events") {
                    ForEach(Array(standings.events.enumerated()), id: \.offset) { index, event in
                        let points = index < entry.points.count ? entry.points[index] : nil
                        let dropped = entry.dropped.contains(index)
                        LabeledContent {
                            Text(points.map(ResultsBoard.points) ?? "–")
                                .monospacedDigit()
                                .strikethrough(dropped)
                                .foregroundStyle(dropped ? HierarchicalShapeStyle.secondary : .primary)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.name.isEmpty ? "Event \(event.eventNumber)" : event.name)
                                Text(event.date + (dropped ? " · dropped" : "")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
