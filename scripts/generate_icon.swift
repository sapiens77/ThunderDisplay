#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Generates ThunderDisplay's sleek minimalist line-art macOS app icon (.icns + 512px PNG).
/// Design: Two refined widescreen minimalist line-art monitors linked by a crisp single-stroke Thunderbolt bolt.
func renderThunderDisplayIcon(size px: Int) -> CGImage? {
    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let scale = s / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // 1. Standard macOS squircle (100pt inset -> 824x824 safe area)
    let pad: CGFloat = 100.0
    let box = CGRect(x: pad, y: pad, width: 1024.0 - pad * 2.0, height: 1024.0 - pad * 2.0)
    let cornerRadius: CGFloat = 186.0
    let squircle = CGPath(roundedRect: box, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft outer macOS icon shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -18),
        blur: 36,
        color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.42])!
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.04, 0.05, 0.09, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Deep dark obsidian-graphite vertical gradient (minimal, Apple Pro dark aesthetic)
    let bgColors = [
        CGColor(colorSpace: cs, components: [0.10, 0.12, 0.18, 1.0])!,
        CGColor(colorSpace: cs, components: [0.04, 0.05, 0.09, 1.0])!
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: 512, y: box.maxY),
            end: CGPoint(x: 512, y: box.minY),
            options: []
        )
    }

    // Subtle ambient center glow
    let glowColors = [
        CGColor(colorSpace: cs, components: [0.22, 0.78, 0.98, 0.16])!,
        CGColor(colorSpace: cs, components: [0.99, 0.82, 0.24, 0.06])!,
        CGColor(colorSpace: cs, components: [0.04, 0.05, 0.09, 0.0])!
    ] as CFArray
    if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 0.45, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: 512, y: 536),
            startRadius: 12,
            endCenter: CGPoint(x: 512, y: 536),
            endRadius: 340,
            options: []
        )
    }

    // 2. Sleek Widescreen Dual-Monitor Minimalist Line Art
    // True widescreen aspect ratio (272 x 192 each), refined 18pt line weight, clean open center bridge
    let cy: CGFloat = 540.0
    let monW: CGFloat = 276.0
    let monH: CGFloat = 196.0
    let leftRect = CGRect(x: 192, y: cy - monH / 2.0, width: monW, height: monH)
    let rightRect = CGRect(x: 556, y: cy - monH / 2.0, width: monW, height: monH)
    let r: CGFloat = 28.0
    let lineW: CGFloat = 19.0
    let gapHalf: CGFloat = 46.0 // Clean breathing opening on inner vertical edges for the Thunderbolt pulse

    let pureWhite = CGColor(colorSpace: cs, components: [0.96, 0.98, 1.0, 0.96])!
    let subtleStand = CGColor(colorSpace: cs, components: [0.85, 0.90, 0.98, 0.48])!

    // Very subtle frosted glass screen tint inside each monitor
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.028])!)
    ctx.addPath(CGPath(roundedRect: leftRect, cornerWidth: r, cornerHeight: r, transform: nil))
    ctx.fillPath()
    ctx.addPath(CGPath(roundedRect: rightRect, cornerWidth: r, cornerHeight: r, transform: nil))
    ctx.fillPath()

    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(lineW)
    ctx.setStrokeColor(pureWhite)

    // Left monitor: C-shaped minimalist rounded outline (cleanly open along the center-right edge where bolt passes)
    let leftFrame = CGMutablePath()
    leftFrame.move(to: CGPoint(x: leftRect.maxX, y: cy + gapHalf))
    leftFrame.addArc(tangent1End: CGPoint(x: leftRect.maxX, y: leftRect.maxY), tangent2End: CGPoint(x: leftRect.minX, y: leftRect.maxY), radius: r)
    leftFrame.addArc(tangent1End: CGPoint(x: leftRect.minX, y: leftRect.maxY), tangent2End: CGPoint(x: leftRect.minX, y: leftRect.minY), radius: r)
    leftFrame.addArc(tangent1End: CGPoint(x: leftRect.minX, y: leftRect.minY), tangent2End: CGPoint(x: leftRect.maxX, y: leftRect.minY), radius: r)
    leftFrame.addArc(tangent1End: CGPoint(x: leftRect.maxX, y: leftRect.minY), tangent2End: CGPoint(x: leftRect.maxX, y: cy - gapHalf), radius: r)
    leftFrame.addLine(to: CGPoint(x: leftRect.maxX, y: cy - gapHalf))
    ctx.addPath(leftFrame)
    ctx.strokePath()

    // Right monitor: mirrored C-shaped minimalist rounded outline (open along center-left edge)
    let rightFrame = CGMutablePath()
    rightFrame.move(to: CGPoint(x: rightRect.minX, y: cy - gapHalf))
    rightFrame.addArc(tangent1End: CGPoint(x: rightRect.minX, y: rightRect.minY), tangent2End: CGPoint(x: rightRect.maxX, y: rightRect.minY), radius: r)
    rightFrame.addArc(tangent1End: CGPoint(x: rightRect.maxX, y: rightRect.minY), tangent2End: CGPoint(x: rightRect.maxX, y: rightRect.maxY), radius: r)
    rightFrame.addArc(tangent1End: CGPoint(x: rightRect.maxX, y: rightRect.maxY), tangent2End: CGPoint(x: rightRect.minX, y: rightRect.maxY), radius: r)
    rightFrame.addArc(tangent1End: CGPoint(x: rightRect.minX, y: rightRect.maxY), tangent2End: CGPoint(x: rightRect.minX, y: cy + gapHalf), radius: r)
    rightFrame.addLine(to: CGPoint(x: rightRect.minX, y: cy + gapHalf))
    ctx.addPath(rightFrame)
    ctx.strokePath()

    // Ultra-clean floating minimalist horizontal bases below each monitor (Apple Pro Display minimalism)
    ctx.setStrokeColor(subtleStand)
    ctx.setLineWidth(14.0)
    let baseY: CGFloat = leftRect.minY - 42.0
    ctx.move(to: CGPoint(x: leftRect.midX - 56, y: baseY))
    ctx.addLine(to: CGPoint(x: leftRect.midX + 56, y: baseY))
    ctx.move(to: CGPoint(x: rightRect.midX - 56, y: baseY))
    ctx.addLine(to: CGPoint(x: rightRect.midX + 56, y: baseY))
    ctx.strokePath()

    // 3. Single Crisp Minimalist Thunderbolt Line Pulse bridging Left -> Right Display
    let bolt = CGMutablePath()
    bolt.move(to: CGPoint(x: 282, y: cy))
    bolt.addLine(to: CGPoint(x: 448, y: cy))
    bolt.addLine(to: CGPoint(x: 520, y: cy + 104))
    bolt.addLine(to: CGPoint(x: 504, y: cy - 104))
    bolt.addLine(to: CGPoint(x: 576, y: cy))
    bolt.addLine(to: CGPoint(x: 742, y: cy))

    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: 22,
        color: CGColor(colorSpace: cs, components: [0.28, 0.82, 1.0, 0.55])!
    )
    ctx.addPath(bolt)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(20.0)
    ctx.replacePathWithStrokedPath()
    ctx.clip()

    let boltColors = [
        CGColor(colorSpace: cs, components: [0.24, 0.84, 0.99, 1.0])!, // Electric Cyan
        CGColor(colorSpace: cs, components: [0.99, 0.84, 0.26, 1.0])!, // Thunderbolt Gold
        CGColor(colorSpace: cs, components: [0.24, 0.84, 0.99, 1.0])!  // Electric Cyan
    ] as CFArray
    if let boltGrad = CGGradient(colorsSpace: cs, colors: boltColors, locations: [0.0, 0.5, 1.0]) {
        ctx.drawLinearGradient(
            boltGrad,
            start: CGPoint(x: 272, y: cy),
            end: CGPoint(x: 752, y: cy),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.restoreGState() // End squircle clip

    // Subtle 2pt top-lit glass rim on squircle
    ctx.saveGState()
    let rimBox = box.insetBy(dx: 1.5, dy: 1.5)
    let rimPath = CGPath(roundedRect: rimBox, cornerWidth: cornerRadius - 1.5, cornerHeight: cornerRadius - 1.5, transform: nil)
    ctx.addPath(rimPath)
    ctx.setLineWidth(2.5)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.16])!)
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "IconGen", code: 2)
    }
}

let rootDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconsetDir = rootDir.appendingPathComponent(".build/AppIcon.iconset", isDirectory: true)
let resourcesDir = rootDir.appendingPathComponent("Resources", isDirectory: true)
let docsAssetsDir = rootDir.appendingPathComponent("docs/assets", isDirectory: true)

let fm = FileManager.default
try? fm.removeItem(at: iconsetDir)
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
try fm.createDirectory(at: docsAssetsDir, withIntermediateDirectories: true)

let specs: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for spec in specs {
    guard let img = renderThunderDisplayIcon(size: spec.px) else {
        fatalError("Failed to render \(spec.name)")
    }
    try savePNG(img, to: iconsetDir.appendingPathComponent(spec.name))
    if spec.px == 512 && spec.name == "icon_512x512.png" {
        try savePNG(img, to: docsAssetsDir.appendingPathComponent("app-icon.png"))
    }
}

let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fatalError("iconutil failed with status \(proc.terminationStatus)")
}
try? fm.removeItem(at: iconsetDir)
print("Generated refined \(icnsURL.path) and docs/assets/app-icon.png")
