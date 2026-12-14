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

    let eventId: Int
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

    struct Taking: Equatable {
        let participantId: Int
        var source: PhotoSource
    }

    init(
        eventId: Int, canEdit: Bool, uploads: PhotoUploads, images: PhotoImages,
        remove: @escaping @Sendable (Int) async throws -> Void
    ) {
        self.eventId = eventId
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
        return entry.vehiclePhotoId.map(Spot.photo) ?? .empty
    }

    var waitingCount: Int { uploads.waitingCount(eventId: eventId) }

    /// Makes the copies and hands them to the upload queue.
    func add(_ photo: PickedPhoto, for participantId: Int) async {
        preparing.insert(participantId)
        defer { preparing.remove(participantId) }
        do {
            let copies = try await Task.detached { try PhotoCopyMaker.copies(of: photo) }.value
            try await uploads.add(
                .car(of: participantId, takenAt: copies.takenAt), eventId: eventId, files: copies.files)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Takes the photo away: here if RM doesn't have it yet, else on RM. True when it's gone.
    func removePhoto(of entry: Entry) async -> Bool {
        switch spot(of: entry) {
        case .waiting(let item):
            uploads.cancel(item.id)
            return true
        case .photo(let id):
            do {
                try await remove(id)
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
