// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A photo on an event's live page (`GET /events/:pathId/photos` on the club's address): an event
/// photo or a car photo, with its two files on photos.axti.me. Only what a results sheet could
/// show: the cars in it by entry id, caption and credit.
struct LivePhoto: Codable, Sendable, Identifiable, Hashable {
    let id: Int
    /// `event` or `vehicle`.
    var kind: String = "event"
    /// About 2048 px on the long side.
    let url: URL
    /// About 480 px.
    let thumbUrl: URL
    var width: Int = 0
    var height: Int = 0
    var caption: String = ""
    var credit: String = ""
    /// Epoch ms, when the camera knew.
    var takenAt: Double?
    /// The cars in it, by the event's entry ids (`ResultDriver.id`).
    var participantIds: [Int] = []

    var isCarPhoto: Bool { kind == "vehicle" }

    /// Width over height, square when unknown.
    var aspectRatio: Double { width > 0 && height > 0 ? Double(width) / Double(height) : 1 }
}

extension LivePhoto {
    enum CodingKeys: String, CodingKey {
        case id, kind, url, thumbUrl, width, height, caption, credit, takenAt, participantIds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "event"
        url = try c.decode(URL.self, forKey: .url)
        thumbUrl = try c.decode(URL.self, forKey: .thumbUrl)
        width = (try? c.decodeIfPresent(Int.self, forKey: .width)) ?? 0
        height = (try? c.decodeIfPresent(Int.self, forKey: .height)) ?? 0
        caption = (try? c.decodeIfPresent(String.self, forKey: .caption)) ?? ""
        credit = (try? c.decodeIfPresent(String.self, forKey: .credit)) ?? ""
        takenAt = (try? c.decodeIfPresent(Double.self, forKey: .takenAt)) ?? nil
        participantIds = (try? c.decodeIfPresent([Int].self, forKey: .participantIds)) ?? []
    }
}

/// Why someone asks the club to look at a photo (live's report reasons).
enum PhotoReportReason: String, CaseIterable, Identifiable, Sendable {
    case me, inappropriate, other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .me: "I’m in it and want it taken down"
        case .inappropriate: "It shouldn’t be shown"
        case .other: "Something else"
        }
    }
}

/// Choosing photos for the screens. Live sends them newest first.
enum LivePhotos {
    /// The photos a car is in, its car photo first, then newest first.
    static func of(car driverId: Int, in photos: [LivePhoto]) -> [LivePhoto] {
        let mine = photos.filter { $0.participantIds.contains(driverId) }
        return mine.filter(\.isCarPhoto) + mine.filter { !$0.isCarPhoto }
    }

    /// The car's own photo, if RM sent one.
    static func carPhoto(of driverId: Int, in photos: [LivePhoto]) -> LivePhoto? {
        photos.first { $0.isCarPhoto && $0.participantIds.contains(driverId) }
    }

    /// The cars that are in any photo, for the filter, in car number order.
    static func cars(in photos: [LivePhoto], drivers: [ResultDriver]) -> [ResultDriver] {
        let ids = Set(photos.flatMap(\.participantIds))
        return drivers.filter { ids.contains($0.id) }.sorted {
            let byNumber = $0.carNumber.localizedStandardCompare($1.carNumber)
            return byNumber != .orderedSame ? byNumber == .orderedAscending : $0.className < $1.className
        }
    }
}

extension LiveClient {
    /// The event's photos, newest first. An empty list while the club or live has photos off.
    func photos(pathId: String) async throws -> [LivePhoto] {
        // Item by item, so one photo the app can't read doesn't hide every other one.
        struct List: Decodable { let items: [JSONValue] }
        return try decode(List.self, try await data("events/\(pathId)/photos")).items
            .compactMap { try? $0.decode(LivePhoto.self) }
    }

    /// Asks the club's admins to look at a photo. No sign-in; live allows a few an hour.
    func reportPhoto(pathId: String, photoId: Int, reason: PhotoReportReason, note: String) async throws {
        struct Body: Encodable { let reason: String; let note: String }
        let body = try JSONEncoder().encode(Body(reason: reason.rawValue, note: note))
        _ = try await data("events/\(pathId)/photos/\(photoId)/report", method: "POST", body: body)
    }
}
