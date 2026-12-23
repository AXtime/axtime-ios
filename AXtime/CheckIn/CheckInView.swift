// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Opens registration check-in for an event once signed in (Registrar or Worker Check-in PIN),
/// and keeps the screen awake while it's open.
struct CheckInScreen: View {
    let event: Event
    @Environment(AppModel.self) private var app
    @State private var model: CheckInModel?
    @State private var photos: CarPhotos?

    var body: some View {
        Group {
            if let model {
                CheckInView(model: model)
                    .announcements(model.link.announcements)
                    .carPhotos(app.hasCarPhotos(event) ? photos : nil, entries: model.entries)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            // Kept by the app while the screen is on the path, so a fold or the camera covering
            // it doesn't start it over (ScreenModels).
            let route = Route.checkIn(event)
            model = app.screens.model(for: route) {
                guard let client = app.client else { return nil }
                let desk = CheckInModel(
                    event: event, permissions: app.permissions, reader: client, editor: client,
                    realtime: SocketIOClient(baseURL: client.baseURL), codes: app.entryCodes,
                    send: { try await client.send($0) })
                desk.link.announcementsOf = app.announcements(of: event)
                desk.start()
                return desk
            }
            photos = app.screens.model(for: route) { app.carPhotos(for: event, canEdit: true) }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // Again whenever the Wi-Fi is back: an admin may have turned photos on meanwhile.
        .task(id: model?.isLive) { await app.refreshPhotoClubs() }
    }
}

/// Find a driver by number or name, check them in with one tap, fix their number, class or car,
/// and (with the Registrar PIN) add a walk-up.
struct CheckInView: View {
    /// Entries just added or changed (checked in, teched, paid, fixed), here or at another
    /// desk, glow for a moment. Searching and filtering light nothing.
    @State private var lights = Highlights<Int>()
    @Bindable var model: CheckInModel
    @Environment(CarPhotos.self) private var photos: CarPhotos?
    @State private var fixing: Entry?
    @State private var addingWalkUp = false
    @State private var scanning = false
    /// Short (iPhone Duo closed in landscape, a phone on its side): a slimmer header leaves room
    /// for the drivers.
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    // Short screens: the count and the filter on one line, leaving room for the rows.
                    let short = heightClass == .compact
                    let header = short ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    header {
                        Text("\(model.checkedInCount) of \(model.shown.count) checked in")
                            .font(short ? .headline : .title3.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if !short {
                            ProgressView(value: Double(model.checkedInCount), total: Double(max(model.shown.count, 1)))
                        }
                        Picker("Show", selection: $model.filter) {
                            ForEach(CheckInModel.Filter.allCases) { f in
                                Text(label(for: f)).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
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
                    CheckInRow(model: model, entry: entry, fixing: $fixing)
                        .highlightedRow(lights.lit.contains(entry.id))
                }
            }
        }
        .listStyle(.insetGrouped)
        .onChange(of: model.entries, initial: true) { _, entries in lights.update(entries) }
        // Always on top: where iOS puts it by itself, the hidden tab bar takes it along on iPhone.
        .searchable(text: $model.search, placement: .navigationBarDrawer(displayMode: .always), prompt: model.canScan ? "Number, name or label" : "Number or name")
        .onSubmit(of: .search) { model.submitSearch() }
        .refreshable { await model.reload() }
        .navigationTitle("Check-in")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { LiveBadge(isLive: model.isLive, waiting: model.outbox.waiting.count + (photos?.waitingCount ?? 0)) }
            if model.canScan {
                ToolbarItem(placement: .topBarTrailing) { ScanLabelButton { scanning = true } }
            }
            if model.canAddWalkUps {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        addingWalkUp = true
                    } label: {
                        Label("Walk-up", systemImage: "person.badge.plus")
                    }
                    .accessibilityIdentifier("addWalkUp")
                }
            }
        }
        .sensoryFeedback(.success, trigger: model.taps)
        .sensoryFeedback(.error, trigger: model.refusals)
        .carLabelScanner(isPresented: $scanning) { text in Task { await model.scan(text) } }
        .sheet(item: $fixing) { entry in
            FixEntrySheet(model: model, entry: entry)
        }
        .sheet(isPresented: $addingWalkUp) {
            WalkUpSheet(model: model, photos: photos)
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

    private func label(for filter: CheckInModel.Filter) -> String {
        switch filter {
        case .waiting: "Waiting (\(model.waitingCount))"
        case .checkedIn: "In (\(model.checkedInCount))"
        case .all: "All"
        }
    }

    private var emptyText: String {
        if !model.search.isEmpty {
            return model.canAddWalkUps
                ? "No driver matches “\(model.search)”. Add them as a walk-up."
                : "No driver matches “\(model.search)”."
        }
        switch model.filter {
        case .waiting: return "Everyone is checked in."
        case .checkedIn: return "Nobody is checked in yet."
        case .all: return "No entries yet."
        }
    }
}

private struct CheckInRow: View {
    let model: CheckInModel
    let entry: Entry
    @Binding var fixing: Entry?
    /// Short screens: a smaller car number, so more than one driver shows.
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        let group = model.event.runGroup(entry.runGroupId)
        VStack(alignment: .leading, spacing: 10) {
            CarNumberRow(number: entry.carNumber, size: heightClass == .compact ? 26 : 34, minNumberWidth: 76) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.headline)
                    Text([entry.className, entry.car].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    // Run group, paid and tech on one line when they fit, else one per line.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { tags(group) }
                        VStack(alignment: .leading, spacing: 2) { tags(group) }
                    }
                    .font(.caption.bold())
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
            // The buttons on one line when they fit, else the main one on its own line.
            if entry.checkedIn == true {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        checkedInBadge
                        Spacer(minLength: 8)
                        undoButton(fill: false)
                        fixButton(fill: false)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        checkedInBadge
                        HStack(spacing: 12) {
                            undoButton(fill: true)
                            fixButton(fill: true)
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        checkedInBadge
                        undoButton(fill: true)
                        fixButton(fill: true)
                    }
                }
                // Not half an iPad or an open iPhone Duo wide.
                .frame(maxWidth: 680, alignment: .leading)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        checkInButton
                        fixButton(fill: false)
                        paidButton(fill: false)
                    }
                    VStack(spacing: 10) {
                        checkInButton
                        HStack(spacing: 12) {
                            fixButton(fill: true)
                            paidButton(fill: true)
                        }
                    }
                    VStack(spacing: 10) {
                        checkInButton
                        fixButton(fill: true)
                        paidButton(fill: true)
                    }
                }
                // Not half an iPad or an open iPhone Duo wide.
                .frame(maxWidth: 680, alignment: .leading)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private func tags(_ group: RunGroup?) -> some View {
        if let group {
            HStack(spacing: 4) {
                Image(systemName: "circle.fill").imageScale(.small)
                Text(group.name)
            }
            .foregroundStyle(Color(hex: group.color))
            .lineLimit(1)
        }
        if entry.paid == false {
            Text("Not paid").foregroundStyle(.orange).lineLimit(1)
        }
        if entry.teched == true {
            Text("Teched").foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var checkedInBadge: some View {
        Label("Checked in", systemImage: "checkmark.circle.fill")
            .labelStyle(.tight)
            .font(.headline)
            .foregroundStyle(.green)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private var checkInButton: some View {
        Button {
            model.checkIn(entry)
        } label: {
            ActionLabel(title: "Check in", systemImage: "checkmark", fill: true)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(.green)
        .controlSize(.large)
        .accessibilityLabel("Check in car \(entry.carNumber)")
    }

    private func undoButton(fill: Bool) -> some View {
        Button {
            model.undoCheckIn(entry)
        } label: {
            ActionLabel(title: "Undo", fill: fill)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .accessibilityLabel("Undo check-in for car \(entry.carNumber)")
    }

    private func fixButton(fill: Bool) -> some View {
        Button {
            fixing = entry
        } label: {
            ActionLabel(title: "Fix", systemImage: "pencil", fill: fill)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .accessibilityLabel("Fix number, class or car for car \(entry.carNumber)")
    }

    @ViewBuilder private func paidButton(fill: Bool) -> some View {
        if model.canMarkPaid, entry.paid == false {
            Button {
                model.setPaid(entry, true)
            } label: {
                ActionLabel(title: "Paid", systemImage: "dollarsign", fill: fill)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(.orange)
            .controlSize(.large)
            .accessibilityLabel("Mark car \(entry.carNumber) paid")
        }
    }
}

/// The class choices: the season's classes, or a text field if RM didn't send any.
private struct ClassPicker: View {
    let classes: [SeasonClass]
    @Binding var className: String

    var body: some View {
        if classes.isEmpty {
            TextField("Class", text: $className)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
        } else {
            Picker("Class", selection: $className) {
                if !classes.contains(where: { $0.name.caseInsensitiveCompare(className) == .orderedSame }) {
                    Text(className.isEmpty ? "Choose" : className).tag(className)
                }
                ForEach(classes) { c in
                    Text(c.description.map { "\(c.name) · \($0)" } ?? c.name).tag(c.name)
                }
            }
            .accessibilityIdentifier("classPicker")
        }
    }
}

private struct RunGroupPicker: View {
    let groups: [RunGroup]
    @Binding var runGroupId: Int?

    var body: some View {
        if !groups.isEmpty {
            Picker("Run group", selection: $runGroupId) {
                Text("None").tag(Int?.none)
                ForEach(groups) { g in
                    Text(g.name).tag(Int?.some(g.id))
                }
            }
        }
    }
}

/// Fix the number, class, run group or car at the desk. RM says if the number is taken.
private struct FixEntrySheet: View {
    let model: CheckInModel
    let entry: Entry
    @Environment(\.dismiss) private var dismiss
    @State private var carNumber: String
    @State private var className: String
    @State private var runGroupId: Int?
    @State private var carMake: String
    @State private var carModel: String
    @State private var carColor: String
    @State private var error: String?
    @State private var saving = false

    init(model: CheckInModel, entry: Entry) {
        self.model = model
        self.entry = entry
        _carNumber = State(initialValue: entry.carNumber)
        _className = State(initialValue: entry.className)
        _runGroupId = State(initialValue: entry.runGroupId)
        _carMake = State(initialValue: entry.carMake ?? "")
        _carModel = State(initialValue: entry.carModel ?? "")
        _carColor = State(initialValue: entry.carColor ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(entry.name).font(.headline) }
                Section("Number and class") {
                    TextField("Car number", text: $carNumber)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .font(.title2.monospacedDigit())
                        .accessibilityIdentifier("fixNumber")
                    ClassPicker(classes: model.classes, className: $className)
                    RunGroupPicker(groups: model.event.runGroups ?? [], runGroupId: $runGroupId)
                }
                Section("Car") {
                    TextField("Make", text: $carMake)
                    TextField("Model", text: $carModel)
                    TextField("Colour", text: $carColor)
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .navigationTitle("Fix entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || carNumber.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .overlay { if saving { ProgressView() } }
        }
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        let fix = EntryFix(
            carNumber: carNumber, className: className, runGroupId: runGroupId,
            carMake: carMake, carModel: carModel, carColor: carColor)
        do {
            try await model.fix(entry, with: fix)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A driver who didn't register ahead: name, number, class (and car), then checked in.
private struct WalkUpSheet: View {
    let model: CheckInModel
    /// Nil while photos are off.
    let photos: CarPhotos?
    @Environment(\.dismiss) private var dismiss
    @State private var walkUp = WalkUp()
    /// Taken now, sent once RM has the entry.
    @State private var photo: PickedPhoto?
    @State private var photoSource: PhotoSource?
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Driver") {
                    TextField("First name", text: $walkUp.firstName)
                        .textContentType(.givenName)
                        .accessibilityIdentifier("walkUpFirst")
                    TextField("Last name", text: $walkUp.lastName)
                        .textContentType(.familyName)
                        .accessibilityIdentifier("walkUpLast")
                }
                Section("Number and class") {
                    TextField("Car number", text: $walkUp.carNumber)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("walkUpNumber")
                    ClassPicker(classes: model.classes, className: $walkUp.className)
                    RunGroupPicker(groups: model.event.runGroups ?? [], runGroupId: $walkUp.runGroupId)
                }
                Section("Car") {
                    TextField("Make", text: $walkUp.carMake)
                    TextField("Model", text: $walkUp.carModel)
                    TextField("Colour", text: $walkUp.carColor)
                    if photos != nil {
                        Menu {
                            PhotoSourceButtons { photoSource = $0 }
                        } label: {
                            Label(
                                photo == nil ? "Add a car photo" : "Car photo added",
                                systemImage: photo == nil ? "camera" : "checkmark.circle.fill")
                        }
                        .accessibilityIdentifier("walkUpPhoto")
                    }
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .photoCapture(source: $photoSource) { photo = $0 }
            .navigationTitle("Walk-up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add and check in") { Task { await save() } }
                        .disabled(saving || !walkUp.isComplete)
                        .accessibilityIdentifier("walkUpSave")
                }
            }
            .overlay { if saving { ProgressView() } }
        }
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        do {
            let entry = try await model.addWalkUp(walkUp)
            if let photo, let photos { Task { await photos.add(photo, for: entry) } }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
