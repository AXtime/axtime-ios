// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// The app's pages on the web. The app never opens one by itself: they open in the browser when
/// someone taps them.
enum AboutLinks {
    static let website = URL(string: "https://axti.me")!
    static let privacy = URL(string: "https://axti.me/privacy.html#app")!
    static let help = URL(string: "https://github.com/AXtime/axtime-rm/discussions")!
    /// MPL-2.0 asks that people who get the app are told where its source is.
    static let source = URL(string: "https://github.com/AXtime/axtime-ios")!
    static let license = URL(string: "https://www.mozilla.org/MPL/2.0/")!
}

/// What the app is, what it does with data (in short, so it can be read with no internet) and
/// where its source code is.
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("AXti.me").font(.title2.bold())
                        Text("For autocross events: volunteers do their jobs on the event’s Wi-Fi, and anyone can follow results.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    LabeledContent("Version", value: Self.version())
                        .accessibilityIdentifier("appVersion")
                    link("Website", "globe", AboutLinks.website)
                    link("Questions and ideas", "bubble.left.and.bubble.right", AboutLinks.help)
                }

                Section("Privacy") {
                    Text("No accounts, no ads and no tracking.")
                    Text("At an event, what you enter and the photos you send go to that club’s own timing computer. The club can publish results and photos on live.axti.me.")
                    Text("The cars you follow and the clubs you star stay on this device.")
                    link("Privacy policy", "hand.raised", AboutLinks.privacy)
                }

                Section {
                    link("Source code", "chevron.left.forwardslash.chevron.right", AboutLinks.source)
                    link("License (MPL 2.0)", "doc.text", AboutLinks.license)
                } header: {
                    Text("Open source")
                } footer: {
                    Text("Made by volunteers. Anyone may read, change and share the code under its license.")
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func link(_ title: LocalizedStringKey, _ icon: String, _ url: URL) -> some View {
        Link(destination: url) { Label(title, systemImage: icon) }
    }

    /// "0.1.0 (1)", as TestFlight and the App Store name a build.
    static func version(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> String {
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        guard let build = info["CFBundleVersion"] as? String else { return version }
        return "\(version) (\(build))"
    }
}

/// The button that opens About, on the first screen of each tab.
private struct AboutButton: ViewModifier {
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { shown = true } label: { Label("About", systemImage: "info.circle") }
                        .accessibilityIdentifier("about")
                }
            }
            .sheet(isPresented: $shown) { AboutView() }
    }
}

extension View {
    func aboutButton() -> some View { modifier(AboutButton()) }
}
