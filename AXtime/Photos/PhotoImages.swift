// SPDX-License-Identifier: MPL-2.0
import CryptoKit
import Foundation
import UIKit

/// Photos from RM, kept in memory and in the Caches folder (iOS empties it when it needs room).
/// A photo's files never change under its id, so each is fetched once, and cars already seen
/// still show out of Wi-Fi range.
@MainActor
final class PhotoImages {
    typealias Fetch = @Sendable (_ id: Int, _ copy: PhotoCopy) async throws -> Data

    private let fetch: Fetch
    private let directory: URL
    private let memory = NSCache<NSString, UIImage>()

    init(fetch: @escaping Fetch, directory: URL) {
        self.fetch = fetch
        self.directory = directory
        memory.countLimit = 300
    }

    static func directory(for server: URL) -> URL {
        let key = SHA256.hash(data: Data(server.absoluteString.utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appending(path: "Photos/\(key)", directoryHint: .isDirectory)
    }

    /// Already in memory: a row scrolling back shows it without a flash.
    func ready(_ id: Int, _ copy: PhotoCopy, eventId: Int) -> UIImage? {
        memory.object(forKey: name(id, copy, eventId) as NSString)
    }

    func image(_ id: Int, _ copy: PhotoCopy, eventId: Int) async throws -> UIImage {
        let name = name(id, copy, eventId)
        if let image = memory.object(forKey: name as NSString) { return image }
        let file = directory.appending(path: name)
        let fetch = fetch
        let image = try await Task.detached {
            if let data = try? Data(contentsOf: file), let image = Self.decode(data) { return image }
            let data = try await fetch(id, copy)
            guard let image = Self.decode(data) else {
                throw RMError.unexpected("The photo couldn’t be read.")
            }
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return image
        }.value
        // Display copies are large in memory; the disk is fast enough for those.
        if copy == .thumb { memory.setObject(image, forKey: name as NSString) }
        return image
    }

    /// Keeps a photo this device just sent, so it isn't fetched back.
    func keep(_ file: URL, as id: Int, _ copy: PhotoCopy, eventId: Int) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: file, to: directory.appending(path: name(id, copy, eventId)))
    }

    private func name(_ id: Int, _ copy: PhotoCopy, _ eventId: Int) -> String {
        "\(eventId)-\(id)-\(copy.rawValue).jpg"
    }

    /// Decoded now, off the main actor, so scrolling stays smooth.
    nonisolated static func decode(_ data: Data) -> UIImage? {
        UIImage(data: data).flatMap { $0.preparingForDisplay() ?? $0 }
    }
}
