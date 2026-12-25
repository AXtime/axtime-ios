// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// The first screen: find the timing server on the event Wi-Fi, by Bonjour, QR code or address.
struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var browser = BonjourBrowser()
    // A launch argument (`-AXtimeAddress 192.168.1.20`) fills the field, for testing.
    @State private var addressText = UserDefaults.standard.string(forKey: "AXtimeAddress") ?? ""
    @State private var error: String?
    @State private var busy = false
    @State private var scanning = false
    @FocusState private var addressFocused: Bool

    /// Never been on a club's RM, only maybe the demo: most likely someone new, maybe not at an
    /// event (an App Store reviewer, say). The demo comes first.
    private var firstRun: Bool {
        model.lastSession.map { $0.publicDemo != true } != true
            && model.recent.allSatisfy { $0.address == PublicDemo.address }
    }

    var body: some View {
        Form {
            if firstRun {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("New to AXti.me?")
                            .font(.title2.bold())
                        Text("Try the demo: a made-up autocross club with cars running all day. Pick any job, sign in with the PIN shown beside it, and watch cars go. No event or account needed.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    demoButton
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } footer: {
                    Text("Just want to follow results? Open the Results tab.")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Connect to the timing server")
                        .font(.title2.bold())
                    Text("Join the event’s Wi-Fi, then pick the server, scan the QR code on its screen, or type its address.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if let session = model.lastSession {
                Section {
                    Button {
                        model.resume(session)
                    } label: {
                        LabeledContent {
                            Text(session.server.display)
                        } label: {
                            Label("\(session.roleName) · \(session.event.name)", systemImage: "arrow.uturn.forward")
                        }
                    }
                    .accessibilityIdentifier("resume")
                    .swipeActions {
                        Button("Forget", role: .destructive) { model.forgetSession() }
                    }
                } header: {
                    Text("Continue")
                } footer: {
                    Text(session.role == "tech_inspector"
                        ? "Works without Wi-Fi: the entry list and unsent results are on this device."
                        : "Goes straight back to your screen; it reconnects when Wi-Fi is back.")
                        // Room before the next section's header, which sat right under it.
                        .padding(.bottom, 8)
                }
            }

            Section("On this Wi-Fi") {
                if browser.found.isEmpty {
                    Label(
                        browser.isBrowsing ? "Looking for servers…" : "Can’t look for servers on this network.",
                        systemImage: "wifi"
                    )
                    .foregroundStyle(.secondary)
                } else {
                    ForEach(browser.found) { service in
                        Button {
                            Task { await connectToService(service) }
                        } label: {
                            Label(service.name, systemImage: "server.rack")
                        }
                    }
                }
            }

            Section {
                Button {
                    scanning = true
                } label: {
                    Label("Scan QR code", systemImage: "qrcode.viewfinder")
                }
                HStack {
                    TextField("Address, e.g. 192.168.1.20", text: $addressText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($addressFocused)
                        .submitLabel(.go)
                        .onSubmit { Task { await connect(text: addressText) } }
                        .accessibilityIdentifier("address")
                    Button("Connect") { Task { await connect(text: addressText) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(addressText.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                        .accessibilityIdentifier("connect")
                }
            } header: {
                Text("Enter address")
            } footer: {
                Text("An IP address or name, with :port if it isn’t \(String(ServerAddress.defaultPort)). A full http:// link works too.")
            }

            if !firstRun {
                Section {
                    demoButton
                } footer: {
                    Text("A made-up club on the internet, with cars running all day. Try any job with its PIN, no event needed.")
                }
            }

            if !model.recent.isEmpty {
                Section("Recent") {
                    ForEach(model.recent) { server in
                        Button {
                            Task { await connect(to: server.address) }
                        } label: {
                            LabeledContent {
                                Text("RM \(server.version)")
                            } label: {
                                Label(server.address.display, systemImage: "clock.arrow.circlepath")
                            }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { model.forget(server) }
                        }
                    }
                }
            }

            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("AXti.me")
        .aboutButton()
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .disabled(busy)
        .sheet(isPresented: $scanning) {
            QRScannerView { text in Task { await connect(text: text) } }
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private var demoButton: some View {
        Button {
            Task { await tryDemo() }
        } label: {
            Label("Try the demo", systemImage: "play.circle")
                .frame(maxWidth: firstRun ? .infinity : nil, alignment: firstRun ? .center : .leading)
        }
        .accessibilityIdentifier("tryDemo")
    }

    private func connect(text: String) async {
        do {
            await connect(to: try ServerAddress.parse(text))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func connect(to address: ServerAddress) async {
        busy = true
        error = nil
        addressFocused = false
        defer { busy = false }
        do {
            try await model.connect(to: address)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func tryDemo() async {
        await connect(to: PublicDemo.address)
        // What went wrong on our side means nothing to someone who only tapped a button.
        if error != nil { error = "The demo isn’t available right now. Check your internet connection, or try again later." }
    }

    private func connectToService(_ service: BonjourBrowser.Found) async {
        busy = true
        let address = await BonjourBrowser.resolve(service.endpoint)
        busy = false
        if let address {
            await connect(to: address)
        } else {
            error = "Couldn’t reach \(service.name). Try its address instead."
        }
    }
}
