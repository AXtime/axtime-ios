// SPDX-License-Identifier: MPL-2.0
import SwiftUI

@main
struct AXtimeApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack(path: $model.path) {
                    ConnectView()
                        .navigationDestination(for: Route.self) { route in
                            Group {
                                switch route {
                                case .clubs: ClubPickerView()
                                case .events(let club): EventPickerView(club: club)
                                case .roles(let event): RoleSignInView(event: event)
                                case .coneCounter(let event): ConeCounterScreen(event: event)
                                case .carQueuer(let event): CarQueuerScreen(event: event)
                                case .tech(let event): TechScreen(event: event)
                                case .checkIn(let event): CheckInScreen(event: event)
                                case .eventPhotos(let event): EventPhotosScreen(event: event)
                                }
                            }
                            // On a public demo, on every screen but the first (which offers it to everyone).
                            .safeAreaInset(edge: .top, spacing: 0) {
                                if model.isPublicDemo { DemoNotice() }
                            }
                            // A job's screen keeps the whole screen: no switching away by a stray
                            // tap, and an iPad in Guided Access stays on it.
                            .toolbar(route.isSignedInScreen ? .hidden : .automatic, for: .tabBar)
                        }
                }
                .tabItem { Label("Event day", systemImage: "flag.checkered") }

                // Published results from live.axti.me, for anyone anywhere (plan A5).
                NavigationStack {
                    ResultsHomeView()
                }
                .tabItem { Label("Results", systemImage: "list.number") }
            }
            .environment(model)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.photoUploads?.finishInBackground()
            case .active: model.photoUploads?.start()
            default: break
            }
        }
    }
}
