// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

struct ServerAddressTests {
    @Test(arguments: [
        ("192.168.1.20", "http://192.168.1.20:5181", nil as Int?),
        ("  192.168.1.20  ", "http://192.168.1.20:5181", nil),
        ("192.168.1.20:5200", "http://192.168.1.20:5200", nil),
        ("axtime.local", "http://axtime.local:5181", nil),
        ("AXtime.local:5181", "http://axtime.local:5181", nil),
        ("localhost:5199", "http://localhost:5199", nil),
        ("http://10.0.0.5:5181/c/demo/events/8", "http://10.0.0.5:5181", 8),
        ("http://10.0.0.5:5181/c/demo/events/8/cones", "http://10.0.0.5:5181", 8),
        ("HTTP://10.0.0.5/", "http://10.0.0.5:5181", nil),
        ("https://rm.example.org", "https://rm.example.org:443", nil),
        ("[fe80::1]:5181", "http://[fe80::1]:5181", nil),
        ("[::1]", "http://[::1]:5181", nil),
    ])
    func parses(input: String, url: String, eventId: Int?) throws {
        let address = try ServerAddress.parse(input)
        #expect(address.baseURL.absoluteString == url)
        #expect(address.eventId == eventId)
    }

    @Test(arguments: [
        ("", ServerAddress.ParseError.empty),
        ("   ", .empty),
        ("ftp://10.0.0.5", .badScheme("ftp")),
        ("10.0.0.5:99999", .badPort),
        ("10.0.0.5:0", .badPort),
        ("10.0.0.5:abc", .badPort),
        ("not an address", .badHost),
        ("bad_host!", .badHost),
    ])
    func refuses(input: String, error: ServerAddress.ParseError) {
        #expect(throws: error) { try ServerAddress.parse(input) }
    }

    @Test func displaysShortForm() throws {
        #expect(try ServerAddress.parse("192.168.1.20").display == "192.168.1.20")
        #expect(try ServerAddress.parse("192.168.1.20:5200").display == "192.168.1.20:5200")
    }

    @Test func eventIdFromPath() {
        #expect(ServerAddress.eventId(in: "/c/demo/events/12") == 12)
        #expect(ServerAddress.eventId(in: "/c/demo/events/new") == nil)
        #expect(ServerAddress.eventId(in: "/c/demo") == nil)
    }

    @Test func clubFromPath() throws {
        #expect(ServerAddress.clubShortName(in: "/c/bay-area-test-club/events/1") == "bay-area-test-club")
        #expect(ServerAddress.clubShortName(in: "/c/demo") == "demo")
        #expect(ServerAddress.clubShortName(in: "/c/demo/") == "demo")
        #expect(ServerAddress.clubShortName(in: "/c") == nil)
        #expect(ServerAddress.clubShortName(in: "/") == nil)
        #expect(ServerAddress.clubShortName(in: "/admin/c/demo") == nil)
        let pasted = try ServerAddress.parse("localhost:5181/c/bay-area-test-club/events/1")
        #expect(pasted.baseURL.absoluteString == "http://localhost:5181")
        #expect(pasted.clubShortName == "bay-area-test-club")
        #expect(pasted.eventId == 1)
        #expect(try ServerAddress.parse("localhost:5181").clubShortName == nil)
        // The same server however it was reached.
        #expect(pasted.serverOnly == (try ServerAddress.parse("localhost:5181")))
    }

    /// Recent keeps the server, not the club or event a link pointed at.
    @Test func recentForgetsTheClubAndEvent() throws {
        let name = "recent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let address = try ServerAddress.parse("http://10.0.0.5:5181/c/demo/events/8")
        let list = RecentServers(defaults: defaults)
            .remember(RecentServer(address: address, version: "3.0.0", lastUsed: Date()))
        #expect(list.first?.address.clubShortName == nil)
        #expect(list.first?.address.eventId == nil)
    }
}
