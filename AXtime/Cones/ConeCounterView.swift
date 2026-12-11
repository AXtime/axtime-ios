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
            } else {
                ProgressView()
            }
        }
        .onAppear {
            if model == nil, let client = app.client {
                let counter = ConeCounterModel(
                    event: event, client: client, realtime: SocketIOClient(baseURL: client.baseURL))
                model = counter
                counter.start()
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

struct ConeCounterView: View {
    @Bindable var model: ConeCounterModel

    var body: some View {
        ScrollView {
            ConnectionBadge(model: model)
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
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12)], spacing: 12) {
                ForEach(model.tiles) { run in
                    RunTile(model: model, run: run)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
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

/// Live, reconnecting, and how many taps are waiting to send.
private struct ConnectionBadge: View {
    let model: ConeCounterModel

    var body: some View {
        let waiting = model.outbox.waiting.count
        HStack(spacing: 6) {
            Circle()
                .fill(model.isLive ? .green : .orange)
                .frame(width: 10, height: 10)
            Text(model.isLive ? "Live" : "Reconnecting…")
                .font(.subheadline)
            if waiting > 0 {
                Text("\(waiting) waiting")
                    .font(.caption.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.orange.opacity(0.2), in: .capsule)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One car: who it is, its run, and big buttons for cones and penalties.
private struct RunTile: View {
    let model: ConeCounterModel
    let run: Run

    var body: some View {
        let driver = model.driver(of: run)
        let cones = model.cones(of: run)
        let penalty = model.penalty(of: run)

        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(driver?.carNumber ?? "?")
                    .font(.system(size: 40, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                VStack(alignment: .leading) {
                    Text(driver?.name ?? "Driver #\(run.participantId)").font(.headline).lineLimit(1)
                    Text(driver?.className ?? "").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text(run.isFinished ? formatSeconds(run.rawMs) : "Not finished")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(run.isFinished ? .primary : Color.accentColor)
                    Text("Run \(run.runNumber)").font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                BigButton(systemImage: "minus", tint: .gray) { model.removeCone(run) }
                    .disabled(cones == 0)
                    .accessibilityLabel("Remove a cone from car \(driver?.carNumber ?? "")")
                VStack(spacing: 0) {
                    Text("\(cones)")
                        .font(.system(size: 52, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(cones == 1 ? "cone" : "cones").font(.caption).foregroundStyle(.secondary)
                }
                .frame(minWidth: 80)
                BigButton(systemImage: "plus", tint: .orange) { model.addCone(run) }
                    .accessibilityLabel("Add a cone to car \(driver?.carNumber ?? "")")
            }

            HStack {
                PenaltyButton(title: "DNF", active: penalty == .dnf) { model.togglePenalty(.dnf, on: run) }
                PenaltyButton(title: "Off course", active: penalty == .off) { model.togglePenalty(.off, on: run) }
                Spacer()
                if model.isWaiting(run) {
                    Label("Waiting", systemImage: "clock").font(.caption.bold()).foregroundStyle(.orange)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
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
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 34, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 72)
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
