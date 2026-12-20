// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
@testable import AXtime

/// RM's event photo answers, without a server.
actor FakePhotoService: EventPhotoService {
    var info = PhotoUploadInfo(
        enabled: true, needsPin: false, signedIn: false, otherSignIn: false, needsApproval: true, open: true,
        limits: .init(cars: 20, caption: 200, credit: 80))
    var list: [EventPhoto] = []
    var online = true
    private(set) var log: [String] = []
    private(set) var edits: [PhotoEdit] = []

    func set(_ change: @Sendable (inout PhotoUploadInfo) -> Void) { change(&info) }
    func setList(_ photos: [EventPhoto]) { list = photos }
    func setOnline(_ value: Bool) { online = value }
    private func check() throws { if !online { throw RMError.network("offline") } }

    func photoUploadInfo(eventId: Int) async throws -> PhotoUploadInfo { try check(); return info }
    func startPhotoSession(eventId: Int) async throws {
        try check()
        log.append("session")
        info.signedIn = true
    }
    func workerLogin(eventId: Int, role: String, pin: String) async throws -> Set<String> {
        log.append("login \(role)")
        guard pin == "123456" else { throw RMError.server(status: 401, code: "unauthorized", message: "Wrong PIN") }
        info.signedIn = true
        return ["photos.upload"]
    }
    func signOut() async throws {
        log.append("logout")
        info.otherSignIn = false
    }
    func entries(eventId: Int) async throws -> [Entry] {
        var shy = entry(3, "3", "No", "Tags")
        shy.photoOptOut = true
        return [entry(1, "24", "Kerry", "Marlowe"), entry(2, "7", "Sam", "Ortiz"), shy,
                entry(4, "0001", "UNKNOWN", "DRIVER", placeholder: true)]
    }
    func myPhotos(eventId: Int) async throws -> [EventPhoto] { try check(); return list }
    func deletePhoto(id: Int) async throws {
        try check()
        log.append("delete \(id)")
        list.removeAll { $0.id == id }
    }
    func photos(eventId: Int, statuses: [EventPhoto.Status]) async throws -> [EventPhoto] {
        try check()
        return list.filter { statuses.contains($0.status) }
    }
    func updatePhoto(id: Int, edit: PhotoEdit) async throws -> EventPhoto {
        try check()
        edits.append(edit)
        var photo = list.first { $0.id == id }!
        if let status = edit.status { photo.status = status }
        return photo
    }
    func approvePhotos(eventId: Int, ids: [Int]) async throws -> [Int] {
        try check()
        log.append("approve \(ids)")
        return ids
    }
    func blockUploader(eventId: Int, photoId: Int) async throws -> [Int] {
        try check()
        log.append("block \(photoId)")
        return [1, 2]
    }
}

func eventPhoto(_ id: Int, _ status: EventPhoto.Status, caption: String = "", cars: [Int] = []) -> EventPhoto {
    EventPhoto(id: id, status: status, caption: caption, credit: "",
               cars: cars.map { .init(participantId: $0, carNumber: "\($0)", className: "CS") })
}

@MainActor
final class EventPhotoTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "event-photos-\(UUID().uuidString)")
    let server = FakePhotoServer()
    let service = FakePhotoService()
    var signIns: [Set<String>] = []
    var time = Date(timeIntervalSince1970: 1_800_000_000)

    deinit { try? FileManager.default.removeItem(at: directory) }

    func model() -> EventPhotosModel {
        EventPhotosModel(
            event: .sample, service: service,
            uploads: PhotoUploads(
                sender: server, directory: directory, retryEvery: .seconds(600), now: { [unowned self] in time }),
            onSignIn: { [unowned self] in signIns.append($0) })
    }

    let picture = PickedPhoto.file(TestPhoto.file(TestPhoto.halves(120, 90)))

    /// As in PhotoUploadTests: a pass already under way ends before the extra one.
    func settle(_ m: EventPhotosModel) async throws {
        try await Task.sleep(for: .milliseconds(60))
        let deadline = ContinuousClock.now + .seconds(30)
        while m.uploads.flushing, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await m.uploads.flush()
    }

    @Test func asksForWhatIsMissing() async {
        let m = model()
        #expect(m.gate == .loading)
        await m.refresh()
        #expect(m.gate == .ready, "anyone may send")
        #expect(await service.log.isEmpty, "no sign-in until there's something to send")
        await service.set { $0.open = false }
        await m.refresh()
        #expect(m.gate == .closed)
        await service.set { $0.signedIn = true }
        await m.refresh()
        #expect(m.gate == .ready, "volunteers may send on any day")
        await service.set { $0.enabled = false }
        await m.refresh()
        #expect(m.gate == .off)
        await service.set { $0 = PhotoUploadInfo(enabled: true, needsPin: true, signedIn: false, otherSignIn: true, needsApproval: true, open: true, limits: .init(cars: 1, caption: 1, credit: 1)) }
        await m.refresh()
        #expect(m.gate == .otherSignIn)
        await service.set { $0.open = false }
        await m.refresh()
        #expect(m.gate == .closed, "no signing out for nothing")
        await service.set { $0.open = true }
        await m.signOut()
        #expect(m.gate == .pin)
        await m.signIn(pin: "000000")
        #expect(m.problem == "Wrong PIN")
        await m.signIn(pin: "123456")
        #expect(m.gate == .ready && m.problem == nil)
        #expect(signIns == [[], ["photos.upload"]])
    }

    @Test func tagsOnlyCarsThatMayBeTagged() async {
        let m = model()
        await m.refresh()
        #expect(m.cars.map(\.carNumber) == ["7", "24"])
    }

    @Test func sendsWithTagsCaptionAndCredit() async throws {
        let m = model()
        await m.refresh()
        await m.send([picture, picture], cars: [1], caption: " Fast! ", credit: "A. Tester")
        try await settle(m)
        #expect(await service.log == ["session"])
        #expect(signIns == [["photos.upload"]])
        let sent = await server.created
        #expect(sent.count == 2)
        #expect(sent[0] == .event(cars: [1], caption: "Fast!", credit: "A. Tester", takenAt: sent[0].takenAt))
        #expect(m.uploads.items.isEmpty && m.preparing == 0)

        // RM takes no keys it doesn't know for an event photo.
        let body = try #require(JSONValue.parse(String(decoding: JSONEncoder().encode(sent[0]), as: UTF8.self)))
        guard case .object(let keys) = body else { return #expect(Bool(false)) }
        #expect(Set(keys.keys).isSubset(of: ["kind", "participantIds", "caption", "credit", "takenAt"]))
        #expect(keys["kind"] == .string("event"))
    }

    /// Two event photos are two photos: only a car's retake replaces.
    @Test func keepsEveryEventPhotoWhileOffline() async throws {
        let m = model()
        await m.refresh()
        await server.setOnline(false)
        await service.setOnline(false)
        await m.send([picture], cars: [], caption: "one", credit: "")
        await m.send([picture], cars: [], caption: "two", credit: "")
        #expect(m.waiting.map(\.photo.caption) == ["two", "one"], "newest first")
        #expect(m.problem == nil, "waiting is what's meant to happen")
    }

    /// Only the sign-in that started an event photo may finish it.
    @Test func startsOverWithANewSignIn() async throws {
        let m = model()
        await m.refresh()
        await server.fail("thumb", .server(status: 401, code: "unauthorized", message: "Sign in first"))
        await m.send([picture], cars: [], caption: "", credit: "")
        try await settle(m)
        // The answer to the thumbnail came after `send` had signed in.
        #expect(m.waiting.count == 1)
        #expect(m.waiting.first?.photoId == nil)
        #expect(m.uploads.notes.values.first == "Sign in first")
        await service.set { $0.signedIn = false }
        await m.refresh()
        try await settle(m)
        #expect(await service.log == ["session", "session"])
        #expect(await server.log.filter { $0 == "create" }.count == 2)
        #expect(m.waiting.isEmpty)
    }

    @Test func theHourlyLimitIsAWaitNotARefusal() async throws {
        let m = model()
        await m.refresh()
        await server.fail("create", .server(status: 429, code: "conflict", message: "That’s 50 photos in an hour."))
        await server.fail("create", .server(status: 409, code: "conflict", message: "Too many photos are waiting for approval."))
        await m.send([picture], cars: [], caption: "", credit: "")
        try await settle(m)
        #expect(m.uploads.notes[m.waiting[0].id] == "That’s 50 photos in an hour.")
        time += 61
        try await settle(m)
        #expect(m.uploads.notes[m.waiting[0].id] == "Too many photos are waiting for approval.")
        time += 61
        try await settle(m)
        #expect(m.waiting.isEmpty)
        #expect(m.uploads.lastRefusal == nil)
    }

    @Test func aRemovedCarCostsTheTagNotThePhoto() async throws {
        let m = model()
        await m.refresh()
        await server.fail("create", .server(status: 400, code: "validation", message: "Choose cars of this event"))
        await m.send([picture], cars: [9], caption: "Go", credit: "")
        try await settle(m)
        #expect(await server.created.map(\.participantIds) == [[]])
        #expect(await server.created.first?.caption == "Go")
    }

    /// RM counts an emoji as two or more.
    @Test func cutsTextTheWayRMCounts() {
        #expect(fitted("abc", 3) == "abc" && fitted("abcd", 3) == "abc")
        #expect(fitted(String(repeating: "🏁", count: 150), 200).utf16.count == 200)
        #expect(fitted("ab👩‍🔧", 4) == "ab", "never half an emoji")
    }

    @Test func refusedDetailsDontCostThePhoto() async throws {
        let m = model()
        await m.refresh()
        for _ in 0..<2 { await server.fail("create", .server(status: 400, code: "validation", message: "Use at most 200 characters")) }
        await m.send([picture], cars: [1], caption: "x", credit: "")
        try await settle(m)
        #expect(m.waiting.count == 1)
        #expect(m.uploads.notes.values.first == "Use at most 200 characters")
    }

    @Test func saysWhenARemovedPhotoMayStillArrive() async throws {
        let m = model()
        await m.refresh()
        await server.fail("thumb", .network("gone"))
        await m.send([picture], cars: [], caption: "", credit: "")
        await server.fail("delete", .server(status: 401, code: "unauthorized", message: "Sign in first"))
        await server.fail("thumb", .network("gone"))
        try await Task.sleep(for: .milliseconds(60))
        m.cancel(try #require(m.waiting.first))
        try await settle(m)
        #expect(m.uploads.items.isEmpty)
        #expect(m.uploads.lastRefusal != nil)
    }

    @Test func showsWhatBecameOfThem() async {
        await service.setList([eventPhoto(1, .approved), eventPhoto(2, .waiting), eventPhoto(3, .uploading)])
        let m = model()
        await m.refresh()
        #expect(m.sent.map(\.id) == [2, 1])
        await m.remove(m.sent[0])
        #expect(await service.log == ["delete 2"])
        #expect(m.sent.map(\.id) == [1])
    }
}

@MainActor
struct PhotoReviewTests {
    let service = FakePhotoService()

    func photo(_ id: Int, _ status: String) -> JSONValue {
        .object(["id": .number(Double(id)), "status": .string(status), "caption": .string(""), "credit": .string(""),
                 "cars": .array([]), "fromVisitor": .bool(true), "width": .number(4)])
    }

    @Test func followsTheReviewStream() async throws {
        let fake = FakeRealtime()
        let m = PhotoReviewModel(event: .sample, service: service, realtime: fake)
        m.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(fake.requests.contains { $0.1["stream"]?.stringValue == "photo-review" })
        fake.push("photo-review:init", .object([
            "eventId": .number(8), "seq": .number(1),
            "items": .array([photo(5, "waiting"), photo(4, "waiting"), photo(3, "approved"), photo(2, "rejected")]),
        ]))
        #expect(m.list.map(\.id) == [4, 5], "oldest first")
        #expect(m.count(.approved) == 1 && m.count(.hidden) == 0)
        m.selected = [4, 5]

        // Another approver dealt with one, and one was deleted.
        fake.push("photo-review:upsert", .object(["eventId": .number(8), "seq": .number(2), "photo": photo(4, "hidden")]))
        #expect(m.selected == [5])
        fake.push("photo-review:remove", .object(["eventId": .number(8), "seq": .number(3), "id": .number(5)]))
        #expect(m.selected.isEmpty && m.list.isEmpty)
        m.stop()
    }

    @Test func approvesTheTickedOnes() async {
        await service.setList([eventPhoto(1, .waiting), eventPhoto(2, .waiting), eventPhoto(3, .waiting)])
        let m = PhotoReviewModel(event: .sample, service: service, realtime: FakeRealtime())
        await m.reload()
        m.toggle(m.list[0])
        m.toggle(m.list[2])
        await m.approveSelected()
        #expect(await service.log == ["approve [1, 3]"])
        #expect(m.list.map(\.id) == [2])
        #expect(m.selected.isEmpty)

        await service.setOnline(false)
        m.toggle(m.list[0])
        await m.approveSelected()
        #expect(m.refusal != nil)
        #expect(m.selected == [2], "still ticked, to try again")

        // Dealt with elsewhere, or opened and hidden here: no longer ticked.
        await service.setOnline(true)
        #expect(await m.update(m.list[0], PhotoEdit(status: .hidden)))
        #expect(m.selected.isEmpty)
        m.filter = .waiting
    }

    @Test func blocksWhoSentAPhoto() async {
        await service.setList([eventPhoto(1, .waiting), eventPhoto(2, .waiting), eventPhoto(3, .waiting)])
        let m = PhotoReviewModel(event: .sample, service: service, realtime: FakeRealtime())
        await m.reload()
        m.toggle(m.list[1])
        #expect(await m.block(m.list[0]))
        #expect(await service.log == ["block 1"])
        #expect(m.list.map(\.id) == [3], "everything they had waiting is gone")
        #expect(m.selected.isEmpty)

        await service.setOnline(false)
        #expect(await m.block(m.list[0]) == false)
        #expect(m.refusal != nil && m.list.count == 1)
    }

    @Test func sendsOnlyWhatChanged() async throws {
        let before = eventPhoto(1, .waiting, caption: "Old", cars: [7, 3])
        let edit = PhotoEdit.changes(to: before, status: .approved, caption: " Old ", credit: "", cars: [3, 7])
        #expect(edit == PhotoEdit(status: .approved))
        #expect(String(decoding: try JSONEncoder().encode(edit), as: UTF8.self) == #"{"status":"approved"}"#)
        #expect(PhotoEdit.changes(to: before, status: nil, caption: "Old", credit: "", cars: [3, 7]).isEmpty)
        let more = PhotoEdit.changes(to: before, status: .waiting, caption: "New", credit: "Me", cars: [])
        #expect(more == PhotoEdit(caption: "New", credit: "Me", participantIds: []))
    }

    @Test func thePhotographerHasAScreen() {
        #expect(Route.screen(for: "photographer", event: .sample) == .eventPhotos(.sample))
        #expect(WorkerRole(role: "photographer", roleName: "Photographer").isSupported)
    }
}

@MainActor
struct PhotoSignInTests {
    /// Approving belongs to one event's sign-in, and ends when the sign-in is swapped.
    @Test func reviewIsForTheEventSignedInTo() throws {
        let name = "photo-signin-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let app = AppModel(defaults: defaults)
        let server = try ServerAddress.parse("127.0.0.1:1")
        app.resume(SavedSession(
            server: server, capabilities: ["event-photos"], event: .sample, role: "photographer",
            roleName: "Photographer", permissions: ["photos.moderate"], photosEnabled: true))
        defer { app.photoUploads?.stop() }
        #expect(app.path == [.eventPhotos(.sample)])
        #expect(app.hasEventPhotos(.sample))
        app.signedIn(event: .sample, role: WorkerRole(role: "photographer", roleName: "Photographer"), permissions: ["photos.moderate"])
        #expect(app.mayReviewPhotos(.sample))
        let other = Event(id: 9, clubId: 2, name: "Other", date: "2026-12-11", isLive: false, conePenaltyMs: 2000)
        #expect(!app.mayReviewPhotos(other))
        app.replacedSignIn(with: ["photos.upload"])
        #expect(!app.mayReviewPhotos(.sample))
        #expect(app.lastSession == nil)
    }
}
