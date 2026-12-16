// SPDX-License-Identifier: MPL-2.0
import Testing
@testable import AXtime

/// Where connecting to a server lands: the club chooser when it hosts several clubs.
struct LandingTests {
    private let demo = Club(id: 1, name: "Demo Club", shortName: "demo")
    private let bay = Club(id: 2, name: "Bay Area Test Club", shortName: "bay-area-test-club")
    private func event(club: Int) -> Event {
        Event(id: 8, clubId: club, name: "Points Event #8", date: "2026-12-10", isLive: true, conePenaltyMs: 2000)
    }

    @Test func severalClubsOpenTheChooser() {
        #expect(Route.landing(clubs: [demo, bay]) == [.clubs])
    }

    @Test func oneClubSkipsTheChooser() {
        #expect(Route.landing(clubs: [bay]) == [.events(bay)])
    }

    /// No clubs, or a list that couldn't be read: the chooser says so and can try again.
    @Test func noClubsOpenTheChooser() {
        #expect(Route.landing(clubs: []) == [.clubs])
    }

    @Test func aLinkToAnEventOpensItsRolesWithItsClubBehind() {
        let e = event(club: 2)
        #expect(Route.landing(clubs: [demo, bay], event: e) == [.clubs, .events(bay), .roles(e)])
        #expect(Route.landing(clubs: [bay], event: e) == [.events(bay), .roles(e)])
        // The event's club isn't in the list (it couldn't be read, or isn't listed).
        #expect(Route.landing(clubs: [], event: e) == [.clubs, .roles(e)])
        #expect(Route.landing(clubs: [demo], event: e) == [.clubs, .roles(e)])
    }

    @Test func aLinkToAClubOpensItsEvents() {
        #expect(Route.landing(clubs: [demo, bay], clubShortName: "bay-area-test-club") == [.clubs, .events(bay)])
        #expect(Route.landing(clubs: [demo, bay], clubShortName: "Demo") == [.clubs, .events(demo)])
        // A club this server doesn't have: the chooser.
        #expect(Route.landing(clubs: [demo, bay], clubShortName: "gone") == [.clubs])
        // Even with one club: the link meant another one.
        #expect(Route.landing(clubs: [bay], clubShortName: "gone") == [.clubs])
    }

    /// The event wins over the club in the same link: it names the event's club anyway.
    @Test func anEventWinsOverTheClubInTheLink() {
        let e = event(club: 2)
        #expect(Route.landing(clubs: [demo, bay], event: e, clubShortName: "demo") == [.clubs, .events(bay), .roles(e)])
    }
}
