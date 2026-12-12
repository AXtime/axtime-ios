// SPDX-License-Identifier: MPL-2.0
import CryptoKit
import Foundation

/// What Tech keeps on the device for one event: the entry list as last heard from RM and the
/// results not sent yet. A tech inspector loads the list at the trailer, walks out of Wi-Fi
/// range and keeps inspecting; if iOS closes the app out there, nothing is lost.
struct TechSnapshot: Codable, Equatable, Sendable {
    var entries: [Entry]
    var unsent: [StoredTechWrite]
    /// When the list last came from RM.
    var syncedAt: Date?
}

/// A `TechWrite` as saved on the device (its request body leaves out the id and entry).
struct StoredTechWrite: Codable, Equatable, Sendable {
    let id: UUID
    let participantId: Int
    let passed: Bool
    let note: String?

    init(_ write: TechWrite) {
        id = write.id
        participantId = write.participantId
        passed = write.passed
        note = write.note
    }

    var write: TechWrite { TechWrite(id: id, participantId: participantId, passed: passed, note: note) }
}

/// One JSON file per server and event in Application Support. Small (a few hundred entries),
/// so it's rewritten whole on every change.
struct TechStore: Sendable {
    let url: URL

    init(url: URL) { self.url = url }

    init(server: URL, eventId: Int, directory: URL = TechStore.defaultDirectory) {
        // A hash of the whole address: distinct servers never share a file.
        let key = SHA256.hash(data: Data(server.absoluteString.utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        self.url = directory.appending(path: "\(key)-event-\(eventId).json")
    }

    static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Tech", directoryHint: .isDirectory)
    }

    func load() -> TechSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(TechSnapshot.self, from: data)
    }

    func save(_ snapshot: TechSnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Names and cars only, no contact details; still unreadable while the phone is locked
        // after a restart.
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func delete() { try? FileManager.default.removeItem(at: url) }
}
