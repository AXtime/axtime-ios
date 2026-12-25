// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Opens the Cone Counter for an event once signed in, and keeps the screen awake while it's open.
struct ConeCounterScreen: View {
    let event: Event
    @Environment(AppModel.self) private var app
    @State private var model: ConeCounterModel?

    var body: some View {
        Group {
            if let model {
                ConeCounterView(model: model)
                    .announcements(model.link.announcements)
            } else {
                ProgressView()
            }
        }
        .onAppear {
            // Kept by the app while the screen is on the path, so a fold doesn't start it over
            // and drop cone counts still waiting to be sent (ScreenModels).
            model = app.screens.model(for: .coneCounter(event)) {
                guard let client = app.client else { return nil }
                let counter = ConeCounterModel(
                    event: event, client: client, realtime: SocketIOClient(baseURL: client.baseURL))
                counter.link.announcementsOf = app.announcements(of: event)
                counter.start()
                return counter
            }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

struct ConeCounterView: View {
    /// Tiles whose cones, penalty or time just changed, here or on another phone, glow for a moment.
    @State private var lights = Highlights<Int>()
    @Bindable var model: ConeCounterModel
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Tiles from 320 pt; on a short screen from 260 pt (their buttons are smaller there), so two
    /// fit side by side on iPhone Duo closed in landscape, less the camera's safe area. The
    /// accessibility text sizes need a wider tile.
    private var tileWidth: CGFloat {
        if typeSize.isAccessibilitySize { return 480 }
        return heightClass == .compact ? 260 : 320
    }

    var body: some View {
        ScrollView {
            LiveBadge(isLive: model.isLive, waiting: model.outbox.waiting.count)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.top, 8)
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .padding()
            }
            if model.tiles.isEmpty {
                ContentUnavailableView(
                    "No cars yet", systemImage: "car",
                    description: Text("Cars appear here as they go on course and finish."))
                    .padding(.top, 60)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(model.tiles) { run in
                    RunTile(model: model, run: run, lit: lights.lit.contains(run.id))
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .onChange(of: model.tiles, initial: true) { _, tiles in lights.update(tiles) }
        .navigationTitle("Cone Counter")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.undo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(model.undoStack.isEmpty)
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: model.taps)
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
}

/// One car: who it is, its run, and big buttons for cones and penalties.
private struct RunTile: View {
    let model: ConeCounterModel
    let run: Run
    var lit = false
    /// Short (iPhone Duo closed in landscape, a phone on its side): smaller buttons, so more than
    /// one car fits on screen.
    @Environment(\.verticalSizeClass) private var heightClass
    private var short: Bool { heightClass == .compact }
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The time once finished; before that, where the car is (it may not have started yet).
    private var status: String {
        if run.isFinished { return formatSeconds(run.rawMs) }
        return model.spot(of: run)?.label ?? "Queued"
    }

    var body: some View {
        let driver = model.driver(of: run)
        let cones = model.cones(of: run)
        let penalty = model.penalty(of: run)

        VStack(spacing: short ? 8 : 12) {
            CarNumberRow(number: driver?.carNumber ?? "?", size: short ? 30 : 40) {
                VStack(alignment: .leading) {
                    Text(driver?.name ?? "Driver #\(run.participantId)").font(.headline)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    Text(driver?.className ?? "").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
            } trailing: {
                VStack(alignment: .trailing) {
                    Text(status)
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(run.isFinished ? .primary : Color.accentColor)
                    Text("Run \(run.runNumber)").font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                BigButton(systemImage: "minus", tint: .gray, height: short ? 52 : 72) { model.removeCone(run) }
                    .disabled(cones == 0)
                    .accessibilityLabel("Remove a cone from car \(driver?.carNumber ?? "")")
                VStack(spacing: 0) {
                    Text("\(cones)")
                        .font(.system(size: short ? 40 : 52, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(cones == 1 ? "cone" : "cones").font(.caption).foregroundStyle(.secondary)
                        .fixedSize()
                }
                .frame(minWidth: 80)
                BigButton(systemImage: "plus", tint: .orange, height: short ? 52 : 72) { model.addCone(run) }
                    .accessibilityLabel("Add a cone to car \(driver?.carNumber ?? "")")
            }

            AdaptiveRow {
                PenaltyButton(title: "DNF", active: penalty == .dnf) { model.togglePenalty(.dnf, on: run) }
                PenaltyButton(title: "Off course", active: penalty == .off) { model.togglePenalty(.off, on: run) }
                Spacer(minLength: 0)
                if model.isWaiting(run) {
                    Label("Waiting", systemImage: "clock").font(.caption.bold()).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background {
            ZStack {
                Color(.secondarySystemGroupedBackground)
                Color.accentColor.opacity(lit ? 0.25 : 0)
            }
            .clipShape(.rect(cornerRadius: 16))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(run.isFinished ? .clear : Color.accentColor, lineWidth: 2)
        }
        .animation(.snappy, value: cones)
    }
}

private struct BigButton: View {
    let systemImage: String
    let tint: Color
    var height: CGFloat = 72
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 34, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: height)
        }
        .buttonStyle(.borderedProminent)
        .tint(tint)
    }
}

private struct PenaltyButton: View {
    let title: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .tint(active ? .red : .secondary)
            .fontWeight(active ? .bold : .regular)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}
