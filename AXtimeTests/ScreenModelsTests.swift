// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// A screen's model outlives its views while the screen is on the path (plan D4): folding an
/// iPhone Duo or opening the camera must not start a job's screen over.
@MainActor
struct ScreenModelsTests {
    final class Stream: Stoppable {
        var stopped = 0
        func stop() { stopped += 1 }
    }

    final class Photos {}

    private let tech = Route.tech(.sample)
    private let queuer = Route.carQueuer(.sample)

    @Test func aScreenBuiltAgainGetsTheSameModel() {
        let screens = ScreenModels()
        var made = 0
        let first = screens.model(for: tech) { made += 1; return Stream() }
        let again = screens.model(for: tech) { made += 1; return Stream() }
        #expect(first === again)
        #expect(made == 1)
        #expect(first?.stopped == 0)
    }

    @Test func eachRouteAndKindHasItsOwn() {
        let screens = ScreenModels()
        let a = screens.model(for: tech) { Stream() }
        let b = screens.model(for: queuer) { Stream() }
        let photos = screens.model(for: tech) { Photos() }
        #expect(a !== b)
        #expect(photos != nil)
        #expect(screens.count == 3)
    }

    /// No server yet: nothing is kept, and the next try makes one.
    @Test func nothingMadeIsNotKept() {
        let screens = ScreenModels()
        #expect(screens.model(for: tech) { nil as Stream? } == nil)
        #expect(screens.count == 0)
        #expect(screens.model(for: tech) { Stream() } != nil)
    }

    @Test func goingBackPastAScreenStopsItsModel() {
        let screens = ScreenModels()
        let kept = screens.model(for: queuer) { Stream() }
        let closed = screens.model(for: tech) { Stream() }
        _ = screens.model(for: tech) { Photos() }
        screens.keep(only: [.roles(.sample), queuer])
        #expect(closed?.stopped == 1)
        #expect(kept?.stopped == 0)
        #expect(screens.count == 1)
        // Opened again: a fresh one.
        #expect(screens.model(for: tech) { Stream() } !== closed)
    }

    @Test func theAppStopsAScreenWhenItLeavesThePath() throws {
        let name = "screens-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let app = AppModel(defaults: defaults)
        app.path = [.roles(.sample), tech]
        let stream = app.screens.model(for: tech) { Stream() }
        // A layout change doesn't touch the path; the model stays.
        app.path = [.roles(.sample), tech]
        #expect(stream?.stopped == 0)
        app.path.removeLast()
        #expect(stream?.stopped == 1)
        #expect(app.screens.count == 0)
    }
}

extension ScreenModelsTests {
    /// Event photos stops checking photos when the sign-in can't any more, and stays open.
    @Test func oneModelCanBeDroppedWhileTheScreenStaysOpen() {
        let screens = ScreenModels()
        let stream = screens.model(for: tech) { Stream() }
        let photos = screens.model(for: tech) { Photos() }
        screens.drop(Stream.self, for: tech)
        #expect(stream?.stopped == 1)
        #expect(screens.model(for: tech) { Photos() } === photos)
        #expect(screens.count == 1)
    }
}
