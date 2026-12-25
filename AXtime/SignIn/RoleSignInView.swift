// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// Pick the event-day role and type its 6-digit PIN (from the printed card or the organizer).
struct RoleSignInView: View {
    let event: Event
    @Environment(AppModel.self) private var model
    @State private var roles: [WorkerRole] = []
    @State private var selected: WorkerRole?
    @State private var pin = ""
    @State private var error: String?
    @State private var busy = false
    @State private var loading = true
    @FocusState private var pinFocused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            form
                // Typing the PIN: the Sign in button scrolls up above the number pad. On iPhone
                // Duo closed, the form missed the keyboard (the section and the pad arrive
                // together), leaving the button under it until the phone was turned.
                .onChange(of: pinFocused) { _, focused in
                    guard focused else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        withAnimation { proxy.scrollTo(Self.signInId, anchor: .bottom) }
                    }
                }
        }
        .navigationTitle("Sign in")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if loading || busy { ProgressView() } }
        .task { await load() }
        .task { await model.refreshPhotoClubs() }
    }

    private static let signInId = "signInButton"

    /// Jobs with a PIN that this app has no screen for, such as Time Keeper.
    private var otherJobs: String {
        roles.filter { !$0.isSupported }.map(\.roleName).formatted(.list(type: .and))
    }

    private var form: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.name).font(.title2.bold())
                    Text(event.date).foregroundStyle(.secondary)
                }
            }
            if model.isPublicDemo {
                Section {
                    if let notice = model.demoNotice {
                        Label(notice, systemImage: "arrow.counterclockwise").foregroundStyle(.orange)
                    }
                    Text("This is the demo club. Tap a job to sign in with its PIN, shown beside it. Car Queuer is a good first one: cars run by themselves, so the line keeps moving. The demo starts over after the last heat and at midnight.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                if !loading && roles.isEmpty {
                    Text("No roles have a PIN for this event yet. Ask the event organizer.")
                        .foregroundStyle(.secondary)
                }
                ForEach(roles.filter(\.isSupported)) { role in
                    Button {
                        selected = role
                        if let demoPin = demoPin(role) {
                            // Nothing to type on the demo: straight in.
                            pin = demoPin
                            Task { await signIn(role) }
                        } else {
                            pinFocused = true
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(role.roleName)
                                if let summary = role.summary {
                                    // Plain grey, not a lighter shade of the button's colour.
                                    Text(summary).font(.footnote).foregroundStyle(Color(.secondaryLabel))
                                }
                            }
                            Spacer()
                            if let demoPin = demoPin(role) {
                                Text("PIN \(demoPin)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            if selected == role {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                }
            } header: {
                Text("Your job today")
            } footer: {
                if !otherJobs.isEmpty { Text("\(otherJobs): use the event’s web page instead.") }
            }
            if let selected {
                Section("PIN for \(selected.roleName)") {
                    SecureField("6-digit PIN", text: $pin)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($pinFocused)
                        .font(.title2.monospacedDigit())
                        .onChange(of: pin) { _, new in
                            pin = String(new.filter(\.isNumber).prefix(6))
                        }
                        .accessibilityIdentifier("pin")
                    Button {
                        Task { await signIn(selected) }
                    } label: {
                        Text("Sign in").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(pin.count != 6 || busy)
                    .accessibilityIdentifier("signIn")
                    .id(Self.signInId)
                }
            }
            if model.hasEventPhotos(event) {
                Section {
                    NavigationLink(value: Route.eventPhotos(event)) {
                        Label("Send event photos", systemImage: "photo.on.rectangle.angled")
                    }
                    .accessibilityIdentifier("eventPhotos")
                } footer: {
                    Text("Anyone at the event can send photos. No job needed.")
                }
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
        .toolbar {
            // Also on the number pad's bar, which is never covered.
            ToolbarItemGroup(placement: .keyboard) {
                if let selected, pinFocused {
                    Spacer()
                    Button("Sign in") { Task { await signIn(selected) } }
                        .bold()
                        .disabled(pin.count != 6 || busy)
                }
            }
        }
    }

    /// The role's PIN on a public demo, where they're published.
    private func demoPin(_ role: WorkerRole) -> String? {
        model.isPublicDemo ? PublicDemo.pins[role.role] : nil
    }

    private func load() async {
        guard let client = model.client else { return }
        defer { loading = false }
        do {
            roles = try await client.workerRoles(eventId: event.id)
            if selected == nil, let only = roles.filter(\.isSupported).first, roles.filter(\.isSupported).count == 1 {
                selected = only
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func signIn(_ role: WorkerRole) async {
        // A quick second tap on the demo, where a tap signs in, would sign in twice.
        guard let client = model.client, !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let permissions = try await client.workerLogin(eventId: event.id, role: role.role, pin: pin)
            pin = ""
            model.demoNotice = nil
            model.signedIn(event: event, role: role, permissions: permissions)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
