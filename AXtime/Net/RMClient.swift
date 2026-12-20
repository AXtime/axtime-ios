// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Why a request to RM failed.
enum RMError: Error, LocalizedError, Equatable {
    /// The server answered with an error (`{ error: { code, message } }`).
    case server(status: Int, code: String, message: String)
    /// No answer: Wi-Fi dropped, wrong address, server off. Worth retrying.
    case network(String)
    /// The answer wasn't what an RM server sends.
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .server(_, _, let message): message
        case .network(let message): "Can’t reach the server. \(message)"
        case .unexpected(let message): message
        }
    }

    /// True when sending the same request later might work.
    /// RM didn't accept the session (expired PIN sign-in): signing in again fixes it.
    var needsSignIn: Bool {
        if case .server(let status, _, _) = self { return status == 401 || status == 403 }
        return false
    }

    var isTransient: Bool {
        switch self {
        case .network: true
        case .server(let status, _, _): status >= 500 || status == 429
        case .unexpected: false
        }
    }
}

/// RM's JSON API under `/api/v1`. Reads are plain GETs; writes send JSON, as RM requires. The
/// worker session is the `axt_sid` cookie, kept by URLSession's shared cookie storage.
struct RMClient: Sendable {
    let baseURL: URL
    var session: URLSession = .shared

    func health() async throws -> Health { try await get("health") }

    /// What this RM supports (`entry-codes`, …). Older RMs have no `/connect`.
    func connectInfo() async throws -> ConnectInfo { try await get("connect") }

    func clubs() async throws -> [Club] {
        try await get("clubs", as: Items<Club>.self).items
    }

    func events(clubId: Int) async throws -> [Event] {
        try await get("clubs/\(clubId)/events", as: Items<Event>.self).items
    }

    func event(id: Int) async throws -> Event {
        try await get("events/\(id)", as: EventEnvelope.self).event
    }

    /// One page of the event's finished runs, oldest first (public, like the results sheet).
    /// The `runs` stream only starts with the last 50, so the Results tab reads the rest here.
    func finishedRuns(eventId: Int, limit: Int = 1000, offset: Int = 0) async throws -> RunsPage {
        try await get("events/\(eventId)/runs", query: [
            URLQueryItem(name: "status", value: "F"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
        ])
    }

    func workerRoles(eventId: Int) async throws -> [WorkerRole] {
        try await get("events/\(eventId)/worker-roles", as: Items<WorkerRole>.self).items
    }

    func drivers(eventId: Int) async throws -> [Driver] {
        try await get("events/\(eventId)/participants", as: Items<Driver>.self).items
    }

    /// Whether this device is still signed in (`GET /auth/me` has a role): a restart of the
    /// public demo ends every sign-in.
    func isSignedIn() async throws -> Bool {
        struct Me: Decodable { var role: String? }
        return try await get("auth/me", as: Me.self).role != nil
    }

    /// Signs in with a role PIN; RM answers with the session cookie and what the role may do
    /// (e.g. `checkin.drivers`, `registration.manage`).
    @discardableResult
    func workerLogin(eventId: Int, role: String, pin: String) async throws -> Set<String> {
        struct Me: Decodable { var permissions: [String]? }
        let body = try JSONEncoder().encode(["role": role, "pin": pin])
        let data = try await send("POST", "events/\(eventId)/worker-login", body: body)
        return Set((try? JSONDecoder().decode(Me.self, from: data))?.permissions ?? [])
    }

    /// `PUT /runs/:id/cones` with a change from the Cone Counter.
    func setCones(runId: Int, change: ConeChange.Body) async throws {
        _ = try await send("PUT", "runs/\(runId)/cones", body: try JSONEncoder().encode(change))
    }

    /// The event's entries. Roles that may see the full list (Tech Inspector) also get the
    /// tech fields; others get the public view.
    func entries(eventId: Int) async throws -> [Entry] {
        try await get("events/\(eventId)/participants", as: Items<Entry>.self).items
    }

    /// `GET /events/:id/entry-code?code=`: the driver a car label names. Public.
    func entryCode(eventId: Int, code: String) async throws -> EntryCodeAnswer {
        try await get("events/\(eventId)/entry-code", query: [URLQueryItem(name: "code", value: code)])
    }

    // MARK: - Car Queuer

    /// `POST /events/:id/queue`: puts the driver at the back of the queue.
    /// `overrideCheck` queues a driver the event's queue check refuses (`override: true`); RM
    /// takes it only from roles that run timing (`timing.manage`), and answers anyone else 403.
    func queueAdd(eventId: Int, participantId: Int, overrideCheck: Bool = false) async throws {
        struct Body: Encodable {
            let participantId: Int
            let overrideCheck: Bool?
            enum CodingKeys: String, CodingKey { case participantId, overrideCheck = "override" }
        }
        let body = try JSONEncoder().encode(
            Body(participantId: participantId, overrideCheck: overrideCheck ? true : nil))
        _ = try await send("POST", "events/\(eventId)/queue", body: body)
    }

    /// `DELETE /runs/:id/queue`: takes a queued car out; the cars behind move up.
    func queueRemove(runId: Int) async throws {
        _ = try await send("DELETE", "runs/\(runId)/queue", body: Data("{}".utf8))
    }

    /// `PUT /events/:id/queue/order`: the new order and the order the screen saw, so RM refuses
    /// the move (409) if another screen changed the queue in between.
    func queueOrder(eventId: Int, runIds: [Int], from: [Int]) async throws {
        let body = try JSONEncoder().encode(["runIds": runIds, "fromRunIds": from])
        _ = try await send("PUT", "events/\(eventId)/queue/order", body: body)
    }

    // MARK: - Tech Inspector

    /// `POST /participants/:id/tech`: passed or not, with an optional note.
    func setTech(participantId: Int, passed: Bool, note: String?) async throws {
        struct Body: Encodable { let value: Bool; let note: String? }
        _ = try await send("POST", "participants/\(participantId)/tech", body: try JSONEncoder().encode(Body(value: passed, note: note)))
    }

    // MARK: - Registration check-in

    func seasonClasses(seasonId: Int) async throws -> [SeasonClass] {
        try await get("seasons/\(seasonId)/classes", as: Items<SeasonClass>.self).items
    }

    /// `POST /participants/:id/check-in` or `/paid` with `{value}`.
    func setFlag(_ flag: CheckInWrite.Flag, participantId: Int, value: Bool) async throws {
        _ = try await send("POST", "participants/\(participantId)/\(flag.rawValue)", body: try JSONEncoder().encode(["value": value]))
    }

    /// `PATCH /participants/:id`: the fields the check-in desk may fix.
    func updateEntry(id: Int, fix: EntryFix) async throws -> Entry {
        let data = try await send("PATCH", "participants/\(id)", body: try JSONEncoder().encode(fix))
        return try decode(EntryEnvelope.self, data).participant
    }

    /// `POST /events/:id/participants`: a walk-up entry (Registrar only).
    func createEntry(eventId: Int, walkUp: WalkUp) async throws -> Entry {
        let data = try await send("POST", "events/\(eventId)/participants", body: try JSONEncoder().encode(walkUp))
        return try decode(EntryEnvelope.self, data).participant
    }

    // MARK: - Photos

    /// `POST /events/:id/photos`: starts a photo; its files follow.
    func createPhoto(eventId: Int, photo: NewPhoto) async throws -> Photo {
        let data = try await send("POST", "events/\(eventId)/photos", body: try JSONEncoder().encode(photo))
        return try decode(PhotoEnvelope.self, data).photo
    }

    /// `PUT /photos/:id/display`, `/thumb` or `/original`: the JPEG itself, with the header RM
    /// asks for instead of JSON.
    func putPhoto(id: Int, copy: PhotoCopy, file: URL) async throws {
        var request = URLRequest(url: url("photos/\(id)/\(copy.rawValue)"))
        request.httpMethod = "PUT"
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-AXTime-Upload")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Restarts whenever bytes get through, so it's the longest stall, not the whole upload.
        request.timeoutInterval = 30
        let data = try await perform(request, uploading: file)
        // Only RM's own answer counts: a Wi-Fi sign-in page also says 200.
        _ = try decode(PhotoEnvelope.self, data)
    }

    func hasPhoto(id: Int) async throws -> Bool {
        do {
            _ = try await photoData(id: id, copy: .thumb)
            return true
        } catch RMError.server(let status, let code, _) where status == 404 && code == "not_found" {
            return false
        }
    }

    /// `GET /photos/:id/thumb.jpg`, `display.jpg` or `original.jpg`.
    func photoData(id: Int, copy: PhotoCopy) async throws -> Data {
        var request = URLRequest(url: url("photos/\(id)/\(copy.rawValue).jpg"))
        request.timeoutInterval = 15
        // `PhotoImages` keeps the files; a second copy in the shared cache is no use.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return try await perform(request)
    }

    func deletePhoto(id: Int) async throws {
        _ = try await send("DELETE", "photos/\(id)", body: Data("{}".utf8))
    }

    // MARK: - Event photos

    func photoUploadInfo(eventId: Int) async throws -> PhotoUploadInfo {
        try await get("events/\(eventId)/photo-upload")
    }

    /// `POST /events/:id/photo-sessions`: a sign-in without a PIN that can only send photos.
    func startPhotoSession(eventId: Int) async throws {
        _ = try await send("POST", "events/\(eventId)/photo-sessions", body: Data("{}".utf8))
    }

    /// The photos this sign-in sent, in every state.
    func myPhotos(eventId: Int) async throws -> [EventPhoto] {
        try await get(
            "events/\(eventId)/photos", query: [URLQueryItem(name: "mine", value: "1")],
            as: Items<EventPhoto>.self).items
    }

    /// The photos to check, in the states given (approvers only).
    func photos(eventId: Int, statuses: [EventPhoto.Status]) async throws -> [EventPhoto] {
        let list = statuses.map(\.rawValue).joined(separator: ",")
        return try await get(
            "events/\(eventId)/photos", query: [URLQueryItem(name: "status", value: list)],
            as: Items<EventPhoto>.self).items
    }

    func updatePhoto(id: Int, edit: PhotoEdit) async throws -> EventPhoto {
        struct Envelope: Decodable { let photo: EventPhoto }
        let data = try await send("PATCH", "photos/\(id)", body: try JSONEncoder().encode(edit))
        return try decode(Envelope.self, data).photo
    }

    /// `POST /events/:id/photos/approve`: the ids that were still waiting, now approved.
    func approvePhotos(eventId: Int, ids: [Int]) async throws -> [Int] {
        struct Answer: Decodable { let approved: [Int] }
        let data = try await send("POST", "events/\(eventId)/photos/approve", body: try JSONEncoder().encode(["photoIds": ids]))
        return try decode(Answer.self, data).approved
    }

    /// `POST /events/:id/photo-blocks`: whoever sent the photo can't send more to this event, and
    /// their waiting photos are rejected (the ids RM answers). RM refuses it for the event's team.
    func blockUploader(eventId: Int, photoId: Int) async throws -> [Int] {
        struct Answer: Decodable { let rejected: [Int] }
        let data = try await send("POST", "events/\(eventId)/photo-blocks", body: try JSONEncoder().encode(["photoId": photoId]))
        return try decode(Answer.self, data).rejected
    }

    /// Ends this device's sign-in on RM.
    func signOut() async throws {
        _ = try await send("POST", "auth/logout", body: Data("{}".utf8))
    }

    // MARK: - Plumbing

    private struct PhotoEnvelope: Decodable { let photo: Photo }

    private struct EntryEnvelope: Decodable { let participant: Entry }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw RMError.unexpected("The server’s answer wasn’t what AXti.me RM sends.")
        }
    }

    private struct Items<T: Decodable>: Decodable { let items: [T] }
    private struct EventEnvelope: Decodable { let event: Event }

    private func url(_ path: String) -> URL {
        baseURL.appending(path: "api/v1/\(path)")
    }

    private func get<T: Decodable>(
        _ path: String, query: [URLQueryItem] = [], as type: T.Type = T.self
    ) async throws -> T {
        var request = URLRequest(url: query.isEmpty ? url(path) : url(path).appending(queryItems: query))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 8
        let data = try await perform(request)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw RMError.unexpected("The server’s answer wasn’t what AXti.me RM sends.")
        }
    }

    private func send(_ method: String, _ path: String, body: Data) async throws -> Data {
        var request = URLRequest(url: url(path))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 8
        return try await perform(request)
    }

    private func perform(_ request: URLRequest, uploading file: URL? = nil) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            if let file {
                // Straight from disk: an original can be 30 MB.
                (data, response) = try await session.upload(for: request, fromFile: file)
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw RMError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw RMError.unexpected("No HTTP answer.")
        }
        guard (200..<300).contains(http.statusCode) else {
            if let body = try? JSONDecoder().decode(APIErrorBody.self, from: data) {
                throw RMError.server(
                    status: http.statusCode, code: body.error.code, message: body.error.bestMessage)
            }
            throw RMError.server(
                status: http.statusCode, code: "http_\(http.statusCode)",
                message: "The server answered \(http.statusCode).")
        }
        return data
    }
}

/// The reads the Car Queuer and Tech Inspector screens make. `RMClient` does them for real; tests
/// use a fake.
protocol EventReader: Sendable {
    func event(id: Int) async throws -> Event
    func entries(eventId: Int) async throws -> [Entry]
    func seasonClasses(seasonId: Int) async throws -> [SeasonClass]
}

/// The registration changes check-in makes straight away (not through the outbox), because the
/// desk needs RM's answer: a number already taken, a class that doesn't exist.
protocol EntryEditor: Sendable {
    func updateEntry(id: Int, fix: EntryFix) async throws -> Entry
    func createEntry(eventId: Int, walkUp: WalkUp) async throws -> Entry
}

extension RMClient: EntryEditor {}

extension RMClient: EventReader {}

extension RMClient: EntryCodeLookup {}

extension RMClient: PhotoSender {}

/// What the event photo screens ask of RM. `RMClient` does it for real; tests use a fake.
protocol EventPhotoService: Sendable {
    func photoUploadInfo(eventId: Int) async throws -> PhotoUploadInfo
    func startPhotoSession(eventId: Int) async throws
    func workerLogin(eventId: Int, role: String, pin: String) async throws -> Set<String>
    func signOut() async throws
    func entries(eventId: Int) async throws -> [Entry]
    func myPhotos(eventId: Int) async throws -> [EventPhoto]
    func deletePhoto(id: Int) async throws
    func photos(eventId: Int, statuses: [EventPhoto.Status]) async throws -> [EventPhoto]
    func updatePhoto(id: Int, edit: PhotoEdit) async throws -> EventPhoto
    func approvePhotos(eventId: Int, ids: [Int]) async throws -> [Int]
    func blockUploader(eventId: Int, photoId: Int) async throws -> [Int]
}

extension RMClient: EventPhotoService {}
