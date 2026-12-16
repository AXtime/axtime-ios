// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Picks one of a club's events: today's live event first, then the rest, newest first.
struct EventPickerView: View {
    let club: Club
    @Environment(AppModel.self) private var model
    @State private var events: [Event] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            ForEach(events) { event in
                NavigationLink(value: Route.roles(event)) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(event.name).font(.headline)
                            if event.isLive { LiveEventMark() }
                        }
                        Text(event.date).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .overlay {
            if loading { ProgressView() }
            else if events.isEmpty && error == nil {
                ContentUnavailableView("No events", systemImage: "calendar", description: Text("\(club.name) has no events yet."))
            }
        }
        .navigationTitle(club.name)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        defer { loading = false }
        do {
            events = try await client.events(clubId: club.id)
                .sorted { ($0.isLive ? 1 : 0, $0.date) > ($1.isLive ? 1 : 0, $1.date) }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
