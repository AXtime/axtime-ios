// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// Sends photos to a real AXti.me RM server, with no screens involved. Skipped unless you point
/// it at a demo server whose club has photos on:
///
///     TEST_RUNNER_AXTIME_PHOTO_SERVER=http://127.0.0.1:5181 \
///     TEST_RUNNER_AXTIME_PHOTO_TECH_PIN=555555 scripts/test.sh
private let env = ProcessInfo.processInfo.environment

@MainActor
@Suite(.serialized, .enabled(if: env["AXTIME_PHOTO_SERVER"] != nil))
struct LiveServerPhotoTests {
    let client: RMClient

    init() throws {
        // Its own cookies: not the app's sign-in.
        let session = URLSession(configuration: .ephemeral)
        client = RMClient(baseURL: try #require(URL(string: env["AXTIME_PHOTO_SERVER"] ?? "")), session: session)
    }

    func liveEvent() async throws -> Event {
        for club in try await client.clubs() where club.photosEnabled == true {
            if let event = try await client.events(clubId: club.id).first(where: \.isLive) { return event }
        }
        throw RMError.unexpected("No live event in a club with photos on")
    }

    func waitUntil(_ what: String, _ done: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if try await done() { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        Issue.record("Timed out: \(what)")
    }

    @Test func sendsShowsReplacesAndRemovesACarPhoto() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let event = try await liveEvent()
        #expect(try await client.connectInfo().capabilities?.contains("car-photos") == true)
        try await client.workerLogin(eventId: event.id, role: "tech_inspector", pin: env["AXTIME_PHOTO_TECH_PIN"] ?? "")
        let car = try #require(try await client.entries(eventId: event.id).first { $0.vehiclePhotoId == nil && $0.isPlaceholder != true })
        func photoId() async throws -> Int? { try await client.entries(eventId: event.id).first { $0.id == car.id }?.vehiclePhotoId }

        let uploads = PhotoUploads(sender: client, directory: directory)
        let desk = CarPhotos(
            eventId: event.id, canEdit: true, uploads: uploads,
            images: PhotoImages(fetch: { try await client.photoData(id: $0, copy: $1) }, directory: directory.appending(path: "cache")),
            remove: { try await client.deletePhoto(id: $0) })

        // A phone held upright, with a location in the photo.
        await desk.add(.library(TestPhoto.file(TestPhoto.halves(3000, 2000), orientation: 6)), for: car.id)
        try await waitUntil("first photo sent") { uploads.items.isEmpty }
        #expect(uploads.lastRefusal == nil)
        let first = try #require(try await photoId())
        for (copy, size) in [(PhotoCopy.display, [1365, 2048]), (.thumb, [320, 480])] {
            let data = try await client.photoData(id: first, copy: copy)
            #expect(TestPhoto.size(data) == size)
            #expect(TestPhoto.colour(data, x: 0.5, y: 0.2)[0] > 200, "upright")
        }

        // RM already has the small copies: sending one again is recognised, not refused.
        let file = directory.appending(path: "again.jpg")
        try TestPhoto.file(TestPhoto.halves(40, 30)).write(to: file)
        await #expect(throws: RMError.self) { try await client.putPhoto(id: first, copy: .thumb, file: file) }
        #expect(try await client.hasPhoto(id: first))

        await desk.add(.library(TestPhoto.file(TestPhoto.halves(600, 400), type: .heic)), for: car.id)
        try await waitUntil("second photo sent") { uploads.items.isEmpty }
        let second = try #require(try await photoId())
        #expect(second > first)
        #expect(try await client.hasPhoto(id: first) == false, "the old one is gone")

        var now = car
        now.vehiclePhotoId = second
        #expect(await desk.removePhoto(of: now))
        #expect(try await photoId() == nil)
        #expect(desk.problem == nil)
    }
}
