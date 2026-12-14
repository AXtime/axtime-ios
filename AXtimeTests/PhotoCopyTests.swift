// SPDX-License-Identifier: MPL-2.0
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import AXtime

/// Made-up pictures, with the metadata a phone's camera writes.
enum TestPhoto {
    /// Red on the left half, blue on the right (before any orientation mark).
    static func halves(_ width: Int, _ height: Int, alpha: Bool = false) -> CGImage {
        let info: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
        let c = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue)!
        c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        if !alpha {
            c.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            c.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        }
        return c.makeImage()!
    }

    /// Random dots: the hardest picture to make small.
    static func noise(_ side: Int) -> CGImage {
        var random = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for i in stride(from: 0, to: pixels.count, by: 8) {
            withUnsafeBytes(of: random.next()) { bytes in
                for b in 0..<min(8, pixels.count - i) { pixels[i + b] = bytes[b] }
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func file(_ image: CGImage, type: UTType = .jpeg, orientation: Int = 1, secrets: Bool = true) -> Data {
        let out = NSMutableData()
        let d = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        var info: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if secrets {
            info[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 45.25, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any]
            info[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifDateTimeOriginal: "2026:04:18 10:30:00",
                kCGImagePropertyExifOffsetTimeOriginal: "+02:00",
                kCGImagePropertyExifUserComment: "SECRETCOMMENT",
            ] as [CFString: Any]
            info[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFMake: "SECRETMAKE", kCGImagePropertyTIFFArtist: "SECRETARTIST",
            ] as [CFString: Any]
        }
        CGImageDestinationAddImage(d, image, info as CFDictionary)
        precondition(CGImageDestinationFinalize(d))
        return out as Data
    }

    static func info(_ data: Data) -> [CFString: Any] {
        let s = CGImageSourceCreateWithData(data as CFData, nil)!
        return CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as! [CFString: Any]
    }

    static func size(_ data: Data) -> [Int] {
        let i = info(data)
        return [i[kCGImagePropertyPixelWidth] as! Int, i[kCGImagePropertyPixelHeight] as! Int]
    }

    /// The colour at a place given as parts of the width and height, from the top left.
    static func colour(_ data: Data, x: Double, y: Double) -> [UInt8] {
        let s = CGImageSourceCreateWithData(data as CFData, nil)!
        let image = CGImageSourceCreateImageAtIndex(s, 0, nil)!
        var pixel = [UInt8](repeating: 0, count: 4)
        let c = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let w = Double(image.width), h = Double(image.height)
        c.draw(image, in: CGRect(x: -x * w, y: -(1 - y) * h, width: w, height: h))
        return Array(pixel.prefix(3))
    }
}

struct PhotoCopyTests {
    @Test func makesThreeCopiesWithinTheLimits() throws {
        let made = try PhotoCopyMaker.copies(of: TestPhoto.file(TestPhoto.halves(4032, 3024)))
        #expect(TestPhoto.size(made.files[.display]!) == [2048, 1536])
        #expect(TestPhoto.size(made.files[.thumb]!) == [480, 360])
        #expect(TestPhoto.size(made.files[.original]!) == [4032, 3024])
        for copy in PhotoCopy.allCases {
            let data = made.files[copy]!
            #expect(data.count <= copy.limit.maxBytes)
            #expect(data.prefix(3) == Data([0xff, 0xd8, 0xff]), "a JPEG")
        }
    }

    @Test func limitsAreRMs() {
        #expect(PhotoCopy.display.limit.longestSide == 2048 && PhotoCopy.display.limit.maxBytes == 2_097_152)
        #expect(PhotoCopy.thumb.limit.longestSide == 480 && PhotoCopy.thumb.limit.maxBytes == 204_800)
        #expect(PhotoCopy.original.limit.longestSide == 12000 && PhotoCopy.original.limit.maxBytes == 31_457_280)
    }

    @Test func neverEnlargesASmallPhoto() throws {
        let made = try PhotoCopyMaker.copies(of: TestPhoto.file(TestPhoto.halves(300, 200)))
        for copy in PhotoCopy.allCases { #expect(TestPhoto.size(made.files[copy]!) == [300, 200]) }
    }

    @Test func lowersQualityThenSizeUntilItFits() throws {
        let data = TestPhoto.file(TestPhoto.noise(1000), secrets: false)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let full = try PhotoCopyMaker.jpeg(
            from: source, longestSide: 1000, limit: PhotoLimit(longestSide: 1000, maxBytes: .max, quality: 0.9))
        // A little under the first try: lower quality is enough.
        let lower = try PhotoCopyMaker.jpeg(
            from: source, longestSide: 1000,
            limit: PhotoLimit(longestSide: 1000, maxBytes: full.count * 9 / 10, quality: 0.9))
        #expect(lower.count <= full.count * 9 / 10)
        #expect(TestPhoto.size(lower) == [1000, 1000])
        // Far under: it has to get smaller too.
        let smaller = try PhotoCopyMaker.jpeg(
            from: source, longestSide: 1000,
            limit: PhotoLimit(longestSide: 1000, maxBytes: full.count / 20, quality: 0.9))
        #expect(smaller.count <= full.count / 20)
        #expect(TestPhoto.size(smaller)[0] < 1000)
    }

    @Test func noisyThumbFitsRMsLimit() throws {
        let made = try PhotoCopyMaker.copies(of: TestPhoto.file(TestPhoto.noise(2500), secrets: false))
        for copy in PhotoCopy.allCases { #expect(made.files[copy]!.count <= copy.limit.maxBytes) }
    }

    @Test(arguments: [UTType.jpeg, .png, .heic])
    func leavesLocationAndOwnerBehind(type: UTType) throws {
        let photo = TestPhoto.file(TestPhoto.halves(800, 600), type: type)
        #expect(TestPhoto.info(photo)[kCGImagePropertyGPSDictionary] != nil, "the test photo has a location")
        let made = try PhotoCopyMaker.copies(of: photo)
        for copy in PhotoCopy.allCases {
            let data = made.files[copy]!
            let info = TestPhoto.info(data)
            #expect(data.prefix(3) == Data([0xff, 0xd8, 0xff]), "a JPEG")
            #expect(info[kCGImagePropertyGPSDictionary] == nil)
            let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            #expect(exif[kCGImagePropertyExifDateTimeOriginal] == nil)
            #expect(exif[kCGImagePropertyExifUserComment] == nil)
            let tiff = info[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            #expect(tiff[kCGImagePropertyTIFFMake] == nil && tiff[kCGImagePropertyTIFFArtist] == nil)
            #expect(data.range(of: Data("SECRET".utf8)) == nil)
        }
    }

    /// Orientation 6: the phone was held upright, so the stored picture lies on its side and
    /// its left edge is the top.
    @Test func turnsThePictureUpright() throws {
        let made = try PhotoCopyMaker.copies(of: TestPhoto.file(TestPhoto.halves(800, 600), orientation: 6))
        for copy in PhotoCopy.allCases {
            let data = made.files[copy]!
            let size = TestPhoto.size(data)
            #expect(size[0] < size[1], "portrait")
            #expect((TestPhoto.info(data)[kCGImagePropertyOrientation] as? Int ?? 1) == 1, "nothing left to turn")
            let top = TestPhoto.colour(data, x: 0.5, y: 0.2), bottom = TestPhoto.colour(data, x: 0.5, y: 0.8)
            #expect(top[0] > 200 && top[2] < 60, "red on top")
            #expect(bottom[2] > 200 && bottom[0] < 60, "blue below")
        }
    }

    @Test func cameraPictureIsTurnedAndDated() async throws {
        let image = UIImage(cgImage: TestPhoto.halves(800, 600), scale: 1, orientation: .right)
        let made = try await PhotoCopyMaker.copies(of: .camera(image, takenAt: Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(TestPhoto.size(made.files[.display]!) == [600, 800])
        #expect(made.takenAt == 1_800_000_000_000)
    }

    @Test func seeThroughGoesOnWhite() throws {
        let made = try PhotoCopyMaker.copies(of: TestPhoto.file(TestPhoto.halves(400, 300, alpha: true), type: .png))
        #expect(TestPhoto.colour(made.files[.display]!, x: 0.8, y: 0.5).allSatisfy { $0 > 240 })
    }

    @Test func readsWhenItWasTaken() throws {
        let made = try PhotoCopyMaker.copies(of: TestPhoto.file(TestPhoto.halves(40, 30)))
        // 2026-04-18 10:30 at +02:00 is 08:30 UTC.
        let utc = try #require(ISO8601DateFormatter().date(from: "2026-04-18T08:30:00Z"))
        #expect(made.takenAt == Int(utc.timeIntervalSince1970 * 1000))
        let plain = try PhotoCopyMaker.copies(of: TestPhoto.file(TestPhoto.halves(40, 30), secrets: false))
        #expect(plain.takenAt == nil)
    }

    @Test func refusesWhatIsntAPhoto() {
        #expect(throws: PhotoCopyMaker.Problem.self) { try PhotoCopyMaker.copies(of: Data("hello".utf8)) }
    }
}
