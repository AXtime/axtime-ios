// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Sending event photos: whether this device may, the photos picked to send, and what became of
/// the ones it sent. Volunteers send with their own sign-in; anyone else gets one that can only
/// send photos, with the Photo PIN if the club asks for it.
@MainActor
@Observable
final class EventPhotosModel {
    /// What the screen asks for before photos can be sent.
    enum Gate: Equatable {
        case loading
        case unreachable(String)
        case off
        /// Signed in for something else, such as another event.
        case otherSignIn
        case pin
        /// Not the event's day.
        case closed
        case ready
    }

    let event: Event
    let uploads: PhotoUploads
    private(set) var info: PhotoUploadInfo?
    private(set) var mine: [EventPhoto] = []
    private(set) var entries: [Entry] = []
    /// How many picked photos are still being made ready.
    private(set) var preparing = 0
    /// Why the last thing didn't work.
    var problem: String?
    private var unreachable: String?
    @ObservationIgnored private var entriesLoadedAt: Date?

    @ObservationIgnored private let service: EventPhotoService
    /// The device's sign-in changed to this, with what it may do.
    @ObservationIgnored private let onSignIn: (Set<String>) -> Void

    init(
        event: Event, service: EventPhotoService, uploads: PhotoUploads,
        onSignIn: @escaping (Set<String>) -> Void
    ) {
        self.event = event
        self.service = service
        self.uploads = uploads
        self.onSignIn = onSignIn
    }

    var gate: Gate {
        guard let info else { return unreachable.map(Gate.unreachable) ?? .loading }
        if !info.enabled { return .off }
        if info.signedIn { return .ready }
        // Before "sign out first": nobody should give up a sign-in and then find it's closed.
        if !info.open { return .closed }
        if info.otherSignIn { return .otherSignIn }
        return info.needsPin ? .pin : .ready
    }

    /// Photos still on this device, newest first.
    var waiting: [PhotoUpload] { uploads.waiting(eventId: event.id, kind: .event).reversed() }

    /// Sent photos, newest first. Unfinished ones are in `waiting`.
    var sent: [EventPhoto] { mine.filter { $0.status != .uploading }.sorted { $0.id > $1.id } }

    /// Cars to tag: real entries, without drivers who asked for no photo tags.
    var cars: [Entry] {
        entries.filter { $0.isPlaceholder != true && $0.photoOptOut != true }
            .sorted { $0.carNumber.localizedStandardCompare($1.carNumber) == .orderedAscending }
    }

    var limits: PhotoUploadInfo.Limits { info?.limits ?? .init(cars: 20, caption: 200, credit: 80) }

    // MARK: - Asking RM

    /// The first load, and again every little while for news of photos waiting for approval.
    /// The entry list is long, so it's only asked for once a minute, or for `everything`.
    func refresh(everything: Bool = false) async {
        do {
            info = try await service.photoUploadInfo(eventId: event.id)
            unreachable = nil
        } catch {
            unreachable = error.localizedDescription
            return
        }
        // Photos whose sign-in ended while they waited: sign in again if that needs no PIN.
        if gate == .ready, waiting.contains(where: { uploads.needSignIn.contains($0.id) }) {
            if await startSession() { uploads.signedIn() }
        }
        if let list = try? await service.myPhotos(eventId: event.id) { mine = list }
        let old = entriesLoadedAt.map { Date().timeIntervalSince($0) > 60 } ?? true
        if everything || old, let list = try? await service.entries(eventId: event.id) {
            entries = list
            entriesLoadedAt = Date()
        }
    }

    /// Gets a sign-in that can only send photos, unless this device has a better one.
    private func startSession() async -> Bool {
        guard let now = info, !now.signedIn else { return true }
        do {
            try await service.startPhotoSession(eventId: event.id)
            onSignIn(["photos.upload"])
            info = try await service.photoUploadInfo(eventId: event.id)
            return true
        } catch RMError.network {
            return false  // The photos wait, and say so.
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func signIn(pin: String) async {
        problem = nil
        do {
            onSignIn(try await service.workerLogin(eventId: event.id, role: "photo_uploader", pin: pin))
            await refresh()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Ends the other sign-in, after the person said so.
    func signOut() async {
        problem = nil
        do {
            try await service.signOut()
            onSignIn([])
            mine = []
            await refresh()
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: - Sending

    /// Queues the photos, one at a time: each is large while its copies are made. They're kept
    /// on the device first, so the Wi-Fi may be gone.
    func send(_ photos: [PickedPhoto], cars: [Int], caption: String, credit: String) async {
        problem = nil
        uploads.lastRefusal = nil
        preparing += photos.count
        // Signing in and making the copies go side by side; without a sign-in photos just wait.
        async let session = startSession()
        for photo in photos {
            do {
                try await uploads.add(photo, event: event) {
                    .event(
                        cars: cars, caption: caption.trimmingCharacters(in: .whitespacesAndNewlines),
                        credit: credit.trimmingCharacters(in: .whitespacesAndNewlines), takenAt: $0)
                }
            } catch {
                problem = error.localizedDescription
            }
            preparing -= 1
        }
        // A photo may have reached RM just before the sign-in did.
        if await session { uploads.signedIn() }
    }

    func cancel(_ item: PhotoUpload) { uploads.cancel(item.id) }

    /// One's own photo can be taken back until someone approves it.
    func remove(_ photo: EventPhoto) async {
        problem = nil
        do {
            try await service.deletePhoto(id: photo.id)
            mine.removeAll { $0.id == photo.id }
        } catch {
            problem = error.localizedDescription
            await refresh()
        }
    }
}
