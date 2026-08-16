// Renders Notula's app icon.
//
// Generated from code rather than shipped as a binary asset so the icon is
// diffable, reproducible, and adjustable without a design tool.
//
//   swift tools/make-icon.swift <output-dir>
//
// Produces AppIcon.iconset/ and AppIcon.icns.

import AppKit
import CoreGraphics
import Foundation

let outputDirectory = CommandLine.arguments.count > 1
    ? URL(filePath: CommandLine.arguments[1])
    : URL(filePath: FileManager.default.currentDirectoryPath)

/// Draw the icon at an arbitrary size.
///
/// Everything is expressed as a fraction of `size` so the 16pt version is the
/// same drawing as the 1024pt one, rather than a downscale that turns to mush.
func drawIcon(size: CGFloat, context: CGContext) {
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    // macOS icons since Big Sur sit in a rounded square inset from the canvas,
    // rather than bleeding to the edges.
    let inset = size * 0.0977
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = rect.width * 0.2246

    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    context.saveGState()
    context.addPath(squircle)
    context.clip()

    // Indigo to teal: distinct in a Dock full of blue productivity apps, and it
    // still reads as one shape when shrunk to a menu-bar glyph.
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.29, green: 0.24, blue: 0.72, alpha: 1),
            CGColor(red: 0.13, green: 0.53, blue: 0.72, alpha: 1),
        ] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.minX, y: rect.maxY),
        end: CGPoint(x: rect.maxX, y: rect.minY),
        options: []
    )

    // A soft highlight across the top, which is what stops a flat gradient
    // looking like a placeholder.
    let sheen = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.22),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0),
        ] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        sheen,
        start: CGPoint(x: rect.midX, y: rect.maxY),
        end: CGPoint(x: rect.midX, y: rect.midY),
        options: []
    )
    context.restoreGState()

    // The mark says what the app does: speech on top, notes below it.
    //
    // A waveform alone would read as a podcast or recorder app; the written
    // lines underneath are what make it a notes app at a glance. Both halves
    // stay chunky so they survive being shrunk to 16pt.
    let white = CGColor(red: 1, green: 1, blue: 1, alpha: 0.97)
    context.setFillColor(white)

    // Heights are asymmetric on purpose — evenly stepped bars look like a
    // signal-strength meter rather than speech.
    let heights: [CGFloat] = [0.34, 0.62, 1.00, 0.48, 0.84, 0.40, 0.70]
    let barWidth = rect.width * 0.058
    let gap = barWidth * 0.72
    let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
    let maxHeight = rect.height * 0.34
    // Sits above centre, leaving room for the written lines beneath.
    let waveCentre = rect.midY + rect.height * 0.10
    var x = rect.midX - totalWidth / 2

    for height in heights {
        let barHeight = maxHeight * height
        let bar = CGRect(x: x, y: waveCentre - barHeight / 2, width: barWidth, height: barHeight)
        context.addPath(CGPath(
            roundedRect: bar,
            cornerWidth: barWidth / 2,
            cornerHeight: barWidth / 2,
            transform: nil
        ))
        context.fillPath()
        x += barWidth + gap
    }

    // Two written lines, ragged on the right the way real text is. Three would
    // close up into a grey block at small sizes.
    let lineHeight = rect.height * 0.052
    let lineWidths: [CGFloat] = [0.62, 0.42]
    var y = rect.midY - rect.height * 0.13

    for (index, widthFraction) in lineWidths.enumerated() {
        let lineWidth = rect.width * widthFraction
        let line = CGRect(
            x: rect.midX - (rect.width * 0.62) / 2,
            y: y - lineHeight,
            width: lineWidth,
            height: lineHeight
        )
        // The second line is dimmer, which suggests continuing text rather than
        // two equal bars.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: index == 0 ? 0.92 : 0.62))
        context.addPath(CGPath(
            roundedRect: line,
            cornerWidth: lineHeight / 2,
            cornerHeight: lineHeight / 2,
            transform: nil
        ))
        context.fillPath()
        y -= lineHeight * 2.1
    }
}

func renderPNG(size: Int) -> Data {
    let context = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    drawIcon(size: CGFloat(size), context: context)
    let image = context.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:])!
}

// The sizes macOS expects in an iconset.
let variants: [(name: String, size: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

let iconset = outputDirectory.appending(path: "AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for variant in variants {
    let data = renderPNG(size: variant.size)
    try data.write(to: iconset.appending(path: "\(variant.name).png"))
}
print("wrote \(variants.count) sizes to \(iconset.path)")
