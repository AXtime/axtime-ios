// SPDX-License-Identifier: MPL-2.0
import SwiftUI

@main
struct AXtimeApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $model.path) {
                ConnectView()
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .events: EventPickerView()
                        case .roles(let event): RoleSignInView(event: event)
                        case .coneCounter(let event): ConeCounterScreen(event: event)
                        case .carQueuer(let event): CarQueuerScreen(event: event)
                        case .tech(let event): TechScreen(event: event)
                        case .checkIn(let event): CheckInScreen(event: event)
                        }
                    }
            }
            .environment(model)
        }
    }
}
