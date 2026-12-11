// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Picks the event: today's live event first, then the rest by date, grouped by club.
struct EventPickerView: View {
    @Environment(AppModel.self) private var model
    @State private var groups: [(club: Club, events: [Event])] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            ForEach(groups, id: \.club.id) { group in
                Section(group.club.name) {
                    ForEach(group.events) { event in
                        NavigationLink(value: Route.roles(event)) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(event.name).font(.headline)
                                    if event.isLive {
                                        Text("LIVE")
                                            .font(.caption.bold())
                                            .padding(.horizontal, 6)
                                            .background(.green, in: .capsule)
                                            .foregroundStyle(.white)
                                    }
                                }
                                Text(event.date).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if loading { ProgressView() }
            else if groups.isEmpty && error == nil {
                ContentUnavailableView("No events", systemImage: "calendar", description: Text("This server has no events yet."))
            }
        }
        .navigationTitle("Choose the event")
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        defer { loading = false }
        do {
            var result: [(club: Club, events: [Event])] = []
            for club in try await client.clubs() {
                let events = try await client.events(clubId: club.id)
                    .sorted { ($0.isLive ? 1 : 0, $0.date) > ($1.isLive ? 1 : 0, $1.date) }
                if !events.isEmpty { result.append((club, events)) }
            }
            // The club running today's live event comes first.
            groups = result.sorted { a, b in
                (a.events.first?.isLive ?? false) && !(b.events.first?.isLive ?? false)
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
