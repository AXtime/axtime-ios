// SPDX-License-Identifier: MPL-2.0
import CoreGraphics
import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The three files RM keeps of a photo. RM never decodes images, so the app makes them.
enum PhotoCopy: String, Codable, CaseIterable, Sendable {
    /// What screens show large.
    case display
    /// What rows and galleries show.
    case thumb
    /// Full size, for keeping.
    case original

    /// The copies that finish a photo; the original may follow whenever it gets through.
    static let small: [PhotoCopy] = [.display, .thumb]

    /// The largest copy RM takes, and the JPEG quality to start from.
    var limit: PhotoLimit {
        switch self {
        case .display: PhotoLimit(longestSide: 2048, maxBytes: 2 * 1024 * 1024, quality: 0.85)
        case .thumb: PhotoLimit(longestSide: 480, maxBytes: 200 * 1024, quality: 0.8)
        case .original: PhotoLimit(longestSide: 12000, maxBytes: 30 * 1024 * 1024, quality: 0.92)
        }
    }
}

struct PhotoLimit: Equatable, Sendable {
    var longestSide: Int
    var maxBytes: Int
    var quality: Double
}

/// A photo from the camera or the library, before the copies are made.
enum PickedPhoto: Sendable {
    case camera(UIImage, takenAt: Date)
    /// Loaded while the copies are made, so a screen can move on at once.
    case library(PhotosPickerItem)
    case file(Data)
}

/// Makes a photo's JPEG copies with ImageIO: turned the right way up, within RM's limits, and
/// with nothing but the picture in them. Location, camera and owner details stay on the phone,
/// because each copy is written from the pixels alone.
enum PhotoCopyMaker {
    struct Copies: Sendable {
        var files: [PhotoCopy: Data]
        /// When the photo was taken, in ms since 1970, if it says.
        var takenAt: Int?
    }

    enum Problem: Error, LocalizedError {
        case notAPhoto
        /// Only in iCloud, and there's no internet at the event.
        case notHere
        var errorDescription: String? {
            switch self {
            case .notAPhoto: "That file isn’t a photo this app can read."
            case .notHere: "That photo isn’t on this device. Pick another, or take a new one."
            }
        }
    }

    /// Slow for a big photo (around a second): call it off the main actor.
    static func copies(of photo: PickedPhoto) async throws -> Copies {
        switch photo {
        case .camera(let image, let date):
            // Keeps the camera's orientation mark, which `copies(of:)` applies.
            guard let data = image.jpegData(compressionQuality: 1) else { throw Problem.notAPhoto }
            var made = try copies(of: data)
            made.takenAt = milliseconds(date)
            return made
        case .library(let item):
            guard let data = try? await item.loadTransferable(type: Data.self) else { throw Problem.notHere }
            return try copies(of: data)
        case .file(let data):
            return try copies(of: data)
        }
    }

    static func copies(of data: Data) throws -> Copies {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(source) > 0,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int
        else { throw Problem.notAPhoto }
        var files: [PhotoCopy: Data] = [:]
        for copy in PhotoCopy.allCases {
            // A full-size photo is a few hundred MB as pixels: let go of each before the next.
            files[copy] = try autoreleasepool {
                try jpeg(from: source, longestSide: max(width, height), limit: copy.limit)
            }
        }
        return Copies(files: files, takenAt: takenAt(info))
    }

    /// One copy: lower quality first, then smaller, until it fits the byte limit.
    static func jpeg(from source: CGImageSource, longestSide: Int, limit: PhotoLimit) throws -> Data {
        var side = min(longestSide, limit.longestSide)
        while side > 0 {
            let image = try upright(source, longestSide: side)
            for quality in [limit.quality, limit.quality - 0.15, limit.quality - 0.3] {
                let data = try encode(image, quality: quality)
                if data.count <= limit.maxBytes { return data }
            }
            side = side * 3 / 4
        }
        throw Problem.notAPhoto
    }

    /// The picture no larger than asked, with the orientation mark applied to the pixels: RM
    /// drops the mark along with the rest of the metadata.
    private static func upright(_ source: CGImageSource, longestSide: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw Problem.notAPhoto }
        return try opaque(image)
    }

    /// JPEG has no transparency: a see-through PNG goes on white (not black), and grey or CMYK
    /// pictures become plain RGB, which every browser shows.
    private static func opaque(_ image: CGImage) throws -> CGImage {
        let solid: [CGImageAlphaInfo] = [.none, .noneSkipFirst, .noneSkipLast]
        if solid.contains(image.alphaInfo), image.colorSpace?.model == .rgb { return image }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Problem.notAPhoto }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(frame)
        context.draw(image, in: frame)
        guard let flat = context.makeImage() else { throw Problem.notAPhoto }
        return flat
    }

    private static func encode(_ image: CGImage, quality: Double) throws -> Data {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            out, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Problem.notAPhoto }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw Problem.notAPhoto }
        return out as Data
    }

    /// The camera's own date. Without a time zone in the photo, it's taken as this phone's.
    private static func takenAt(_ info: [CFString: Any]) -> Int? {
        guard let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        if let zone = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String {
            format.dateFormat = "yyyy:MM:dd HH:mm:ssZZZZZ"
            if let date = format.date(from: text + zone) { return milliseconds(date) }
        }
        format.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return format.date(from: text).flatMap(milliseconds)
    }

    /// RM takes whole milliseconds after 1970.
    private static func milliseconds(_ date: Date) -> Int? {
        let ms = Int((date.timeIntervalSince1970 * 1000).rounded())
        return ms >= 0 ? ms : nil
    }
}
