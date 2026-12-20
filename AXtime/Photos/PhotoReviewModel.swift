// SPDX-License-Identifier: MPL-2.0
import Foundation

/// Checking event photos (Photographer): every finished photo, live from the `photo-review`
/// stream. Approving waits for RM's answer, since it decides what the public sees.
@MainActor
@Observable
final class PhotoReviewModel {
    enum Filter: String, CaseIterable, Identifiable {
        case waiting = "Waiting"
        case approved = "Shown"
        case hidden = "Hidden"
        var id: String { rawValue }

        var status: EventPhoto.Status {
            switch self {
            case .waiting: .waiting
            case .approved: .approved
            case .hidden: .hidden
            }
        }
    }

    let event: Event
    private(set) var photos: [EventPhoto] = []
    private(set) var problem: String?
    /// Why the last change wasn't made.
    var refusal: String?
    private(set) var isSaving = false
    var filter: Filter = .waiting { didSet { if filter != oldValue { selected = [] } } }
    /// Photos ticked to approve together.
    var selected: Set<Int> = []

    @ObservationIgnored private let service: EventPhotoService
    @ObservationIgnored let link: LiveLink
    @ObservationIgnored private var streamMessages = 0

    init(event: Event, service: EventPhotoService, realtime: RealtimeClient) {
        self.event = event
        self.service = service
        self.link = LiveLink(realtime: realtime)
    }

    var isLive: Bool { link.isLive }

    /// The chosen list: waiting photos oldest first (first come, first checked), others newest
    /// first.
    var list: [EventPhoto] {
        let found = photos.filter { $0.status == filter.status }
        return found.sorted { filter == .waiting ? $0.id < $1.id : $0.id > $1.id }
    }

    func count(_ filter: Filter) -> Int { photos.count { $0.status == filter.status } }

    func toggle(_ photo: EventPhoto) {
        if selected.remove(photo.id) == nil { selected.insert(photo.id) }
    }

    // MARK: - Changes

    /// Approves the ticked photos, at most 500 at a time (RM's limit).
    func approveSelected() async {
        let ids = list.map(\.id).filter(selected.contains).prefix(500)
        guard !ids.isEmpty else { return }
        await save {
            let approved = Set(try await service.approvePhotos(eventId: event.id, ids: Array(ids)))
            for i in photos.indices where approved.contains(photos[i].id) { photos[i].status = .approved }
            selected = []
        }
    }

    /// True when RM took the change.
    @discardableResult
    func update(_ photo: EventPhoto, _ edit: PhotoEdit) async -> Bool {
        guard !edit.isEmpty else { return true }
        return await save { 
            upsert(try await service.updatePhoto(id: photo.id, edit: edit))
            dropUnselectable()
        }
    }

    /// Stops whoever sent this photo from sending more to the event, and drops their waiting ones.
    /// True when RM did.
    func block(_ photo: EventPhoto) async -> Bool {
        await save {
            let rejected = Set(try await service.blockUploader(eventId: event.id, photoId: photo.id))
            photos.removeAll { rejected.contains($0.id) }
            dropUnselectable()
        }
    }

    @discardableResult
    private func save(_ change: () async throws -> Void) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        refusal = nil
        defer { isSaving = false }
        do {
            try await change()
            return true
        } catch {
            refusal = error.localizedDescription
            return false
        }
    }

    // MARK: - Live data

    func start() {
        link.onProblem = { [weak self] in self?.problem = $0 }
        link.join(
            eventId: event.id, stream: "photo-review", initEvent: "photo-review:init",
            changeEvents: ["photo-review:upsert", "photo-review:remove"],
            onInit: { [weak self] m in self?.reviewInit(m) },
            onChange: { [weak self] name, m in self?.reviewChange(name, m) })
        link.start()
        Task { await reload() }
    }

    func stop() { link.stop() }

    /// The list over HTTP: the first load, and pull to refresh. The stream's news wins if any
    /// came meanwhile.
    func reload() async {
        let before = streamMessages
        let wanted: [EventPhoto.Status] = [.waiting, .approved, .hidden]
        guard let list = try? await service.photos(eventId: event.id, statuses: wanted), streamMessages == before
        else { return }
        photos = list
        dropUnselectable()
    }

    private func reviewInit(_ message: JSONValue) {
        guard case .array(let items)? = message["items"] else { return }
        streamMessages += 1
        photos = items.compactMap { try? $0.decode(EventPhoto.self) }
        dropUnselectable()
    }

    private func reviewChange(_ name: String, _ message: JSONValue) {
        streamMessages += 1
        switch name {
        case "photo-review:upsert":
            if let photo = try? message["photo"]?.decode(EventPhoto.self) { upsert(photo) }
        case "photo-review:remove":
            guard let id = message["id"]?.intValue else { return }
            photos.removeAll { $0.id == id }
        default:
            break
        }
        dropUnselectable()
    }

    private func upsert(_ photo: EventPhoto) {
        if let i = photos.firstIndex(where: { $0.id == photo.id }) { photos[i] = photo } else { photos.append(photo) }
    }

    /// A ticked photo someone else has dealt with is no longer ticked.
    private func dropUnselectable() {
        selected.formIntersection(photos.filter { $0.status == .waiting }.map(\.id))
    }
}

extension PhotoReviewModel: Stoppable {}
