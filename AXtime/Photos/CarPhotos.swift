// SPDX-License-Identifier: MPL-2.0
import Foundation
import UIKit

/// Car photos on one event's screen: which photo each entry has, taking one, and removing one.
/// Screens find it in the environment; it's missing when this RM or club has no photos.
@MainActor
@Observable
final class CarPhotos {
    /// What an entry's photo spot shows.
    enum Spot: Equatable {
        case empty
        /// The copies are being made.
        case preparing
        /// On this device, not on RM yet.
        case waiting(PhotoUpload)
        case photo(Int)
    }

    let event: Event
    var eventId: Int { event.id }
    /// The registration and tech desks take photos; the Car Queuer only looks.
    let canEdit: Bool
    let uploads: PhotoUploads
    @ObservationIgnored let images: PhotoImages
    @ObservationIgnored private let remove: @Sendable (Int) async throws -> Void

    /// The entry whose photo is being taken or picked, and from where.
    var taking: Taking?
    /// The entry whose photo is open.
    var viewing: Entry?
    /// Why a photo couldn't be taken or removed.
    var problem: String?
    private var preparing: Set<Int> = []
    /// Photos sent from here, by entry, until the entry list has them: the upload, and the
    /// photo the list showed before.
    private var sent: [Int: (upload: UUID, before: Int?)] = [:]

    struct Taking: Equatable {
        let entry: Entry
        var source: PhotoSource
    }

    init(
        event: Event, canEdit: Bool, uploads: PhotoUploads, images: PhotoImages,
        remove: @escaping @Sendable (Int) async throws -> Void
    ) {
        self.event = event
        self.canEdit = canEdit
        self.uploads = uploads
        self.images = images
        self.remove = remove
    }

    func spot(of entry: Entry) -> Spot {
        if preparing.contains(entry.id) { return .preparing }
        if canEdit, let item = uploads.waitingCarPhoto(eventId: eventId, participantId: entry.id) {
            return .waiting(item)
        }
        // RM has it, and the entry list is about to say so.
        if let mine = sent[entry.id], mine.before == entry.vehiclePhotoId, let id = uploads.shownAs[mine.upload] {
            return .photo(id)
        }
        return entry.vehiclePhotoId.map(Spot.photo) ?? .empty
    }

    /// The entry list changed: photos it has caught up with are its own again.
    func entriesChanged(_ entries: [Entry]) {
        guard !sent.isEmpty else { return }
        for entry in entries {
            if let mine = sent[entry.id], mine.before != entry.vehiclePhotoId { sent[entry.id] = nil }
        }
    }

    var waitingCount: Int { uploads.waitingCount(eventId: eventId) }

    /// Makes the copies and hands them to the upload queue.
    func add(_ photo: PickedPhoto, for entry: Entry) async {
        problem = nil
        preparing.insert(entry.id)
        // The phone may go in a pocket right after the shutter: time to get the photo on disk,
        // and then on its way.
        let app = UIApplication.shared
        let time = app.beginBackgroundTask(withName: "Save photo")
        defer {
            preparing.remove(entry.id)
            if app.applicationState == .background { uploads.finishInBackground() }
            app.endBackgroundTask(time)
        }
        do {
            let copies = try await Task.detached { try await PhotoCopyMaker.copies(of: photo) }.value
            let upload = try await uploads.add(
                .car(of: entry.id, takenAt: copies.takenAt), event: event, files: copies.files)
            sent[entry.id] = (upload, entry.vehiclePhotoId)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Takes the photo away: here if RM doesn't have it yet, else on RM. True when it's gone.
    func removePhoto(of entry: Entry) async -> Bool {
        problem = nil
        switch spot(of: entry) {
        case .waiting(let item):
            uploads.cancel(item.id)
            return true
        case .photo(let id):
            do {
                try await remove(id)
                sent[entry.id] = nil
                return true
            } catch RMError.server(let status, let code, _) where status == 404 && code == "not_found" {
                return true
            } catch {
                problem = error.localizedDescription
                return false
            }
        case .empty, .preparing:
            return false
        }
    }
}
