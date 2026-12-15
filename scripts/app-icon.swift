// SPDX-License-Identifier: MPL-2.0
// Draws the app icon: the orange AXti.me chevron of axti.me and live.axti.me, as a vector, so it
// stays sharp at 1024 px (the sites only have it up to 310 px).
// Usage: swift scripts/app-icon.swift   (writes the PNGs into AppIcon.appiconset)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let orange = CGColor(srgbRed: 0xF5 / 255.0, green: 0x82 / 255.0, blue: 0x20 / 255.0, alpha: 1)

/// The chevron in a 310-unit box, y down, measured from the sites' icon: two legs 44.7 thick at
/// a slope of 1 across to 2 down, round feet, and rounded corners inside (15) and out (47).
/// It fills x 0...310 and y 4...298.
func chevron() -> CGPath {
    let slope: CGFloat = 0.5
    let half: CGFloat = 44.7 / 2
    let unit = 1 / (1 + slope * slope).squareRoot()
    let leftFoot = CGPoint(x: 19, y: 276), rightFoot = CGPoint(x: 288, y: 276)
    // Outward normals of the legs (up and out).
    let leftOut = CGPoint(x: -unit, y: -slope * unit), rightOut = CGPoint(x: unit, y: -slope * unit)
    func move(_ p: CGPoint, _ v: CGPoint, _ k: CGFloat) -> CGPoint { CGPoint(x: p.x + v.x * k, y: p.y + v.y * k) }
    /// Where a line through `left` along the left leg meets one through `right` along the right leg.
    func corner(_ left: CGPoint, _ right: CGPoint) -> CGPoint {
        let y = (left.x - right.x + slope * (left.y + right.y)) / (2 * slope)
        return CGPoint(x: left.x - slope * (y - left.y), y: y)
    }
    let outerLeft = move(leftFoot, leftOut, half), outerRight = move(rightFoot, rightOut, half)
    let innerLeft = move(leftFoot, leftOut, -half), innerRight = move(rightFoot, rightOut, -half)
    let path = CGMutablePath()
    path.move(to: innerLeft)
    path.addArc(center: leftFoot, radius: half, startAngle: atan2(-leftOut.y, -leftOut.x),
                endAngle: atan2(leftOut.y, leftOut.x), clockwise: false)
    path.addArc(tangent1End: corner(outerLeft, outerRight), tangent2End: outerRight, radius: 47)
    path.addLine(to: outerRight)
    path.addArc(center: rightFoot, radius: half, startAngle: atan2(rightOut.y, rightOut.x),
                endAngle: atan2(-rightOut.y, -rightOut.x), clockwise: false)
    path.addArc(tangent1End: corner(innerLeft, innerRight), tangent2End: innerLeft, radius: 15)
    path.closeSubpath()
    return path
}

/// A 1024 px icon with the chevron 60% wide in the middle. No background leaves it clear, as
/// iOS wants for the dark icon.
func icon(background: CGColor?, to url: URL) {
    let size = 1024
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (background == nil ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    if let background {
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
    }
    let scale = 0.6 * CGFloat(size) / 310
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: 1, y: -1)
    context.translateBy(x: (CGFloat(size) - 310 * scale) / 2, y: (CGFloat(size) - 294 * scale) / 2 - 4 * scale)
    context.scaleBy(x: scale, y: scale)
    context.addPath(chevron())
    context.setFillColor(orange)
    context.fillPath()
    let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(file) else { fatalError("Couldn't write \(url.path)") }
}

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "../AXtime/Assets.xcassets/AppIcon.appiconset").standardized
icon(background: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), to: folder.appending(path: "AppIcon.png"))
icon(background: nil, to: folder.appending(path: "AppIcon-Dark.png"))
print("Wrote the icons in \(folder.path)")
