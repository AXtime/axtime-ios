// SPDX-License-Identifier: MPL-2.0
import CryptoKit
import Foundation
import UIKit

/// What `POST /events/:id/photos` is sent to start a photo.
struct NewPhoto: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case vehicle, event }

    var kind: Kind
    /// The entry whose car this is.
    var participantId: Int?
    /// The cars in an event photo.
    var participantIds: [Int]?
    var caption: String?
    var credit: String?
    var takenAt: Int?

    static func car(of participantId: Int, takenAt: Int?) -> NewPhoto {
        NewPhoto(kind: .vehicle, participantId: participantId, takenAt: takenAt)
    }

    static func event(cars: [Int], caption: String, credit: String, takenAt: Int?) -> NewPhoto {
        NewPhoto(kind: .event, participantIds: cars, caption: caption, credit: credit, takenAt: takenAt)
    }
}

/// The requests that send a photo. `RMClient` makes them for real; tests use a fake.
protocol PhotoSender: Sendable {
    func createPhoto(eventId: Int, photo: NewPhoto) async throws -> Photo
    func putPhoto(id: Int, copy: PhotoCopy, file: URL) async throws
    /// Whether RM has this photo's small copies.
    func hasPhoto(id: Int) async throws -> Bool
    func deletePhoto(id: Int) async throws
}

/// A photo on its way to RM, with how far it got.
struct PhotoUpload: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let event: EventKey
    var photo: NewPhoto
    let addedAt: Date
    /// RM's id, once the photo is started.
    var photoId: Int?
    var sent: Set<PhotoCopy> = []
    /// Times RM had forgotten the photo and it was started again.
    var restarts = 0
    /// Removed here after RM had started it: what's left to do is tell RM.
    var isRemoved = false

    /// Enough to know an event again when its RM answers at another address.
    struct EventKey: Codable, Equatable, Sendable {
        let id: Int
        let name: String
        let date: String

        init(_ event: Event) {
            id = event.id
            name = event.name
            date = event.date
        }
    }

    var eventId: Int { event.id }

    /// RM shows the photo once the small copies are in; only the original may be left to send.
    var isShown: Bool { sent.isSuperset(of: PhotoCopy.small) }
    var nextCopy: PhotoCopy? { PhotoCopy.allCases.first { !sent.contains($0) } }
}

/// Photos waiting to reach RM. Like `Outbox`, but the files are large and kept on disk, so a
/// photo taken out of Wi-Fi range is sent later, even if iOS closed the app meanwhile. It
/// belongs to the app, not a screen: sending goes on while the volunteer works elsewhere.
///
/// Every photo's small copies go before any original, so the other screens see the cars first.
/// Each request is safe to repeat: a copy sent twice is recognised, and a photo RM no longer
/// knows is started again.
@MainActor
@Observable
final class PhotoUploads {
    private(set) var items: [PhotoUpload] = []
    /// Why the last photo couldn't be saved, for a message on screen.
    var lastRefusal: String?
    /// RM said its disk is low (507); photos wait until there's room.
    private(set) var serverDiskLow = false
    /// Photos RM won't take until this device signs in (again) with a PIN that may send them.
    private(set) var needSignIn: Set<UUID> = []
    /// What RM said about a photo that has to wait ("That's 50 photos in an hour…").
    private(set) var notes: [UUID: String] = [:]

    @ObservationIgnored private let sender: PhotoSender
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let retryEvery: Duration
    /// A pass is under way (tests wait for it rather than guess how long it takes).
    @ObservationIgnored private(set) var flushing = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Photos the server had trouble with, and when to try them again.
    @ObservationIgnored private var later: [UUID: (until: Date, tries: Int)] = [:]
    /// RM's ids of photos that went up since the app was opened, by upload.
    private(set) var shownAs: [UUID: Int] = [:]
    /// Called when RM has a photo's small copies, while the files are still here.
    @ObservationIgnored var onShown: ((PhotoUpload) -> Void)?

    /// Photos older than this are let go: the event's PINs, and the reason to send, are long past.
    static let keepFor: TimeInterval = 14 * 24 * 60 * 60

    init(
        sender: PhotoSender, directory: URL, retryEvery: Duration = .seconds(3),
        now: @escaping () -> Date = Date.init
    ) {
        self.sender = sender
        self.directory = directory
        self.retryEvery = retryEvery
        self.now = now
        load()
    }

    /// The folder for one server's unsent photos.
    static func directory(for server: URL, in root: URL = defaultRoot) -> URL {
        let key = SHA256.hash(data: Data(server.absoluteString.utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: key, directoryHint: .isDirectory)
    }

    static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Photos", directoryHint: .isDirectory)
    }

    // MARK: - What screens show

    /// Photos of the event, oldest first, that RM doesn't show yet.
    func waiting(eventId: Int, kind: NewPhoto.Kind) -> [PhotoUpload] {
        items.filter { $0.eventId == eventId && $0.photo.kind == kind && !$0.isShown && !$0.isRemoved }
    }

    /// The newest photo of an entry's car that RM doesn't show yet.
    func waitingCarPhoto(eventId: Int, participantId: Int) -> PhotoUpload? {
        waiting(eventId: eventId, kind: .vehicle).last { $0.photo.participantId == participantId }
    }

    func file(_ item: PhotoUpload, _ copy: PhotoCopy) -> URL {
        folder(item.id).appending(path: "\(copy.rawValue).jpg")
    }

    // MARK: - Changes

    /// Makes a photo's copies, saves them and sends them. `details` is told when it was taken.
    @discardableResult
    func add(_ picked: PickedPhoto, event: Event, details: (_ takenAt: Int?) -> NewPhoto) async throws -> UUID {
        // The phone may go in a pocket right after the shutter: time to get the photo on disk,
        // and then on its way.
        let app = UIApplication.shared
        let time = app.beginBackgroundTask(withName: "Save photo")
        defer {
            if app.applicationState == .background { finishInBackground() }
            app.endBackgroundTask(time)
        }
        let copies = try await Task.detached { try await PhotoCopyMaker.copies(of: picked) }.value
        return try await add(details(copies.takenAt), event: event, files: copies.files)
    }

    /// Saves the copies on the device, then sends them.
    @discardableResult
    func add(_ photo: NewPhoto, event: Event, files: [PhotoCopy: Data]) async throws -> UUID {
        let item = PhotoUpload(id: UUID(), event: .init(event), photo: photo, addedAt: now())
        let folder = folder(item.id)
        try await Task.detached {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for (copy, data) in files {
                    try data.write(
                        to: folder.appending(path: "\(copy.rawValue).jpg"),
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }.value
        // A retake replaces a photo of the same car that hasn't got through.
        if photo.kind == .vehicle {
            for old in items
            where old.photo.kind == .vehicle && old.eventId == event.id && !old.isRemoved && old.photo.participantId == photo.participantId {
                drop(old.id)
            }
        }
        items.append(item)
        save()
        start()
        return item.id
    }

    /// Forgets a photo that isn't on RM yet. One RM has started is removed there too: its last
    /// copy may be arriving right now.
    func cancel(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if item.photoId == nil {
            drop(id)
            save()
        } else {
            later[id] = nil
            change(id) { $0.isRemoved = true }
            start()
        }
    }

    /// The same laptop often comes back with another address (a router restart). Unsent photos
    /// of this very event, kept for the old address, join this queue.
    func adopt(_ event: Event) {
        let files = FileManager.default
        let root = directory.deletingLastPathComponent()
        let mine = PhotoUpload.EventKey(event)
        for other in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where other.lastPathComponent != directory.lastPathComponent {
            let list = other.appending(path: self.list.lastPathComponent)
            guard let data = try? Data(contentsOf: list),
                  var saved = try? JSONDecoder().decode([PhotoUpload].self, from: data)
            else { continue }
            for item in saved where item.event == mine {
                try? files.createDirectory(at: directory, withIntermediateDirectories: true)
                let from = other.appending(path: item.id.uuidString, directoryHint: .isDirectory)
                guard (try? files.moveItem(at: from, to: folder(item.id))) != nil else { continue }
                items.append(item)
                saved.removeAll { $0.id == item.id }
            }
            save()
            if saved.isEmpty {
                try? files.removeItem(at: other)
            } else if let data = try? JSONEncoder().encode(saved) {
                try? data.write(to: list, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
        start()
    }

    /// After a sign-in: photos that were refused for lack of one may go now.
    func signedIn() {
        for id in needSignIn { notes[id] = nil }
        needSignIn = []
        start()
    }

    // MARK: - Sending

    /// Sends what's waiting, and keeps trying every few seconds until it's gone.
    func start() {
        guard loop == nil, hasWork else { return }
        loop = Task { [weak self, retryEvery] in
            while !Task.isCancelled {
                await self?.flush()
                guard let self, self.hasWork else { break }
                try? await Task.sleep(for: retryEvery)
            }
            // A stopped loop must not clear the one started after it.
            if !Task.isCancelled { self?.loop = nil }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// The phone went in a pocket: ask iOS for the time to finish what's being sent.
    func finishInBackground() {
        guard hasWork else { return }
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard task != .invalid else { return }
            app.endBackgroundTask(task)
            task = .invalid
        }
        task = app.beginBackgroundTask(withName: "Send photos") { end() }
        Task {
            while hasWork, task != .invalid { try? await Task.sleep(for: .milliseconds(500)) }
            end()
        }
    }

    private var hasWork: Bool { items.contains { !needSignIn.contains($0.id) } }

    private var next: PhotoUpload? {
        let time = now()
        let ready = items.filter { !needSignIn.contains($0.id) && (later[$0.id]?.until ?? time) <= time }
        return ready.first { !$0.isShown } ?? ready.first
    }

    /// One pass over what's waiting, until the Wi-Fi drops or everything left has to wait.
    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while let item = next {
            do {
                try await step(item)
                later[item.id] = nil
                notes[item.id] = nil
                serverDiskLow = false
            } catch let error as RMError {
                if case .network = error {
                    // An original takes turns: a server that hangs up on one mustn't have the
                    // same 30 MB sent to it every few seconds.
                    if item.isShown { wait(item) }
                    return
                }
                await failed(item, error)
            } catch {
                // The app's own file is gone, or the send was cancelled.
                if error is CancellationError { return }
                refuse(item, "A photo couldn’t be read from this device.")
            }
        }
    }

    /// The photo's next request.
    private func step(_ item: PhotoUpload) async throws {
        if item.isRemoved {
            if let id = item.photoId { try await sender.deletePhoto(id: id) }
            return finish(item)
        }
        guard let photoId = item.photoId else {
            let photo = try await sender.createPhoto(eventId: item.eventId, photo: item.photo)
            change(item.id) { $0.photoId = photo.id }
            return
        }
        guard let copy = item.nextCopy else { return finish(item) }
        try await sender.putPhoto(id: photoId, copy: copy, file: file(item, copy))
        markSent(item.id, [copy])
    }

    private func failed(_ sent: PhotoUpload, _ error: RMError) async {
        // As it is now: it may have been removed while the request was out. Then the next pass
        // tells RM, whatever this answer was.
        guard let item = items.first(where: { $0.id == sent.id }), item.isRemoved == sent.isRemoved
        else { return }
        guard case .server(let status, let code, let message) = error else {
            // Not an RM answer (a Wi-Fi sign-in page, say): never throw a photo away over that.
            return wait(item)
        }
        if status == 507 || status == 429 {
            serverDiskLow = status == 507
            notes[item.id] = message
            return wait(item, atLeast: 60)
        }
        if error.isTransient { return wait(item) }
        // An error page from something other than RM at this address.
        if code == "http_\(status)", status != 413 { return wait(item) }
        if error.needsSignIn { return signInNeeded(item, message) }
        // Removed here, and RM doesn't have it (any more).
        if item.isRemoved { return finish(item) }
        // The photo is in; RM just doesn't want its original (removed, replaced, already there).
        if item.isShown { return finish(item) }
        guard let photoId = item.photoId else {
            guard item.photo.kind == .event else { return refuse(item, message) }
            switch status {
            case 409:
                // Too many waiting for approval, or photos switched off for now: the only copy
                // may be this one, so it waits, and its sender can remove it.
                notes[item.id] = message
                return wait(item, atLeast: 60)
            case 400 where item.photo.participantIds?.isEmpty == false:
                // A tagged entry was removed meanwhile: the photo matters more than its tags.
                return change(item.id) { $0.photo.participantIds = [] }
            case 400:
                notes[item.id] = message
                return wait(item, atLeast: 60)
            default:
                return refuse(item, message)
            }
        }
        switch status {
        case 409:
            // "Already complete" when the answer to the last copy got lost, or a real refusal.
            guard let there = try? await sender.hasPhoto(id: photoId) else { return wait(item) }
            if there { markSent(item.id, PhotoCopy.small) } else { refuse(item, message) }
        case 404 where item.restarts < 2:
            // RM clears uploads left unfinished for a day: start it again.
            change(item.id) {
                $0.photoId = nil
                $0.sent = []
                $0.restarts += 1
            }
        default:
            refuse(item, message)
        }
    }

    /// The sign-in that sent this photo has ended, or isn't allowed to.
    private func signInNeeded(_ item: PhotoUpload, _ message: String) {
        // Only the sign-in that started an event photo may finish it: a new one starts over, and
        // an original still to come is let go (the photo itself is in).
        if item.photo.kind == .event, item.photoId != nil {
            if item.isRemoved, item.sent.contains(.display) {
                // Its last copy may have arrived just before it was removed, and only the event's
                // team can take it away now.
                lastRefusal = "A photo you removed may still reach the event’s team. Ask them to reject it."
            }
            if item.isShown || item.isRemoved { return finish(item) }
            change(item.id) {
                $0.photoId = nil
                $0.sent = []
            }
        }
        notes[item.id] = message
        needSignIn.insert(item.id)
    }

    private func markSent(_ id: UUID, _ copies: [PhotoCopy]) {
        guard let before = items.first(where: { $0.id == id }) else { return }
        change(id) { $0.sent.formUnion(copies) }
        guard let after = items.first(where: { $0.id == id }) else { return }
        if after.isShown, !before.isShown {
            if !after.isRemoved { shownAs[id] = after.photoId }
            onShown?(after)
        }
        if after.nextCopy == nil, !after.isRemoved { finish(after) }
    }

    private func wait(_ item: PhotoUpload, atLeast seconds: Double = 0) {
        let tries = (later[item.id]?.tries ?? 0) + 1
        let delay = max(seconds, min(60, 3 * pow(2, Double(min(tries, 6) - 1))))
        later[item.id] = (now().addingTimeInterval(delay), tries)
    }

    private func refuse(_ item: PhotoUpload, _ message: String) {
        lastRefusal = message
        finish(item)
    }

    private func finish(_ item: PhotoUpload) {
        drop(item.id)
        save()
    }

    private func change(_ id: UUID, _ edit: (inout PhotoUpload) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        edit(&items[i])
        save()
    }

    private func drop(_ id: UUID) {
        items.removeAll { $0.id == id }
        needSignIn.remove(id)
        notes[id] = nil
        later[id] = nil
        try? FileManager.default.removeItem(at: folder(id))
    }

    // MARK: - On disk

    private var list: URL { directory.appending(path: "photos.json") }

    private func folder(_ id: UUID) -> URL {
        directory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func save() {
        let files = FileManager.default
        guard !items.isEmpty else {
            try? files.removeItem(at: list)
            return
        }
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: list, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // Photos are on their way to RM; they don't belong in the phone's iCloud backup.
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    private func load() {
        let files = FileManager.default
        guard let data = try? Data(contentsOf: list),
              let saved = try? JSONDecoder().decode([PhotoUpload].self, from: data)
        else { return }
        let oldest = now().addingTimeInterval(-Self.keepFor)
        items = saved.filter { item in
            item.addedAt > oldest
                && item.nextCopy.map { files.fileExists(atPath: file(item, $0).path) } == true
        }
        // Files of photos no longer on the list.
        let kept = Set(items.map(\.id.uuidString))
        for url in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent != list.lastPathComponent && !kept.contains(url.lastPathComponent) {
            try? files.removeItem(at: url)
        }
        if items.count != saved.count { save() }
    }
}
