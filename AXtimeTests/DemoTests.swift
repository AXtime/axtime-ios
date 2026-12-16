// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

struct ConnectInfoTests {
    private func decode(_ json: String) throws -> ConnectInfo {
        try JSONDecoder().decode(ConnectInfo.self, from: Data(json.utf8))
    }

    @Test func publicDemoIsReadWhenSaid() throws {
        let info = try decode(#"{"app":"axtime-rm","capabilities":["cones"],"liveEvent":{"id":12,"name":"Event 3"},"publicDemo":true}"#)
        #expect(info.isPublicDemo)
        #expect(info.liveEvent?.id == 12)
        #expect(info.liveEvent?.club == nil)
    }

    @Test func theLiveEventsClubIsRead() throws {
        let info = try decode(#"{"liveEvent":{"id":12,"name":"Event 3","club":{"id":4,"name":"Home Club","shortName":"home"}}}"#)
        #expect(info.liveEvent?.club?.id == 4)
        #expect(try decode(#"{"liveEvent":{"id":12,"club":null}}"#).liveEvent?.club == nil)
    }

    @Test func publicDemoIsFalseWhenFalseOrMissing() throws {
        #expect(!(try decode(#"{"capabilities":[],"liveEvent":null,"publicDemo":false}"#)).isPublicDemo)
        // Older RMs don't send it.
        let old = try decode(#"{"capabilities":["cones"],"liveEvent":null}"#)
        #expect(!old.isPublicDemo)
        #expect(old.liveEvent == nil)
        #expect(!(try decode("{}")).isPublicDemo)
    }

    @Test func theDemoAddressIsDemoAxtiMe() {
        // Only debug builds look for a local override, and the tests don't set one.
        #expect(PublicDemo.address.baseURL.absoluteString == "https://demo.axti.me:443")
        #expect(PublicDemo.pins["car_queuer"] == "333333")
    }
}

@MainActor
struct PublicDemoTests {
    private let server = try! ServerAddress.parse("127.0.0.1:1")
    private let tech = WorkerRole(role: "tech_inspector", roleName: "Tech Inspector")

    private func app(saved: SavedSession? = nil, _ body: (AppModel, String) async throws -> Void) async throws {
        let name = "demo-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        saved?.save(to: defaults)
        let app = AppModel(defaults: defaults)
        defer { app.photoUploads?.stop() }
        try await body(app, name)
    }

    private func session(demo: Bool) -> SavedSession {
        SavedSession(
            server: server, capabilities: ["car-photos", "event-photos", "tech"], event: .sample,
            role: "tech_inspector", roleName: "Tech Inspector", permissions: ["tech.manage"],
            photosEnabled: true, publicDemo: demo)
    }

    /// The demo refuses uploads, so no photo spot or "Send event photos" shows there.
    @Test func noPhotosOnTheDemo() async throws {
        try await app { app, _ in
            app.resume(session(demo: true))
            #expect(app.isPublicDemo)
            #expect(!app.hasCarPhotos(.sample))
            #expect(!app.hasEventPhotos(.sample))
        }
        try await app { app, _ in
            app.resume(session(demo: false))
            #expect(!app.isPublicDemo)
            #expect(app.hasCarPhotos(.sample))
        }
    }

    /// The demo started over: a new event, every sign-in ended. Back to the new event's roles.
    @Test func startingOverGoesToTheNewEvent() async throws {
        try await app { app, suite in
            app.resume(session(demo: true))
            app.signedIn(event: .sample, role: tech, permissions: ["tech.manage"])
            #expect(app.path.last == .tech(.sample))
            let fresh = Event(id: 31, clubId: 2, name: "Points Event #8", date: "2026-12-11", isLive: true, conePenaltyMs: 2000)
            await app.demoChecked(info(live: 31), signedIn: true, seen: app.path.last!, client: FakeReader(event: fresh))
            #expect(app.path == [.clubs, .roles(fresh)])
            #expect(app.demoNotice != nil)
            #expect(app.lastSession == nil)
            let defaults = try #require(UserDefaults(suiteName: suite))
            #expect(SavedSession.load(from: defaults) == nil)
            #expect(app.permissions.isEmpty)
        }
    }

    /// The demo started over but kept the event's id: the sign-in is gone, so back to its roles.
    @Test func aLostSignInOnTheSameEventGoesBackToItsRoles() async throws {
        try await app { app, _ in
            app.resume(session(demo: true))
            await app.demoChecked(info(live: Event.sample.id), signedIn: false, seen: app.path.last!, client: FakeReader())
            #expect(app.path == [.clubs, .roles(.sample)])
            #expect(app.demoNotice != nil)
        }
        // On the roles screen nobody is signed in anyway: nothing to do.
        try await app { app, _ in
            app.resume(session(demo: true))
            app.path = [.clubs, .roles(.sample)]
            await app.demoChecked(info(live: Event.sample.id), signedIn: false, seen: app.path.last!, client: FakeReader())
            #expect(app.demoNotice == nil)
        }
    }

    /// Answers asked for on one screen don't move the person off another they've gone to since
    /// (signed in meanwhile), and a restart never forgets a sign-in saved for another server.
    @Test func staleAnswersAndOtherServersAreLeftAlone() async throws {
        try await app { app, _ in
            app.resume(session(demo: true))
            await app.demoChecked(info(live: Event.sample.id), signedIn: false, seen: .roles(.sample), client: FakeReader())
            #expect(app.path == [.tech(.sample)])
            #expect(app.demoNotice == nil)
        }
        let club = SavedSession(
            server: try ServerAddress.parse("10.0.0.5"), capabilities: [], event: .sample,
            role: "tech_inspector", roleName: "Tech Inspector", permissions: [], photosEnabled: false)
        try await app(saved: club) { app, _ in
            // Looking at the demo's roles without signing in; the saved job is at a club's RM.
            app.resume(session(demo: true))
            app.path = [.clubs, .roles(.sample)]
            await app.demoChecked(info(live: 31), signedIn: true, seen: app.path.last!, client: FakeReader())
            #expect(app.path.count == 2)
            #expect(app.lastSession?.server == club.server)
            #expect(app.demoNotice == "The demo started over with a new event.")
        }
    }

    /// Same event, or a server that isn't a demo: nothing moves.
    @Test func otherwiseItStaysPut() async throws {
        try await app { app, _ in
            app.resume(session(demo: true))
            await app.demoChecked(info(live: Event.sample.id), signedIn: true, seen: app.path.last!, client: FakeReader())
            #expect(app.path == [.tech(.sample)])
            #expect(app.demoNotice == nil)
            await app.demoChecked(info(live: nil), signedIn: false, seen: app.path.last!, client: FakeReader())
            #expect(app.path == [.tech(.sample)])
        }
        try await app { app, _ in
            app.resume(session(demo: false))
            await app.demoChecked(info(live: 31), signedIn: false, seen: app.path.last!, client: FakeReader())
            #expect(app.path == [.tech(.sample)])
            #expect(app.demoNotice == nil)
        }
    }

    private func info(live: Int?) -> ConnectInfo {
        ConnectInfo(capabilities: [], liveEvent: live.map { .init(id: $0) }, publicDemo: true)
    }
}
