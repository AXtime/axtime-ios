// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// RM's photo API in memory, with ways to make it fail.
actor FakePhotoServer: PhotoSender {
    private(set) var log: [String] = []
    private(set) var created: [NewPhoto] = []
    private var nextId = 40
    private var known: Set<Int> = []
    private var online = true
    /// Errors to answer with, by request ("create", "display", …), once each.
    private var errors: [String: [RMError]] = [:]
    /// Copies RM takes, though the answer never arrives.
    private var loseAnswer: Set<PhotoCopy> = []
    private var have: [Int: Set<PhotoCopy>] = [:]

    func setOnline(_ value: Bool) { online = value }
    func fail(_ request: String, _ error: RMError) { errors[request, default: []].append(error) }
    func loseAnswer(to copy: PhotoCopy) { loseAnswer.insert(copy) }
    func forgetPhotos() { known = [] }

    private func check(_ request: String) throws {
        guard online else { throw RMError.network("offline") }
        if var list = errors[request], !list.isEmpty {
            let error = list.removeFirst()
            errors[request] = list
            throw error
        }
    }

    func createPhoto(eventId: Int, photo: NewPhoto) async throws -> Photo {
        try check("create")
        nextId += 1
        known.insert(nextId)
        created.append(photo)
        log.append("create")
        return Photo(id: nextId)
    }

    func putPhoto(id: Int, copy: PhotoCopy, file: URL) async throws {
        try check(copy.rawValue)
        guard known.contains(id) else {
            throw RMError.server(status: 404, code: "not_found", message: "Photo not found")
        }
        if have[id]?.isSuperset(of: PhotoCopy.small) == true, copy != .original {
            throw RMError.server(status: 409, code: "conflict", message: "This photo is already complete")
        }
        have[id, default: []].insert(copy)
        log.append("\(id) \(copy.rawValue) \(String(decoding: try Data(contentsOf: file), as: UTF8.self))")
        if loseAnswer.remove(copy) != nil { throw RMError.network("The connection was lost.") }
    }

    func hasPhoto(id: Int) async throws -> Bool { have[id]?.contains(.thumb) == true }

    func deletePhoto(id: Int) async throws {
        try check("delete")
        log.append("delete \(id)")
    }
}

@MainActor
final class PhotoUploadTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "photos-\(UUID().uuidString)")
    let server = FakePhotoServer()
    var time = Date(timeIntervalSince1970: 1_800_000_000)

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// The retry timer is slowed right down, so each test decides when to try again.
    func uploads() -> PhotoUploads {
        PhotoUploads(sender: server, directory: directory, retryEvery: .seconds(600), now: { [unowned self] in time })
    }

    func add(_ uploads: PhotoUploads, car: Int, _ name: String = "a") async throws {
        try await uploads.add(
            .car(of: car, takenAt: 5), event: .sample,
            files: [.display: Data("\(name)-d".utf8), .thumb: Data("\(name)-t".utf8), .original: Data("\(name)-o".utf8)])
    }

    /// Waits for whatever `add` started, then makes one more pass. A pass already under way must
    /// end first: a second `flush` returns at once, and on a busy machine (two simulators at
    /// once in CI) the pass `add` started can outlast any fixed wait.
    func settle(_ uploads: PhotoUploads) async throws {
        try await Task.sleep(for: .milliseconds(60))
        let deadline = ContinuousClock.now + .seconds(30)
        while uploads.flushing, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await uploads.flush()
    }

    @Test func sendsInRMsOrder() async throws {
        let u = uploads()
        var shown: [Int?] = []
        u.onShown = { shown.append($0.photoId) }
        try await add(u, car: 24)
        try await settle(u)
        #expect(await server.log == ["create", "41 display a-d", "41 thumb a-t", "41 original a-o"])
        #expect(await server.created == [.car(of: 24, takenAt: 5)])
        #expect(u.items.isEmpty)
        #expect(shown == [41])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty, "nothing left behind")
    }

    @Test func waitsOfflineAndSendsSmallCopiesOfAllFirst() async throws {
        await server.setOnline(false)
        let u = uploads()
        try await add(u, car: 24, "a")
        try await add(u, car: 7, "b")
        try await settle(u)
        #expect(u.waiting(eventId: 8, kind: .vehicle).count == 2)
        #expect(u.waitingCarPhoto(eventId: 8, participantId: 7) != nil)
        #expect(u.waitingCarPhoto(eventId: 9, participantId: 7) == nil, "another event")

        await server.setOnline(true)
        await u.flush()
        #expect(await server.log == [
            "create", "41 display a-d", "41 thumb a-t", "create", "42 display b-d", "42 thumb b-t",
            "41 original a-o", "42 original b-o",
        ])
        #expect(u.items.isEmpty)
    }

    @Test func carriesOnAfterTheAppWasClosed() async throws {
        await server.fail("thumb", .network("gone"))
        let first = uploads()
        try await add(first, car: 24)
        try await Task.sleep(for: .milliseconds(60))
        first.stop()
        #expect(await server.log == ["create", "41 display a-d"])

        let second = uploads()
        #expect(second.waiting(eventId: 8, kind: .vehicle).count == 1)
        await second.flush()
        #expect(await server.log == ["create", "41 display a-d", "41 thumb a-t", "41 original a-o"])
    }

    @Test func letsGoOfOldPhotos() async throws {
        await server.setOnline(false)
        let first = uploads()
        try await add(first, car: 24)
        first.stop()
        time += PhotoUploads.keepFor + 1
        #expect(uploads().items.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func aRetakeReplacesThePhotoStillWaiting() async throws {
        await server.setOnline(false)
        let u = uploads()
        try await add(u, car: 24, "old")
        try await add(u, car: 24, "new")
        #expect(u.items.count == 1)
        await server.setOnline(true)
        try await settle(u)
        #expect(await server.log == ["create", "41 display new-d", "41 thumb new-t", "41 original new-o"])
    }

    /// The thumbnail arrived but its answer didn't: sending it again gets "already complete".
    @Test func aLostAnswerIsntARefusal() async throws {
        await server.loseAnswer(to: .thumb)
        let u = uploads()
        try await add(u, car: 24)
        try await settle(u)
        #expect(await server.log.suffix(2) == ["41 thumb a-t", "41 original a-o"])
        #expect(u.lastRefusal == nil)
        #expect(u.items.isEmpty)
    }

    @Test func aRealRefusalIsShownAndDropped() async throws {
        await server.fail("create", .server(status: 409, code: "conflict", message: "Photos are turned off for this club"))
        await server.fail("display", .server(status: 409, code: "conflict", message: "That entry was removed"))
        let u = uploads()
        try await add(u, car: 24)
        try await settle(u)
        #expect(u.lastRefusal == "Photos are turned off for this club")
        #expect(u.items.isEmpty)
        try await add(u, car: 25)
        try await settle(u)
        #expect(u.lastRefusal == "That entry was removed")
        #expect(u.items.isEmpty)
    }

    @Test func startsAgainWhenRMForgotTheUpload() async throws {
        await server.fail("thumb", .network("gone"))
        let u = uploads()
        try await add(u, car: 24)
        try await Task.sleep(for: .milliseconds(60))
        await server.forgetPhotos()
        await u.flush()
        #expect(await server.log == [
            "create", "41 display a-d", "create", "42 display a-d", "42 thumb a-t", "42 original a-o",
        ])
    }

    @Test func keepsPhotosUntilSignedInAgain() async throws {
        await server.fail("display", .server(status: 401, code: "unauthorized", message: "Sign in"))
        let u = uploads()
        try await add(u, car: 24)
        try await settle(u)
        #expect(u.items.count == 1)
        #expect(u.needSignIn.count == 1)
        #expect(u.lastRefusal == nil)
        u.signedIn()
        try await settle(u)
        #expect(u.items.isEmpty)
    }

    /// 507: RM's disk is low. The photo waits a minute, and others aren't held up.
    @Test func waitsWhenTheServersDiskIsLow() async throws {
        await server.fail("original", .server(status: 507, code: "conflict", message: "Low on disk space"))
        let u = uploads()
        try await add(u, car: 24, "a")
        try await settle(u)
        #expect(u.serverDiskLow)
        #expect(u.waiting(eventId: 8, kind: .vehicle).count == 0, "RM shows it already")
        #expect(u.items.count == 1)
        #expect(await server.log.count == 3)
        time += 61
        await u.flush()
        #expect(await server.log.last == "41 original a-o")
        #expect(u.items.isEmpty)
        #expect(!u.serverDiskLow)
    }

    /// A Wi-Fi sign-in page or another server at RM's address mustn't cost anyone their photo.
    @Test func anAnswerThatIsntRMsKeepsThePhoto() async throws {
        await server.fail("create", .unexpected("The server’s answer wasn’t what AXti.me RM sends."))
        await server.fail("display", .server(status: 404, code: "http_404", message: "The server answered 404."))
        let u = uploads()
        try await add(u, car: 24)
        for _ in 0..<3 {
            try await settle(u)
            #expect(u.lastRefusal == nil)
            time += 61
        }
        try await settle(u)
        #expect(u.items.isEmpty)
        #expect(await server.log.count == 4)
    }

    @Test func aRefusedOriginalLeavesThePhotoAlone() async throws {
        await server.fail("original", .server(status: 404, code: "not_found", message: "Photo not found"))
        let u = uploads()
        try await add(u, car: 24)
        try await settle(u)
        #expect(u.items.isEmpty)
        #expect(u.lastRefusal == nil)
    }

    /// The last copy got through but its answer didn't, and then the volunteer removed the photo:
    /// RM has to hear about it.
    @Test func removingAStartedPhotoRemovesItOnRM() async throws {
        await server.loseAnswer(to: .thumb)
        let u = uploads()
        try await add(u, car: 24)
        try await Task.sleep(for: .milliseconds(60))
        let item = try #require(u.items.first)
        u.cancel(item.id)
        #expect(u.waiting(eventId: 8, kind: .vehicle).count == 0)
        try await settle(u)
        #expect(await server.log.last == "delete 41")
        #expect(u.items.isEmpty)
    }

    @Test func removingAPhotoRMNeverHeardOfIsJustForgotten() async throws {
        await server.setOnline(false)
        let u = uploads()
        try await add(u, car: 24)
        u.cancel(u.items[0].id)
        #expect(u.items.isEmpty)
        await server.setOnline(true)
        try await settle(u)
        #expect(await server.log.isEmpty)
    }

    /// The laptop came back at another address: its unsent photos move to the new queue, other
    /// events' photos stay put.
    @Test func adoptsPhotosKeptForAnOldAddress() async throws {
        await server.setOnline(false)
        let old = PhotoUploads(sender: server, directory: directory.appending(path: "old"), retryEvery: .seconds(600))
        try await add(old, car: 24)
        let other = Event(id: 8, clubId: 2, name: "Another Event", date: "2026-11-01", isLive: false, conePenaltyMs: 2000)
        try await old.add(.car(of: 3, takenAt: nil), event: other, files: [.display: Data(), .thumb: Data(), .original: Data()])
        old.stop()

        let new = PhotoUploads(sender: server, directory: directory.appending(path: "new"), retryEvery: .seconds(600))
        new.adopt(.sample)
        #expect(new.items.map(\.photo.participantId) == [24])
        await server.setOnline(true)
        try await settle(new)
        #expect(await server.log.count == 4)
        let left = PhotoUploads(sender: server, directory: directory.appending(path: "old"))
        #expect(left.items.map(\.photo.participantId) == [3])
    }

    /// A server that hangs up on one original doesn't get it again at once, or hold up the rest.
    @Test func originalsTakeTurnsAfterALostConnection() async throws {
        await server.fail("original", .network("The connection was lost."))
        let u = uploads()
        try await add(u, car: 24, "a")
        try await Task.sleep(for: .milliseconds(60))
        try await add(u, car: 7, "b")
        try await settle(u)
        #expect(await server.log.last == "42 original b-o")
        #expect(u.items.count == 1)
        time += 4
        await u.flush()
        #expect(await server.log.last == "41 original a-o")
    }

    /// Between RM taking a photo and the entry list showing it, the row shows the new photo.
    @Test func showsTheNewPhotoUntilTheListCatchesUp() async throws {
        let u = uploads()
        let images = PhotoImages(fetch: { _, _ in throw RMError.network("offline") }, directory: directory)
        let desk = CarPhotos(event: .sample, canEdit: true, uploads: u, images: images, remove: { _ in })
        var car = entry(24, "24", "Kerry", "Marlowe")
        car.vehiclePhotoId = 12
        await desk.add(.file(TestPhoto.file(TestPhoto.halves(400, 300))), for: car)
        try await settle(u)
        #expect(u.items.isEmpty)
        #expect(desk.spot(of: car) == .photo(41))
        car.vehiclePhotoId = 41
        desk.entriesChanged([car])
        // Another desk removes it: no stale photo.
        car.vehiclePhotoId = nil
        desk.entriesChanged([car])
        #expect(desk.spot(of: car) == .empty)
    }

    @Test func carPhotosShowsWhatIsWaiting() async throws {
        await server.setOnline(false)
        let u = uploads()
        let images = PhotoImages(fetch: { _, _ in throw RMError.network("offline") }, directory: directory)
        let desk = CarPhotos(event: .sample, canEdit: true, uploads: u, images: images, remove: { _ in })
        let grid = CarPhotos(event: .sample, canEdit: false, uploads: u, images: images, remove: { _ in })
        var car = entry(24, "24", "Kerry", "Marlowe")
        #expect(desk.spot(of: car) == .empty)
        car.vehiclePhotoId = 12
        #expect(desk.spot(of: car) == .photo(12))

        await desk.add(.file(TestPhoto.file(TestPhoto.halves(400, 300))), for: car)
        guard case .waiting = desk.spot(of: car) else { return #expect(Bool(false), "waiting to send") }
        #expect(desk.waitingCount == 1)
        #expect(grid.spot(of: car) == .photo(12))
        #expect(await desk.removePhoto(of: car))
        #expect(desk.spot(of: car) == .photo(12), "the photo RM has is still there")

        await desk.add(.file(Data("no".utf8)), for: car)
        #expect(desk.problem != nil)
        #expect(u.items.isEmpty)
    }
}

// MARK: - The requests themselves

/// Answers `RMClient`'s requests from a closure and keeps them.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let method: String, path: String, headers: [String: String], body: Data
    }
    nonisolated(unsafe) static var requests: [Request] = []
    nonisolated(unsafe) static var answer: (status: Int, body: String) = (200, "{}")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[..<n]) }
            stream.close()
        }
        Self.requests.append(Request(
            method: request.httpMethod ?? "", path: request.url?.path ?? "",
            headers: request.allHTTPHeaderFields ?? [:], body: body))
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.answer.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
struct PhotoRequestTests {
    let client: RMClient

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        client = RMClient(baseURL: URL(string: "http://rm.test:5181")!, session: URLSession(configuration: config))
        StubProtocol.requests = []
    }

    @Test func startsACarPhoto() async throws {
        StubProtocol.answer = (201, #"{"photo":{"id":41,"eventId":8,"kind":"vehicle","status":"uploading"}}"#)
        let photo = try await client.createPhoto(eventId: 8, photo: .car(of: 345, takenAt: 1_765_000_000_000))
        #expect(photo.id == 41)
        let sent = try #require(StubProtocol.requests.first)
        #expect(sent.method == "POST" && sent.path == "/api/v1/events/8/photos")
        #expect(sent.headers["Content-Type"] == "application/json")
        let body = try #require(JSONValue.parse(String(decoding: sent.body, as: UTF8.self)))
        // RM refuses keys it doesn't know, so nothing extra.
        #expect(body == .object(["kind": .string("vehicle"), "participantId": .number(345), "takenAt": .number(1_765_000_000_000)]))
    }

    @Test func sendsEachCopyAsItIs() async throws {
        StubProtocol.answer = (200, #"{"photo":{"id":41},"seq":3}"#)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        try Data([0xff, 0xd8, 0xff]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for copy in PhotoCopy.allCases { try await client.putPhoto(id: 41, copy: copy, file: file) }
        #expect(StubProtocol.requests.map(\.path) == ["/api/v1/photos/41/display", "/api/v1/photos/41/thumb", "/api/v1/photos/41/original"])
        for sent in StubProtocol.requests {
            #expect(sent.method == "PUT")
            #expect(sent.headers["X-AXTime-Upload"] == "1")
            #expect(sent.headers["Content-Type"] == "image/jpeg")
        }
    }

    @Test func onlyRMsAnswerCounts() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        StubProtocol.answer = (200, "<html>Welcome to Fairground Wi-Fi</html>")
        await #expect(throws: RMError.self) { try await client.putPhoto(id: 41, copy: .display, file: file) }
        StubProtocol.answer = (507, #"{"error":{"code":"conflict","message":"This computer is low on disk space"}}"#)
        await #expect(throws: RMError.server(status: 507, code: "conflict", message: "This computer is low on disk space")) {
            try await client.putPhoto(id: 41, copy: .display, file: file)
        }
    }

    @Test func readsAndRemoves() async throws {
        StubProtocol.answer = (200, "jpeg")
        #expect(try await client.photoData(id: 41, copy: .thumb) == Data("jpeg".utf8))
        #expect(try await client.hasPhoto(id: 41))
        try await client.deletePhoto(id: 41)
        #expect(StubProtocol.requests.last?.method == "DELETE")
        #expect(StubProtocol.requests.map(\.path) == ["/api/v1/photos/41/thumb.jpg", "/api/v1/photos/41/thumb.jpg", "/api/v1/photos/41"])
        StubProtocol.answer = (404, #"{"error":{"code":"not_found","message":"Photo not found"}}"#)
        #expect(try await client.hasPhoto(id: 41) == false)
    }

    @Test func clubsSayWhetherTheyUsePhotos() async throws {
        StubProtocol.answer = (200, #"{"items":[{"id":1,"name":"A","shortName":"a","photosEnabled":true},{"id":2,"name":"B","shortName":"b"}]}"#)
        let clubs = try await client.clubs()
        #expect(clubs.map(\.photosEnabled) == [true, nil])
    }
}
