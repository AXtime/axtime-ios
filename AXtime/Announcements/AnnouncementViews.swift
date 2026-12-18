// SPDX-License-Identifier: MPL-2.0
import SwiftUI

extension View {
    /// Shows the event's announcements on top of the screen until their time is up or they're
    /// closed, with a haptic when one comes in.
    /// - Parameter listButton: a button in the bar for the day's messages, to read one again after
    ///   closing it. Results has a row for that.
    func announcements(_ feed: AnnouncementFeed, listButton: Bool = true) -> some View {
        modifier(AnnouncementsOnTop(feed: feed, listButton: listButton))
    }
}

private struct AnnouncementsOnTop: ViewModifier {
    let feed: AnnouncementFeed
    let listButton: Bool
    private let closed = ClosedAnnouncements.shared
    @State private var listShown = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                // Looks again now and then, so a message goes away when its time is up.
                TimelineView(.periodic(from: .now, by: 10)) { context in
                    let news = feed.news(at: context.date, closed: closed.ids)
                    if let newest = news.first {
                        AnnouncementBanner(
                            announcement: newest, more: news.count - 1,
                            open: { listShown = true }, close: { closed.close(newest) })
                    }
                }
            }
            .toolbar {
                // Beside Back: the other side is full on some screens.
                if listButton, !feed.recent(at: Date()).isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { listShown = true } label: { Label("Announcements", systemImage: "megaphone") }
                            .accessibilityIdentifier("announcementsList")
                    }
                }
            }
            .sensoryFeedback(.warning, trigger: feed.arrived) { _, new in new != nil }
            .onChange(of: feed.arrived) { _, new in
                if let new { AccessibilityNotification.Announcement(new.spoken).post() }
            }
            .sheet(isPresented: $listShown) { AnnouncementsList(feed: feed) }
    }
}

private extension Announcement {
    /// "Blue: Head to grid"
    var spoken: String { [runGroup?.name, text].compactMap(\.self).joined(separator: ": ") }
}

/// The newest message. One at a time, so a small screen keeps its room; a tap lists them all.
private struct AnnouncementBanner: View {
    let announcement: Announcement
    let more: Int
    let open: () -> Void
    let close: () -> Void
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Short screens leave less room; the whole message is in the list.
    private var lines: Int { heightClass == .compact ? 1 : 4 }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 10) {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: "megaphone.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        AnnouncementText(announcement: announcement).lineLimit(lines)
                        if more > 0 { Text("\(more) more").font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 12)
                .padding(.vertical, 10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows every announcement")
            .accessibilityIdentifier("announcement")
            Button(action: close) {
                Image(systemName: "xmark").font(.body.bold()).frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Close announcement")
            .accessibilityIdentifier("closeAnnouncement")
        }
        // Larger than this, a long message would be three words and a "…"; the list has no limit.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.orange, lineWidth: 1.5) }
        .padding(.horizontal)
        .padding(.vertical, 4)
    }
}

/// The message, with its run group's colour and name first when it's for one group.
private struct AnnouncementText: View {
    let announcement: Announcement

    var body: some View {
        if let group = announcement.runGroup {
            Text("\(Text(Image(systemName: "circle.fill")).foregroundStyle(Color(hex: group.color))) \(Text(group.name + ":").bold()) \(announcement.text)")
                .accessibilityLabel(announcement.spoken)
        } else {
            Text(announcement.text)
        }
    }
}

/// Every message of the last day, with when it was sent.
struct AnnouncementsList: View {
    let feed: AnnouncementFeed
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(feed.recent(at: Date())) { announcement in
                VStack(alignment: .leading, spacing: 4) {
                    AnnouncementText(announcement: announcement)
                    Text(feed.sent(announcement), style: .time).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            .overlay {
                // The last one was removed while the list was open.
                if feed.recent(at: Date()).isEmpty {
                    ContentUnavailableView("No announcements", systemImage: "megaphone")
                }
            }
            .navigationTitle("Announcements")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
