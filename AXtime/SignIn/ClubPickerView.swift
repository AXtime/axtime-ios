// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Picks the club when the server hosts more than one: the club running today's live event
/// first, then the rest by name.
struct ClubPickerView: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            ForEach(sortedClubs) { club in
                let isLive = club.id == model.liveClubId
                NavigationLink(value: Route.events(club)) {
                    HStack {
                        Text(club.name).font(.headline)
                        if isLive { LiveEventMark() }
                    }
                }
                .accessibilityLabel(isLive ? "\(club.name), live event today" : club.name)
            }
        }
        .overlay {
            if loading && model.clubs.isEmpty { ProgressView() }
            else if model.clubs.isEmpty && error == nil {
                ContentUnavailableView(
                    "No clubs", systemImage: "person.3",
                    description: Text("This server has no clubs yet. Set one up in AXti.me RM first."))
            }
        }
        .navigationTitle("Choose the club")
        .refreshable { await load() }
        // Connecting just read the list; read it again only if that failed (or after a resume).
        .task { if model.clubs.isEmpty { await load() } }
    }

    private var sortedClubs: [Club] {
        model.clubs.sorted { a, b in
            let aLive = a.id == model.liveClubId, bLive = b.id == model.liveClubId
            if aLive != bLive { return aLive }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            try await model.reloadClubs()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The green LIVE mark beside today's live event and its club.
struct LiveEventMark: View {
    var body: some View {
        Text("LIVE")
            .font(.caption.bold())
            .padding(.horizontal, 6)
            .background(.green, in: .capsule)
            .foregroundStyle(.white)
    }
}
