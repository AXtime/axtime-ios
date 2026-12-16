// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// The project's public demo RM (demo.axti.me): RM's demo club on the internet, with made-up
/// drivers and a timer that keeps cars moving, so anyone can try the app away from an event.
/// RM says it's one with `publicDemo` in `GET /connect`.
enum PublicDemo {
    /// Where "Try the demo" connects.
    static var address: ServerAddress {
        #if DEBUG
        // Testing against a local RM in public demo mode: `-AXtimeDemoAddress localhost:5191`.
        if let text = UserDefaults.standard.string(forKey: "AXtimeDemoAddress"),
           let address = try? ServerAddress.parse(text) {
            return address
        }
        #endif
        return try! ServerAddress.parse("https://demo.axti.me")
    }

    /// The demo event's PINs, which RM's demo club always uses and its docs publish.
    static let pins: [String: String] = [
        "time_keeper": "111111",
        "registrar": "222222",
        "car_queuer": "333333",
        "cone_counter": "444444",
        "tech_inspector": "555555",
        "worker_checkin": "666666",
    ]

    /// How often the app checks whether the demo started over, which ends every sign-in.
    static let checkEvery: Duration = .seconds(20)
}

/// "Demo club, made-up data", above every screen while the app is on a public demo.
struct DemoNotice: View {
    var body: some View {
        Label("Demo club, made-up data", systemImage: "theatermasks")
            .labelStyle(.tight)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color.accentColor, in: .capsule)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
            .accessibilityIdentifier("demoNotice")
    }
}
