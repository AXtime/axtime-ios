// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Opens the Car Queuer for an event once signed in, and keeps the screen awake while it's open.
struct CarQueuerScreen: View {
    let event: Event
    @Environment(AppModel.self) private var app
    @State private var model: CarQueuerModel?
    @State private var photos: CarPhotos?

    var body: some View {
        Group {
            if let model {
                CarQueuerView(model: model)
                    .announcements(model.link.announcements)
                    .carPhotos(app.hasCarPhotos(event) ? photos : nil, entries: model.entries)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            // Kept by the app while the screen is on the path, so a fold or the camera covering
            // it doesn't start it over (ScreenModels).
            let route = Route.carQueuer(event)
            model = app.screens.model(for: route) {
                guard let client = app.client else { return nil }
                let queuer = CarQueuerModel(
                    event: event, reader: client, realtime: SocketIOClient(baseURL: client.baseURL),
                    codes: app.entryCodes, canOverride: { app.permissions.contains("timing.manage") },
                    send: { try await client.send($0) })
                queuer.link.announcementsOf = app.announcements(of: event)
                queuer.start()
                return queuer
            }
            photos = app.screens.model(for: route) { app.carPhotos(for: event, canEdit: false) }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // Again whenever the Wi-Fi is back: an admin may have turned photos on meanwhile.
        .task(id: model?.isLive) { await app.refreshPhotoClubs() }
    }
}

/// Find a car by number (number pad, or the keyboard for names) and queue it; the queue beside it
/// shows the line, front or back on top as this device prefers, then who's on course, with drag
/// (or the arrows) to reorder and a button to take a car out. Where the
/// screen is wide enough (iPad, iPhone Duo open in landscape) the search and the queue sit side
/// by side; otherwise the search results cover the queue while typing.
struct CarQueuerView: View {
    /// Cars just added, or whose spot changed (in line, next up, on course), glow for a moment.
    /// Cars that only moved up as the front went on course don't: that's every car, every time.
    @State private var lights = Highlights<Int>()
    @Bindable var model: CarQueuerModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The screen's width, which sizes the search column (`CarQueuerLayout`).
    @State private var width: Double = 0
    /// Side by side or stacked, nil until the width is measured. Kept apart from `width` so it
    /// only flips past a margin: turning an open iPhone Duo hung, flipping on every frame.
    @State private var sideBySideState: Bool?
    @FocusState private var searching: Bool
    @State private var scanning = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("AXtimeQueueOrder") private var order: QueueOrder = .frontFirst

    var body: some View {
        let largeText = typeSize.isAccessibilitySize
        let sideBySide = sideBySideState ?? (sizeClass == .regular && !largeText)
        let searchWidth: CGFloat? = sideBySide ? CGFloat(CarQueuerLayout.searchColumnWidth(for: width)) : nil
        // One set of views in either layout (AnyLayout), so turning an open iPhone Duo or
        // resizing an iPad window keeps the typed search, the keyboard and the queue's scroll.
        let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            VStack(spacing: 0) {
                searchBar
                // The keyboard replaces the pad while the search box has it (names, letters).
                if !searching { numberPad(columns: sideBySide ? 3 : 6) }
                // Stacked, the search results cover the queue only while typing.
                if sideBySide || !model.search.isEmpty {
                    results(stacked: CarQueuerLayout.stackedResults(columnWidth: Double(searchWidth ?? width)))
                }
            }
            .frame(width: searchWidth)
            .background(Color(.systemGroupedBackground))
            if sideBySide { Divider() }
            if sideBySide || model.search.isEmpty { queueList }
        }
        .onGeometryChange(for: Double.self) { Double($0.size.width).rounded() } action: { new in
            width = new
            let side = CarQueuerLayout.sideBySide(width: new, was: sideBySideState, largeText: largeText)
            if side != sideBySideState { sideBySideState = side }
        }
        .onChange(of: largeText) { _, large in
            sideBySideState = CarQueuerLayout.sideBySide(width: width, was: nil, largeText: large)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Car Queuer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { LiveBadge(isLive: model.isLive, waiting: model.outbox.waiting.count) }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: model.taps)
        .sensoryFeedback(.error, trigger: model.refusals)
        .carLabelScanner(isPresented: $scanning) { text in Task { await model.scan(text) } }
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
        // Not while the camera sheet is closing after a scan: SwiftUI would drop the alert.
        .alert(
            "Queue #\(model.askingToOverride?.carNumber ?? "") anyway?",
            isPresented: Binding(
                get: { model.askingToOverride != nil && !scanning },
                set: { if !$0 { model.askingToOverride = nil } }),
            presenting: model.askingToOverride
        ) { entry in
            Button("Queue anyway") { model.queueAnyway(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(model.block(for: entry)?.message ?? "")
        }
        .alert(
            "Queue #\(model.askingOutOfGroup?.carNumber ?? "") anyway?",
            isPresented: Binding(
                get: { model.askingOutOfGroup != nil && !scanning },
                set: { if !$0 { model.askingOutOfGroup = nil } }),
            presenting: model.askingOutOfGroup
        ) { entry in
            Button("Queue anyway") { model.queueOutOfGroup(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(outOfGroupMessage(entry))
        }
    }

    private func outOfGroupMessage(_ entry: Entry) -> String {
        let theirs = model.otherGroup(of: entry)?.name ?? "another"
        guard let running = model.runningGroup else { return "\(entry.name) is in the \(theirs) group." }
        return "\(entry.name) is in the \(theirs) group, but \(running.name) is running."
    }

    /// What's on course now, so the queuer knows which cars belong in line.
    @ViewBuilder private var nowRunning: some View {
        if let session = model.event.currentSession {
            let group = model.runningGroup
            HStack(spacing: 6) {
                Text("Session \(session)")
                if let group {
                    Text("·").foregroundStyle(.secondary)
                    Circle()
                        .fill(Color(hex: group.color))
                        .overlay(Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 1))
                        .frame(width: 12, height: 12)
                    Text(group.name)
                }
            }
            .font(.subheadline.bold())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(group.map { "Running now: session \(session), \($0.name) group" }
                ?? "Running now: session \(session)")
            .accessibilityIdentifier("queueNowRunning")
        }
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            nowRunning
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Number or name", text: $model.search)
                    .font(.title2.monospacedDigit())
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .focused($searching)
                    .onSubmit {
                        model.addFromSearch()
                        searching = true
                    }
                    .onChange(of: model.search) { old, new in
                        if old.isEmpty && !new.isEmpty { model.searchStarted() }
                    }
                    .accessibilityIdentifier("queueSearch")
                if !model.search.isEmpty {
                    Button {
                        model.search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title2)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
                }
                if model.canScan {
                    ScanLabelButton { scanning = true }
                        .labelStyle(.iconOnly)
                        .font(.title2)
                }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
            // Any larger and the icons leave no room for what's typed.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            } else if let why = model.scanProblem, model.search.isEmpty {
                ScanNoticeLabel(notice: ScanNotice(text: why, ok: false))
            } else if let last = model.lastQueued, model.search.isEmpty {
                Label("Queued #\(last.carNumber) \(last.name)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.subheadline)
            }
        }
        .padding()
    }

    /// Digits, delete and a Return key, so most car numbers need no keyboard. Two rows of six
    /// when stacked, where the queue needs the height; a phone keypad in the side column.
    private func numberPad(columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(columns == 3 ? SearchKey.phonePad : SearchKey.widePad, id: \.self) { key in
                Button {
                    if key == .queue { model.addFromSearch() } else { model.search = key.apply(to: model.search) }
                } label: {
                    keyLabel(key)
                        .frame(maxWidth: .infinity, minHeight: columns == 3 ? 52 : 46)
                        .contentShape(.rect)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .tint(key == .queue ? .accentColor : .primary)
                .disabled((key == .queue || key == .delete) && model.search.isEmpty)
                .accessibilityIdentifier(keyIdentifier(key))
            }
        }
        // As large as the digits fit their keys; the keys are already big targets.
        .dynamicTypeSize(...(columns == 3 ? DynamicTypeSize.accessibility2 : .xxxLarge))
        .frame(maxWidth: columns == 3 ? 420 : 520)
        .padding(.horizontal)
        .padding(.bottom, 12)
    }

    @ViewBuilder private func keyLabel(_ key: SearchKey) -> some View {
        switch key {
        case .digit(let d):
            Text(String(d)).font(.title2.bold().monospacedDigit())
        case .delete:
            Image(systemName: "delete.left").font(.title3.bold()).accessibilityLabel("Delete")
        case .queue:
            Image(systemName: "return").font(.title3.bold()).accessibilityLabel("Queue this car")
        }
    }

    private func keyIdentifier(_ key: SearchKey) -> String {
        switch key {
        case .digit(let d): "queueKey\(d)"
        case .delete: "queueKeyDelete"
        case .queue: "queueKeyQueue"
        }
    }

    @ViewBuilder private func results(stacked: Bool) -> some View {
        if model.search.isEmpty {
            ContentUnavailableView(
                "Type a car number", systemImage: "number",
                description: Text(model.canScan
                    ? "Matching drivers appear here. Tap one to put it at the back of the queue, or scan a car label."
                    : "Matching drivers appear here. Tap one to put it at the back of the queue."))
                .frame(maxHeight: .infinity)
        } else if model.canScan, EntryCode.scanned(in: model.search) != nil {
            ContentUnavailableView(
                "Car label code", systemImage: "qrcode",
                description: Text("Press Return to queue the driver on this label."))
                .frame(maxHeight: .infinity)
        } else if model.matches.isEmpty {
            ContentUnavailableView(
                "No car \(model.search)", systemImage: "car",
                description: Text("Check the number, or try the driver’s name."))
                .frame(maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(model.matches) { entry in
                        EntryButton(model: model, entry: entry, stacked: stacked)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private var queueList: some View {
        ScrollViewReader { proxy in
            queueRows
                // Show the car just queued: it goes at the back, at the bottom of the line (often
                // below the fold) or at its top when the back is shown first.
                .onChange(of: model.line.last?.id) { _, last in
                    guard let last, let queued = model.lastQueued,
                          model.line.last?.participantId == queued.id else { return }
                    withAnimation { proxy.scrollTo(last, anchor: order == .frontFirst ? .bottom : .top) }
                }
        }
    }

    private var queueRows: some View {
        // The line comes first: managing it is the queuer's job. Cars still waiting for RM are
        // at the back, so they sit at whichever end shows the back.
        let line = order.shown(model.line)
        let adding = order.shown(model.adding)
        return List {
            Section {
                if model.line.isEmpty && model.adding.isEmpty {
                    Text("No cars waiting. Search for a car to queue it.").foregroundStyle(.secondary)
                }
                if order == .backFirst { addingRows(adding) }
                ForEach(line) { run in
                    QueueRow(model: model, run: run, spot: model.spot(of: run), order: order)
                        .highlightedRow(lights.lit.contains(run.id))
                }
                .onMove(perform: model.canReorder ? { model.moveInLine(from: $0, to: $1, shownAs: order) } : nil)
                if order == .frontFirst { addingRows(adding) }
            } header: {
                AdaptiveRow {
                    Label("In line (\(model.line.count + model.adding.count))", systemImage: "car.2").labelStyle(.tight)
                    Spacer(minLength: 0)
                    orderMenu
                }
            } footer: {
                Text(model.canReorder
                    ? "Touch and hold a car to drag it to a new place."
                    : "Moving cars waits until your changes reach the timing computer.")
            }

            Section {
                if model.onCourse.isEmpty {
                    Text("No cars on course").foregroundStyle(.secondary)
                }
                // In the same direction as the line: with the back on top, reading down goes from
                // the latest start to the car about to finish.
                ForEach(order.shown(model.onCourse)) { run in
                    QueueRow(model: model, run: run, spot: .onCourse, order: order)
                        .highlightedRow(lights.lit.contains(run.id))
                }
            } header: {
                Label("On course (\(model.onCourse.count))", systemImage: "flag.checkered").labelStyle(.tight)
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await model.reload() }
        .onChange(of: queueChanges, initial: true) { _, now in lights.update(now) }
    }

    /// Each car's run and spot, but not its place in the line.
    private var queueChanges: [Int: Int] {
        Dictionary((model.onCourse + model.line).map { run in
            var h = Hasher()
            h.combine(run)
            h.combine(model.spot(of: run).label)
            return (run.id, h.finalize())
        }, uniquingKeysWith: { a, _ in a })
    }

    private func addingRows(_ adding: [Entry]) -> some View {
        ForEach(adding) { entry in
            AddingRow(entry: entry)
        }
    }

    /// Which end of the line is at the top, kept on this device.
    private var orderMenu: some View {
        Menu {
            Picker("Show at the top", selection: $order) {
                ForEach(QueueOrder.allCases, id: \.self) { Text($0.menuTitle).tag($0) }
            }
        } label: {
            Label(order.headerTitle, systemImage: "arrow.up.arrow.down")
                .labelStyle(.tight)
                .font(.subheadline)
                .textCase(nil)
        }
        .accessibilityLabel("Line order: \(order.menuTitle) on top")
        .accessibilityIdentifier("queueOrder")
    }
}

/// A search result: tap to queue.
private struct EntryButton: View {
    let model: CarQueuerModel
    let entry: Entry
    /// The name under the number, for a narrow column (`CarQueuerLayout.stackedResults`).
    let stacked: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = stacked || typeSize.isAccessibilitySize
        let queued = model.isQueued(entry)
        let other = model.otherGroup(of: entry)
        let block = model.block(for: entry)
        // The photo is beside the button, not in it: it opens large, also for a queued car.
        // In a narrow column (the search beside the queue on iPhone Duo open) the name goes under
        // the number: side by side it was squeezed to two letters a line.
        AdaptiveRow(alignment: stacked ? .top : .center, spacing: stacked ? 10 : 14) {
            queueButton(queued: queued, other: other, block: block, stacked: stacked)
            CarPhotoSpot(entry: entry)
        }
        .padding()
        .frame(maxWidth: .infinity, minHeight: 76)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
    }

    private func queueButton(queued: Bool, other: RunGroup?, block: QueueBlock?, stacked: Bool) -> some View {
        Button {
            model.add(entry)
        } label: {
            Group {
                if stacked {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            number
                            Spacer(minLength: 0)
                            action(queued: queued, block: block)
                        }
                        details(other: other, block: block)
                    }
                } else {
                    HStack(spacing: 10) {
                        number.frame(minWidth: 70, alignment: .leading)
                        details(other: other, block: block)
                        Spacer(minLength: 0)
                        action(queued: queued, block: block)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(queued)
        .accessibilityLabel(
            "Queue car \(entry.carNumber), \(entry.name)\(queued ? ", already queued" : "")\(other.map { ", \($0.name) group" } ?? "")\(block.map { ", \($0.tag)" } ?? "")")
    }

    private var number: some View {
        CarNumber(entry.carNumber, size: 34)
    }

    private func details(other: RunGroup?, block: QueueBlock?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.name).font(.headline)
            Text([entry.className, entry.car].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let other {
                Label("\(other.name) group", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.tight)
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
            }
            if let block {
                Label(block.tag, systemImage: "nosign")
                    .labelStyle(.tight)
                    .font(.caption.bold())
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private func action(queued: Bool, block: QueueBlock?) -> some View {
        if queued {
            Text("Queued").font(.subheadline.bold()).foregroundStyle(.secondary)
        } else if block != nil {
            // Still a button: a tap says why (or asks someone who may override).
            Image(systemName: "nosign").font(.system(size: 30)).foregroundStyle(.red)
        } else {
            Image(systemName: "plus.circle.fill").font(.system(size: 34)).foregroundStyle(.tint)
        }
    }
}

/// A queued car, with its place and (for cars not yet started) buttons to move or remove it.
/// The buttons sit beside the name when there's room and under it when there isn't (iPad
/// portrait, iPhone).
private struct QueueRow: View {
    let model: CarQueuerModel
    let run: Run
    let spot: QueueSpot
    /// Up and down follow the screen: with the back on top, up moves a car toward the back.
    let order: QueueOrder

    var body: some View {
        let group = model.event.runGroup(run.driver?.runGroupId)
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3)
                .fill(group.map { Color(hex: $0.color) } ?? .clear)
                .frame(width: 6)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    who
                    Spacer(minLength: 8)
                    buttons
                }
                VStack(alignment: .leading, spacing: 8) {
                    who
                    buttons
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private var who: some View {
        let driver = run.driver
        return CarNumberRow(
            number: driver?.carNumber ?? "?", size: 30, minNumberWidth: 70, alignment: .center, spread: false
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(driver?.name ?? "Driver #\(run.participantId)").font(.headline).lineLimit(2)
                // Place, class and run on one line when they fit, else one per line (large text).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { details }
                    VStack(alignment: .leading, spacing: 2) { details }
                }
                .lineLimit(1)
            }
        } trailing: {
            if let entry = model.entry(run.participantId) { CarPhotoSpot(entry: entry) }
        }
    }

    @ViewBuilder private var details: some View {
        Text(spot.label)
            .font(.caption.bold())
            .foregroundStyle(spot == .onCourse ? .green : spot == .next ? Color.accentColor : .secondary)
        Text(run.driver?.className ?? "").font(.caption).foregroundStyle(.secondary)
        Text("Run \(run.runNumber)").font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var buttons: some View {
        let number = run.driver?.carNumber ?? ""
        let line = model.line
        let (top, bottom) = order == .frontFirst ? (line.first, line.last) : (line.last, line.first)
        let up = order == .frontFirst ? -1 : 1
        if spot != .onCourse {
            HStack(spacing: 8) {
                RowButton(systemImage: "chevron.up", label: "Move car \(number) up") {
                    model.move(run, by: up)
                }
                .disabled(!model.canReorder || top?.id == run.id)
                RowButton(systemImage: "chevron.down", label: "Move car \(number) down") {
                    model.move(run, by: -up)
                }
                .disabled(!model.canReorder || bottom?.id == run.id)
                RowButton(systemImage: "xmark", label: "Take car \(number) out of the queue", tint: .red) {
                    model.remove(run)
                }
            }
        }
    }
}

/// A car queued here that RM hasn't confirmed yet.
private struct AddingRow: View {
    let entry: Entry

    var body: some View {
        AdaptiveRow(spacing: 12) {
            CarNumber(entry.carNumber, size: 30)
                .frame(minWidth: 76, alignment: .leading)
            Text(entry.name).font(.headline)
            CarPhotoSpot(entry: entry)
            Spacer(minLength: 0)
            Label("Waiting", systemImage: "clock").labelStyle(.tight)
                .font(.caption.bold()).foregroundStyle(.orange)
        }
        .padding(.vertical, 6)
        .opacity(0.7)
    }
}

private struct RowButton: View {
    let systemImage: String
    let label: String
    var tint: Color = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.bold())
                .frame(width: 48, height: 48)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .tint(tint)
        .accessibilityLabel(label)
    }
}

/// Side by side or stacked, from the screen's width rather than the size class: iPhone Duo open
/// in portrait is "regular" yet too narrow for both, and squeezed the queue's buttons under the
/// names.
enum CarQueuerLayout {
    /// Side by side from 700 pt; once side by side, stacked again under 680 pt. The margin
    /// keeps a width that wobbles while the screen turns from flipping the layout back and forth
    /// (that hung the open iPhone Duo), yet turning it back upright (669 pt) stacks again.
    /// The accessibility text sizes need about a full-size iPad's landscape width, with the same
    /// margin.
    static func sideBySide(width: Double, was: Bool?, largeText: Bool = false) -> Bool {
        let enough: Double = largeText ? 1000 : 700
        return width >= (was == true ? enough - 20 : enough)
    }

    /// The search column when side by side: about 35%, 280 to 400 pt, so the queue keeps room
    /// for its move and remove buttons beside the names (an iPad held upright too).
    static func searchColumnWidth(for width: Double) -> Double {
        min(400, max(280, width * 0.35))
    }

    /// Search results put the name under the number in a column narrower than a phone held
    /// upright: the search column beside the queue (iPhone Duo open, iPad), or a small iPhone.
    /// Chosen once for the list, so every row matches and a row doesn't flip when it's queued.
    static func stackedResults(columnWidth: Double) -> Bool {
        columnWidth < 380
    }
}
