// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// The Results tab. On a wide screen (iPad, iPhone Duo open) the list of clubs and today's events
/// stays on the left and what's picked shows beside it; on a phone, or iPhone Duo closed, the same
/// split view collapses into one stack. It is one view for both, so folding or unfolding an iPhone
/// Duo keeps the club, the event and how far in the person went.
struct ResultsTab: View {
    @State private var selection: ResultsRoute?
    /// What was opened from the picked club or event (an event, the standings).
    @State private var path: [ResultsRoute] = []
    @State private var favorites = FavoriteClubs.load()
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationSplitView {
            ResultsHomeView(selection: $selection, favorites: $favorites, local: app.localResults)
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    if let selection {
                        destination(selection)
                            // Another club or event is a new screen, not the old one with its
                            // loaded list.
                            .id(selection)
                    } else {
                        ContentUnavailableView(
                            "Pick a club or an event", systemImage: "list.number",
                            description: Text("Results and standings show here."))
                    }
                }
                .navigationDestination(for: ResultsRoute.self) { destination($0) }
            }
        }
        .onChange(of: selection) { _, _ in path = [] }
        // At an event, the tab opens on that event's results from its RM: someone at the event
        // wants this event, and live.axti.me may be out of reach or behind. Leaving the event
        // (another event, or back to Connect) drops it.
        .onChange(of: app.localResults?.key, initial: true) { old, new in
            let showingLocal: Bool
            if case .local = selection { showingLocal = true } else { showingLocal = false }
            // Only today's event: one opened from the club's list to look at may be an old one.
            if let local = app.localResults, local.event.isLive, selection == nil || showingLocal || old == nil {
                if selection != .local(local) { selection = .local(local) }
            } else if new == nil, showingLocal {
                selection = nil
            }
        }
        .onChange(of: favorites) { _, list in FavoriteClubs.save(list) }
    }

    @ViewBuilder private func destination(_ route: ResultsRoute) -> some View {
        switch route {
        case .club(let club): ClubResultsView(club: club, favorites: $favorites)
        case .event(let link): EventResultsView(link: link)
        case .local(let local): EventResultsView(local: local)
        case .standings(let club): StandingsView(club: club)
        }
    }
}
