// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Opens registration check-in for an event once signed in (Registrar or Worker Check-in PIN),
/// and keeps the screen awake while it's open.
struct CheckInScreen: View {
    let event: Event
    @Environment(AppModel.self) private var app
    @State private var model: CheckInModel?

    var body: some View {
        Group {
            if let model {
                CheckInView(model: model)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            if model == nil, let client = app.client {
                let desk = CheckInModel(
                    event: event, permissions: app.permissions, reader: client, editor: client,
                    realtime: SocketIOClient(baseURL: client.baseURL), send: { try await client.send($0) })
                model = desk
                desk.start()
            }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model?.stop()
            model = nil
        }
    }
}

/// Find a driver by number or name, check them in with one tap, fix their number, class or car,
/// and (with the Registrar PIN) add a walk-up.
struct CheckInView: View {
    @Bindable var model: CheckInModel
    @State private var fixing: Entry?
    @State private var addingWalkUp = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(model.checkedInCount) of \(model.shown.count) checked in")
                        .font(.title3.bold())
                    ProgressView(value: Double(model.checkedInCount), total: Double(max(model.shown.count, 1)))
                    Picker("Show", selection: $model.filter) {
                        ForEach(CheckInModel.Filter.allCases) { f in
                            Text(label(for: f)).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    if let problem = model.problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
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
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $model.search, prompt: "Car number or name")
        .refreshable { await model.reload() }
        .navigationTitle("Check-in")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { LiveBadge(isLive: model.isLive, waiting: model.outbox.waiting.count) }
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
        .sheet(item: $fixing) { entry in
            FixEntrySheet(model: model, entry: entry)
        }
        .sheet(isPresented: $addingWalkUp) {
            WalkUpSheet(model: model)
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

    var body: some View {
        let checkedIn = entry.checkedIn == true
        let group = model.event.runGroup(entry.runGroupId)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(entry.carNumber)
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .frame(minWidth: 76, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.headline)
                    Text([entry.className, entry.car].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if let group {
                            Label(group.name, systemImage: "circle.fill")
                                .foregroundStyle(Color(hex: group.color))
                        }
                        if entry.paid == false {
                            Text("Not paid").foregroundStyle(.orange)
                        }
                        if entry.teched == true {
                            Text("Teched").foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption.bold())
                }
                Spacer()
                if model.isWaiting(entry) {
                    Label("Waiting", systemImage: "clock").font(.caption.bold()).foregroundStyle(.orange)
                }
            }
            HStack(spacing: 12) {
                if checkedIn {
                    Label("Checked in", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Undo") { model.undoCheckIn(entry) }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .accessibilityLabel("Undo check-in for car \(entry.carNumber)")
                } else {
                    Button {
                        model.checkIn(entry)
                    } label: {
                        Label("Check in", systemImage: "checkmark").frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.large)
                    .accessibilityLabel("Check in car \(entry.carNumber)")
                }
                Button {
                    fixing = entry
                } label: {
                    Label("Fix", systemImage: "pencil").frame(minHeight: 36)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("Fix number, class or car for car \(entry.carNumber)")
                if model.canMarkPaid, entry.paid == false {
                    Button {
                        model.setPaid(entry, true)
                    } label: {
                        Label("Paid", systemImage: "dollarsign").frame(minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .controlSize(.large)
                    .accessibilityLabel("Mark car \(entry.carNumber) paid")
                }
            }
        }
        .padding(.vertical, 6)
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
    @Environment(\.dismiss) private var dismiss
    @State private var walkUp = WalkUp()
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
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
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
            try await model.addWalkUp(walkUp)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
