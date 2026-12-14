// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// Sends photos to a real AXti.me RM server, with no screens involved. Skipped unless you point
/// it at a demo server whose club has photos on:
///
///     TEST_RUNNER_AXTIME_PHOTO_SERVER=http://127.0.0.1:5181 \
///     TEST_RUNNER_AXTIME_PHOTO_TECH_PIN=555555 \
///     TEST_RUNNER_AXTIME_PHOTO_PHOTOGRAPHER_PIN=… scripts/test.sh
///
/// The event photo test needs the club to let anyone send photos, with approval, and a
/// Photographer PIN (Worker PINs page).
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
            event: event, canEdit: true, uploads: uploads,
            images: PhotoImages(fetch: { try await client.photoData(id: $0, copy: $1) }, directory: directory.appending(path: "cache")),
            remove: { try await client.deletePhoto(id: $0) })

        // A phone held upright, with a location in the photo.
        await desk.add(.file(TestPhoto.file(TestPhoto.halves(3000, 2000), orientation: 6)), for: car)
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

        await desk.add(.file(TestPhoto.file(TestPhoto.halves(600, 400), type: .heic)), for: car)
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

    /// Someone at the event sends a photo without a PIN; the Photographer checks it.
    @Test(.enabled(if: env["AXTIME_PHOTO_PHOTOGRAPHER_PIN"] != nil))
    func visitorSendsAndPhotographerApproves() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let event = try await liveEvent()
        let uploads = PhotoUploads(sender: client, directory: directory)
        let visitor = EventPhotosModel(event: event, service: client, uploads: uploads, onSignIn: { _ in })
        await visitor.refresh()
        #expect(visitor.gate == .ready)
        #expect(visitor.info?.signedIn == false && visitor.info?.needsApproval == true)
        let car = try #require(visitor.cars.first)
        await visitor.send(
            [.file(TestPhoto.file(TestPhoto.halves(900, 600))), .file(TestPhoto.file(TestPhoto.halves(600, 900)))],
            cars: [car.id], caption: " Cones everywhere ", credit: "A. Tester")
        try await waitUntil("event photos sent") { uploads.items.isEmpty }
        #expect(visitor.problem == nil && uploads.lastRefusal == nil)
        await visitor.refresh()
        #expect(visitor.sent.map(\.status) == [.waiting, .waiting])
        #expect(visitor.sent.first?.caption == "Cones everywhere")
        #expect(visitor.sent.first?.cars.map(\.participantId) == [car.id])
        #expect(try await client.hasPhoto(id: visitor.sent[0].id), "one's own photo can be seen")

        // The Photographer, on another phone.
        let other = RMClient(baseURL: client.baseURL, session: URLSession(configuration: .ephemeral))
        let may = try await other.workerLogin(
            eventId: event.id, role: "photographer", pin: env["AXTIME_PHOTO_PHOTOGRAPHER_PIN"] ?? "")
        #expect(may.contains("photos.moderate"))
        let review = PhotoReviewModel(event: event, service: other, realtime: FakeRealtime())
        await review.reload()
        let ids = visitor.sent.map(\.id)
        #expect(Set(review.list.map(\.id)).isSuperset(of: ids))
        review.selected = [ids[1]]
        await review.approveSelected()
        #expect(review.refusal == nil)
        let second = try #require(review.photos.first { $0.id == ids[0] })
        #expect(await review.update(second, PhotoEdit(status: .hidden, caption: "Hidden", participantIds: [])))
        await visitor.refresh()
        #expect(visitor.sent.map(\.status) == [.hidden, .approved])
        #expect(visitor.sent[0].caption == "Hidden" && visitor.sent[0].cars.isEmpty)

        // Tidy up: an approver may remove any of them.
        for id in ids { try await other.deletePhoto(id: id) }
        await visitor.refresh()
        #expect(visitor.sent.isEmpty)
    }
}
