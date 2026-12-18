// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Where the results screens go.
enum ResultsRoute: Hashable {
    case club(LiveClub)
    case event(EventLink)
    /// The event from its own RM on the club's Wi-Fi.
    case local(LocalResultsEvent)
    case standings(LiveClub)
}

/// An event on live, by its club's address and its own.
struct EventLink: Hashable {
    let clubURL: URL
    let clubName: String
    let pathId: String
    /// Shown while the event loads.
    let title: String
}

extension EventLink {
    /// From an event's page, `https://<club>.axti.me/e/<pathId>`; nil for any other address.
    init?(page: URL, clubName: String, title: String) {
        let parts = page.pathComponents
        guard parts.count == 3, parts[1] == "e", let scheme = page.scheme, scheme == "https" || scheme == "http",
              var c = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        c.path = "/"
        c.query = nil
        c.fragment = nil
        guard let club = c.url else { return nil }
        self.init(clubURL: club, clubName: clubName, pathId: parts[2], title: title)
    }
}

/// The Results tab's list: the event this app is connected to (from its RM, with no internet),
/// then today's events in every club, starred clubs and every club on live.axti.me. It reads
/// live.axti.me only while it's open; event-day screens never do. A row picks what `ResultsTab`
/// shows beside it (or over it, on a narrow screen).
struct ResultsHomeView: View {
    @Binding var selection: ResultsRoute?
    @Binding var favorites: [LiveClub]
    /// The event of the RM this app is connected to, if any.
    var local: LocalResultsEvent?
    @State private var clubs = CachedResource(key: "clubs-\(LiveSite.cacheTag)") { try await LiveClient(baseURL: LiveSite.platformURL).clubs() }
    @State private var today = CachedResource(key: "today-\(LiveSite.cacheTag)") { try await LiveClient(baseURL: LiveSite.platformURL).today() }
    @State private var search = ""

    var body: some View {
        List(selection: $selection) {
            if let local {
                Section {
                    NavigationLink(value: ResultsRoute.local(local)) {
                        VStack(alignment: .leading, spacing: 2) {
                            AdaptiveRow {
                                Text(local.event.name.isEmpty ? "This event" : local.event.name).font(.headline)
                                if local.event.isLive { LiveEventMark() }
                            }
                            Label("From the event’s timing on the Wi-Fi", systemImage: "antenna.radiowaves.left.and.right")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("localResults")
                } header: {
                    Text(local.event.isLive ? "At this event" : "On the timing computer")
                } footer: {
                    Text("No internet needed. Other clubs and past events come from live.axti.me.")
                }
            }

            if let note = offlineNote {
                Section { ResultsOfflineNote(text: note) }
            }

            if let events = today.value, !events.isEmpty, search.isEmpty {
                Section("Today") {
                    ForEach(events) { event in
                        NavigationLink(value: route(for: event)) {
                            VStack(alignment: .leading, spacing: 2) {
                                AdaptiveRow {
                                    Text(eventTitle(name: event.name, seasonName: event.seasonName, eventNumber: event.eventNumber))
                                        .font(.headline)
                                    LiveEventMark()
                                }
                                Text([event.club.name, event.locationName].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !shownFavorites.isEmpty {
                Section("Starred") {
                    ForEach(shownFavorites) { club in clubRow(club) }
                }
            }

            Section(favorites.isEmpty ? "Clubs" : "All clubs") {
                ForEach(shownClubs) { club in clubRow(club) }
            }
        }
        .overlay {
            if clubs.value == nil {
                if clubs.loading {
                    ProgressView()
                } else if let error = clubs.error {
                    ContentUnavailableView {
                        Label("Can’t load results", systemImage: "wifi.slash")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try again") { Task { await load() } }
                    }
                }
            } else if !search.isEmpty && shownClubs.isEmpty && shownFavorites.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if clubs.value?.isEmpty == true && favorites.isEmpty {
                ContentUnavailableView(
                    "No clubs yet", systemImage: "flag.checkered",
                    description: Text("Clubs show here once they publish results to live.axti.me."))
            }
        }
        // Inset grouped as the other Results lists, also as the split view's sidebar: the sidebar
        // style ran into the right edge on iPhone Duo closed in landscape (the status bar is there).
        .listStyle(.insetGrouped)
        // Always shown: in a narrow split view or after a pick it was otherwise hidden.
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a club")
        .navigationTitle("Results")
        .aboutButton()
        .refreshable { await load() }
        .task { await load() }
    }

    /// Today's event that this app is at opens from its RM, like the row above.
    private func route(for event: LiveTodayEvent) -> ResultsRoute {
        if let local, let url = local.liveURL, url.absoluteString.trimmingSuffix("/") == event.url.absoluteString.trimmingSuffix("/") {
            return .local(local)
        }
        return .event(link(for: event))
    }

    private func load() async {
        async let a: Void = clubs.load()
        async let b: Void = today.load()
        _ = await (a, b)
    }

    private func clubRow(_ club: LiveClub) -> some View {
        NavigationLink(value: ResultsRoute.club(club)) {
            AdaptiveRow {
                Text(club.name)
                if todayClubs.contains(club.slug) { LiveEventMark() }
            }
        }
        .accessibilityLabel(todayClubs.contains(club.slug) ? "\(club.name), event today" : club.name)
    }

    private var todayClubs: Set<String> { Set((today.value ?? []).map(\.club.slug)) }

    private func matches(_ club: LiveClub) -> Bool {
        search.isEmpty || club.name.localizedCaseInsensitiveContains(search)
            || club.shortName.localizedCaseInsensitiveContains(search)
    }

    private var shownFavorites: [LiveClub] { favorites.filter(matches) }

    private var shownClubs: [LiveClub] {
        let starred = Set(favorites.map(\.slug))
        return (clubs.value ?? []).filter { !starred.contains($0.slug) && matches($0) }
    }

    private var offlineNote: String? {
        // Either list shown from its saved copy: the older of the two times.
        let saved = [clubs.error != nil ? clubs.offlineSince : nil, today.error != nil ? today.offlineSince : nil]
            .compactMap { $0 }
        guard let since = saved.min() else { return nil }
        return "Can’t reach live.axti.me. \(since.savedText)."
    }

    private func link(for event: LiveTodayEvent) -> EventLink {
        EventLink(
            clubURL: event.clubURL ?? LiveSite.platformURL, clubName: event.club.name, pathId: event.pathId,
            title: eventTitle(name: event.name, seasonName: event.seasonName, eventNumber: event.eventNumber))
    }
}

/// A club's events, newest first, and its season standings.
struct ClubResultsView: View {
    let club: LiveClub
    @Binding var favorites: [LiveClub]
    @State private var events: CachedResource<[LiveEventSummary]>
    @State private var seasons: CachedResource<[StandingsSeason]>

    init(club: LiveClub, favorites: Binding<[LiveClub]>) {
        self.club = club
        _favorites = favorites
        let client = LiveClient(baseURL: club.url)
        _events = State(initialValue: CachedResource(key: "events-\(club.cacheTag)") { try await client.events() })
        _seasons = State(initialValue: CachedResource(key: "seasons-\(club.cacheTag)") { try await client.standingsSeasons() })
    }

    private var isFavorite: Bool { favorites.contains { $0.slug == club.slug } }

    var body: some View {
        List {
            if events.error != nil, let since = events.offlineSince {
                Section { ResultsOfflineNote(text: "Can’t reach live.axti.me. \(since.savedText).") }
            }
            if let seasons = seasons.value, !seasons.isEmpty {
                Section {
                    NavigationLink(value: ResultsRoute.standings(club)) {
                        Label("Season standings", systemImage: "trophy")
                    }
                }
            }
            Section("Events") {
                ForEach(EventListItem.group(events.value ?? [])) { item in
                    NavigationLink(value: ResultsRoute.event(
                        EventLink(clubURL: club.url, clubName: club.name, pathId: item.event.pathId, title: item.title))
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.headline)
                            Text(item.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            // A multi-day event's line opens its newest day, on the combined results.
                            if let lead = item.event.combinedTop, lead.ms > 0 {
                                Text("Combined lead: #\(lead.carNumber) \(lead.name) · \(ResultsBoard.time(lead.ms))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if events.value == nil {
                if events.loading {
                    ProgressView()
                } else if let error = events.error {
                    ContentUnavailableView("Can’t load events", systemImage: "wifi.slash", description: Text(error))
                }
            } else if events.value?.isEmpty == true {
                ContentUnavailableView(
                    "No events yet", systemImage: "flag.checkered",
                    description: Text("\(club.name) hasn’t published any results."))
            }
        }
        .navigationTitle(club.name)
        .toolbar {
            Button {
                favorites = FavoriteClubs.toggled(club, in: favorites)
            } label: {
                Label(isFavorite ? "Unstar" : "Star", systemImage: isFavorite ? "star.fill" : "star")
            }
            .accessibilityHint("Starred clubs are listed first.")
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        async let a: Void = events.load()
        async let b: Void = seasons.load()
        _ = await (a, b)
    }
}

/// A short note that the screen shows a saved copy.
struct ResultsOfflineNote: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "icloud.slash")
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
