// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Opens Tech inspection for an event once signed in, and keeps the screen awake while it's open.
struct TechScreen: View {
    let event: Event
    @Environment(AppModel.self) private var app
    @State private var model: TechModel?
    @State private var photos: CarPhotos?

    var body: some View {
        Group {
            if let model {
                TechView(model: model)
                    .announcements(model.link.announcements)
                    .carPhotos(app.hasCarPhotos(event) ? photos : nil, entries: model.entries)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            // Kept by the app while the screen is on the path, so a fold or the camera covering
            // it doesn't start it over (ScreenModels).
            let route = Route.tech(event)
            model = app.screens.model(for: route) {
                guard let client = app.client else { return nil }
                let tech = TechModel(
                    event: event, reader: client, realtime: SocketIOClient(baseURL: client.baseURL),
                    codes: app.entryCodes,
                    store: TechStore(server: client.baseURL, eventId: event.id),
                    send: { try await client.send($0) })
                tech.link.announcementsOf = app.announcements(of: event)
                tech.start()
                return tech
            }
            photos = app.screens.model(for: route) { app.carPhotos(for: event, canEdit: true) }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // Again whenever the Wi-Fi is back: an admin may have turned photos on meanwhile.
        .task(id: model?.isLive) { await app.refreshPhotoClubs() }
    }
}

/// Find a car, pass it or fail it with a note, and see who's still waiting.
struct TechView: View {
    /// Entries just added or changed (checked in, teched, paid, fixed), here or at another
    /// desk, glow for a moment. Searching and filtering light nothing.
    @State private var lights = Highlights<Int>()
    @Bindable var model: TechModel
    @Environment(CarPhotos.self) private var photos: CarPhotos?
    @State private var failing: Entry?
    @State private var scanning = false
    /// Short (iPhone Duo closed in landscape, a phone on its side): a slimmer header leaves room
    /// for the cars.
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    // Short screens: the count and the filter on one line, leaving room for the rows.
                    let short = heightClass == .compact
                    let header = short ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    header {
                        Text("\(model.passedCount) of \(model.shown.count) passed")
                            .font(short ? .headline : .title3.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if !short {
                            ProgressView(value: Double(model.passedCount), total: Double(max(model.shown.count, 1)))
                        }
                        Picker("Show", selection: $model.filter) {
                            ForEach(TechModel.Filter.allCases) { f in
                                Text(label(for: f)).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    if model.outbox.needsSignIn {
                        Label(
                            "Your sign-in ended. Go back and sign in with the PIN to send \(model.outbox.waiting.count) saved result\(model.outbox.waiting.count == 1 ? "" : "s").",
                            systemImage: "lock.fill"
                        )
                        .foregroundStyle(.red)
                    } else if !model.isLive {
                        OfflineNote(syncedAt: model.syncedAt, unsent: model.outbox.waiting.count)
                    }
                    if let problem = model.problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    if let notice = model.scanNotice {
                        ScanNoticeLabel(notice: notice)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                if model.list.isEmpty {
                    Text(emptyText).foregroundStyle(.secondary)
                }
                ForEach(model.list) { entry in
                    TechRow(model: model, entry: entry, failing: $failing)
                        .highlightedRow(lights.lit.contains(entry.id))
                }
            }
        }
        .listStyle(.insetGrouped)
        .onChange(of: model.entries, initial: true) { _, entries in lights.update(entries) }
        // Always on top: where iOS puts it by itself, the hidden tab bar takes it along on iPhone.
        .searchable(text: $model.search, placement: .navigationBarDrawer(displayMode: .always), prompt: model.canScan ? "Number, name or label" : "Number, name or car")
        .onSubmit(of: .search) { model.submitSearch() }
        .refreshable { await model.refresh() }
        .navigationTitle("Tech")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { LiveBadge(isLive: model.isLive, waiting: model.outbox.waiting.count + (photos?.waitingCount ?? 0)) }
            if model.canScan {
                ToolbarItem(placement: .topBarTrailing) { ScanLabelButton { scanning = true } }
            }
        }
        .sensoryFeedback(.success, trigger: model.taps)
        .sensoryFeedback(.error, trigger: model.refusals)
        .carLabelScanner(isPresented: $scanning) { text in Task { await model.scan(text) } }
        .sheet(item: $failing) { entry in
            FailSheet(entry: entry) { note in model.fail(entry, note: note) }
        }
        .alert(
            "Not saved",
            isPresented: Binding(
                get: { model.outbox.lastRefusal != nil },
                set: { if !$0 { model.outbox.lastRefusal = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.outbox.lastRefusal ?? "")
        }
    }

    private func label(for filter: TechModel.Filter) -> String {
        switch filter {
        case .waiting: "Waiting (\(model.waitingCount))"
        case .passed: "Passed (\(model.passedCount))"
        case .all: "All"
        }
    }

    private var emptyText: String {
        if !model.search.isEmpty { return "No car matches “\(model.search)”." }
        switch model.filter {
        case .waiting: return "Everyone has passed tech."
        case .passed: return "No cars have passed yet."
        case .all: return "No entries yet."
        }
    }
}

private struct TechRow: View {
    let model: TechModel
    let entry: Entry
    @Binding var failing: Entry?
    /// Short screens: a smaller car number, so more than one car shows.
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        let passed = entry.teched == true
        let failed = TechModel.failed(entry)
        VStack(alignment: .leading, spacing: 10) {
            CarNumberRow(number: entry.carNumber, size: heightClass == .compact ? 26 : 34, minNumberWidth: 76) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.headline)
                    Text([entry.className, entry.car].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if entry.checkedIn == false {
                        Text("Not checked in").font(.caption.bold()).foregroundStyle(.orange)
                    }
                }
            } trailing: {
                VStack(alignment: .trailing, spacing: 6) {
                    if model.isWaiting(entry) {
                        Label("Waiting", systemImage: "clock").labelStyle(.tight)
                            .font(.caption.bold()).foregroundStyle(.orange)
                    }
                    CarPhotoSpot(entry: entry)
                }
            }
            if let note = entry.techNote, !note.isEmpty {
                Label(note, systemImage: failed ? "xmark.octagon.fill" : "note.text")
                    .labelStyle(.tight)
                    .font(.subheadline)
                    .foregroundStyle(failed ? .red : .secondary)
            }
            // The buttons side by side when they fit, else one under the other.
            if passed {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        passedBadge
                        Spacer(minLength: 8)
                        undoButton(fill: false)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        passedBadge
                        undoButton(fill: true)
                    }
                }
                // Not half an iPad or an open iPhone Duo wide.
                .frame(maxWidth: 680, alignment: .leading)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        passButton
                        failButton(failed: failed)
                    }
                    VStack(spacing: 10) {
                        passButton
                        failButton(failed: failed)
                    }
                }
                // Not half an iPad or an open iPhone Duo wide.
                .frame(maxWidth: 680, alignment: .leading)
            }
        }
        .padding(.vertical, 6)
    }

    private var passedBadge: some View {
        Label("Passed", systemImage: "checkmark.seal.fill")
            .labelStyle(.tight)
            .font(.headline)
            .foregroundStyle(.green)
            .lineLimit(1)
    }

    private func undoButton(fill: Bool) -> some View {
        Button {
            model.clear(entry)
        } label: {
            ActionLabel(title: "Undo", fill: fill)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .accessibilityLabel("Undo pass for car \(entry.carNumber)")
    }

    private var passButton: some View {
        Button {
            model.pass(entry)
        } label: {
            ActionLabel(title: "Pass", systemImage: "checkmark", fill: true)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(.green)
        .controlSize(.large)
        .accessibilityLabel("Pass car \(entry.carNumber)")
    }

    private func failButton(failed: Bool) -> some View {
        Button {
            failing = entry
        } label: {
            ActionLabel(title: failed ? "Change note" : "Fail", systemImage: "xmark", fill: true)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.red)
        .controlSize(.large)
        .accessibilityLabel("Fail car \(entry.carNumber) with a note")
    }
}

/// What has to be fixed before the car can pass.
private struct FailSheet: View {
    let entry: Entry
    let onFail: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var note: String
    @FocusState private var focused: Bool

    init(entry: Entry, onFail: @escaping (String) -> Void) {
        self.entry = entry
        self.onFail = onFail
        _note = State(initialValue: entry.techNote ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("#\(entry.carNumber) \(entry.name)").font(.headline)
                    if !entry.car.isEmpty { Text(entry.car).foregroundStyle(.secondary) }
                }
                Section("What needs fixing") {
                    TextField("e.g. loose battery, no helmet", text: $note, axis: .vertical)
                        .lineLimit(3...6)
                        .focused($focused)
                        .onChange(of: note) { _, new in if new.count > 200 { note = String(new.prefix(200)) } }
                        .accessibilityIdentifier("techNote")
                }
            }
            .navigationTitle("Fail tech")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fail") {
                        onFail(note)
                        dismiss()
                    }
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }
}

/// Out of Wi-Fi range: keep going, results are saved and sent once back in range.
private struct OfflineNote: View {
    let syncedAt: Date?
    let unsent: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Offline: keep inspecting", systemImage: "wifi.slash")
                .font(.subheadline.bold())
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.orange)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        let list = syncedAt.map { "List from \($0.formatted(date: .omitted, time: .shortened))." }
            ?? "No list saved yet: connect once at the trailer."
        let results = unsent == 0
            ? "Results are saved on this device."
            : "\(unsent) result\(unsent == 1 ? "" : "s") saved here, sent when you’re back on Wi-Fi."
        return "\(list) \(results)"
    }
}
