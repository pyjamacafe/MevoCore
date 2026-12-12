#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

func drawMevoIcon(size: CGFloat) -> CGImage {
    let px = Int(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Flip to standard top-left origin? Keep CoreGraphics bottom-left (y increases upward).
    let inset = size * 0.095
    let bodyRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = bodyRect.width * 0.225

    // 1. Subtle macOS drop shadow + matte obsidian cube body
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.022),
        blur: size * 0.045,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
    )
    let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.addPath(bodyPath)
    ctx.setFillColor(CGColor(red: 0.11, green: 0.12, blue: 0.145, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to body silhouette for internal lighting & surface finish
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()

    // Rich dark graphite vertical gradient (Mevo Core matte chassis)
    let bodyColors = [
        CGColor(red: 0.23, green: 0.25, blue: 0.29, alpha: 1.0),
        CGColor(red: 0.14, green: 0.155, blue: 0.185, alpha: 1.0),
        CGColor(red: 0.085, green: 0.095, blue: 0.115, alpha: 1.0),
    ] as CFArray
    let bodyGrad = CGGradient(colorsSpace: colorSpace, colors: bodyColors, locations: [0.0, 0.48, 1.0])!
    ctx.drawLinearGradient(
        bodyGrad,
        start: CGPoint(x: size * 0.5, y: bodyRect.maxY),
        end: CGPoint(x: size * 0.5, y: bodyRect.minY),
        options: []
    )

    // Subtle top edge specular catch-light
    let innerInset = max(1, size * 0.008)
    let innerRect = bodyRect.insetBy(dx: innerInset, dy: innerInset)
    let innerPath = CGPath(roundedRect: innerRect, cornerWidth: cornerRadius - innerInset, cornerHeight: cornerRadius - innerInset, transform: nil)
    ctx.addPath(innerPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(1.0, size * 0.012))
    ctx.strokePath()

    // Subtle recessed top mic grille dots (Mevo Core 3-mic array nod)
    if size >= 64 {
        let dotR = size * 0.012
        let dotY = bodyRect.maxY - bodyRect.height * 0.11
        for offset in [-1.0, 0.0, 1.0] as [CGFloat] {
            let cx = size * 0.5 + offset * size * 0.048
            ctx.setFillColor(CGColor(red: 0.04, green: 0.045, blue: 0.055, alpha: 0.85))
            ctx.fillEllipse(in: CGRect(x: cx - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
        }
    }

    // 2. Micro Four Thirds Cinema Lens Assembly
    let center = CGPoint(x: size * 0.5, y: size * 0.48)
    let outerBarrelR = bodyRect.width * 0.355

    // Cast shadow beneath lens barrel
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.025),
        blur: size * 0.05,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.65)
    )
    ctx.setFillColor(CGColor(red: 0.16, green: 0.175, blue: 0.205, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: center.x - outerBarrelR, y: center.y - outerBarrelR, width: outerBarrelR * 2, height: outerBarrelR * 2))
    ctx.restoreGState()

    // Brushed metallic outer mount ring gradient
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: center.x - outerBarrelR, y: center.y - outerBarrelR, width: outerBarrelR * 2, height: outerBarrelR * 2))
    ctx.clip()
    let metalColors = [
        CGColor(red: 0.48, green: 0.51, blue: 0.57, alpha: 1.0),
        CGColor(red: 0.21, green: 0.23, blue: 0.27, alpha: 1.0),
        CGColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1.0),
        CGColor(red: 0.30, green: 0.33, blue: 0.38, alpha: 1.0),
    ] as CFArray
    let metalGrad = CGGradient(colorsSpace: colorSpace, colors: metalColors, locations: [0.0, 0.38, 0.72, 1.0])!
    ctx.drawLinearGradient(
        metalGrad,
        start: CGPoint(x: center.x - outerBarrelR * 0.7, y: center.y + outerBarrelR),
        end: CGPoint(x: center.x + outerBarrelR * 0.7, y: center.y - outerBarrelR),
        options: []
    )
    ctx.restoreGState()

    // Precision dark focus barrel step
    let midBarrelR = outerBarrelR * 0.87
    ctx.setFillColor(CGColor(red: 0.075, green: 0.082, blue: 0.098, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: center.x - midBarrelR, y: center.y - midBarrelR, width: midBarrelR * 2, height: midBarrelR * 2))

    // Subtle fine silver chamfer accent ring (classic cinema lens detail)
    let accentR = outerBarrelR * 0.77
    ctx.setStrokeColor(CGColor(red: 0.76, green: 0.82, blue: 0.90, alpha: 0.35))
    ctx.setLineWidth(max(1.0, size * 0.008))
    ctx.strokeEllipse(in: CGRect(x: center.x - accentR, y: center.y - accentR, width: accentR * 2, height: accentR * 2))

    // Deep optical glass cavity
    let glassR = outerBarrelR * 0.71
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: center.x - glassR, y: center.y - glassR, width: glassR * 2, height: glassR * 2))
    ctx.clip()

    // Multi-coated optical lens reflection (deep indigo -> sapphire -> emerald/cyan tint)
    let glassColors = [
        CGColor(red: 0.03, green: 0.05, blue: 0.10, alpha: 1.0),
        CGColor(red: 0.07, green: 0.18, blue: 0.35, alpha: 1.0),
        CGColor(red: 0.06, green: 0.36, blue: 0.44, alpha: 0.95),
        CGColor(red: 0.03, green: 0.06, blue: 0.12, alpha: 1.0),
    ] as CFArray
    let glassGrad = CGGradient(colorsSpace: colorSpace, colors: glassColors, locations: [0.0, 0.45, 0.78, 1.0])!
    ctx.drawRadialGradient(
        glassGrad,
        startCenter: CGPoint(x: center.x - glassR * 0.18, y: center.y + glassR * 0.16),
        startRadius: glassR * 0.05,
        endCenter: center,
        endRadius: glassR * 1.05,
        options: [.drawsAfterEndLocation]
    )

    // Inner aperture diaphragm / sensor core
    let coreR = glassR * 0.42
    let coreColors = [
        CGColor(red: 0.02, green: 0.03, blue: 0.06, alpha: 1.0),
        CGColor(red: 0.09, green: 0.06, blue: 0.22, alpha: 0.95),
    ] as CFArray
    let coreGrad = CGGradient(colorsSpace: colorSpace, colors: coreColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        coreGrad,
        startCenter: center,
        startRadius: 0,
        endCenter: center,
        endRadius: coreR,
        options: []
    )
    ctx.setStrokeColor(CGColor(red: 0.32, green: 0.78, blue: 0.95, alpha: 0.32))
    ctx.setLineWidth(max(1.0, size * 0.006))
    ctx.strokeEllipse(in: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2))

    // Primary optical highlight crescent (top-left)
    let hlR = glassR * 0.36
    let hlCenter = CGPoint(x: center.x - glassR * 0.34, y: center.y + glassR * 0.34)
    let hlColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.72),
        CGColor(red: 0.65, green: 0.92, blue: 1.0, alpha: 0.22),
        CGColor(red: 0.40, green: 0.80, blue: 1.0, alpha: 0.0),
    ] as CFArray
    let hlGrad = CGGradient(colorsSpace: colorSpace, colors: hlColors, locations: [0.0, 0.45, 1.0])!
    ctx.drawRadialGradient(
        hlGrad,
        startCenter: hlCenter,
        startRadius: 0,
        endCenter: hlCenter,
        endRadius: hlR,
        options: []
    )

    // Secondary magenta/teal anti-reflective coating glint (bottom-right)
    let glintR = glassR * 0.26
    let glintCenter = CGPoint(x: center.x + glassR * 0.38, y: center.y - glassR * 0.34)
    let glintColors = [
        CGColor(red: 0.28, green: 0.92, blue: 0.78, alpha: 0.50),
        CGColor(red: 0.36, green: 0.50, blue: 1.0, alpha: 0.14),
        CGColor(red: 0.2, green: 0.4, blue: 1.0, alpha: 0.0),
    ] as CFArray
    let glintGrad = CGGradient(colorsSpace: colorSpace, colors: glintColors, locations: [0.0, 0.55, 1.0])!
    ctx.drawRadialGradient(
        glintGrad,
        startCenter: glintCenter,
        startRadius: 0,
        endCenter: glintCenter,
        endRadius: glintR,
        options: []
    )
    ctx.restoreGState()

    // 3. Signature Mevo Core Emerald Live Tally LED (upper right)
    let ledCenter = CGPoint(
        x: bodyRect.maxX - bodyRect.width * 0.165,
        y: bodyRect.maxY - bodyRect.height * 0.165
    )
    let ledGlowR = bodyRect.width * 0.095
    let glowColors = [
        CGColor(red: 0.19, green: 0.85, blue: 0.42, alpha: 0.60),
        CGColor(red: 0.19, green: 0.85, blue: 0.42, alpha: 0.0),
    ] as CFArray
    let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(glowGrad, startCenter: ledCenter, startRadius: 0, endCenter: ledCenter, endRadius: ledGlowR, options: [])

    let ledR = bodyRect.width * 0.036
    ctx.setFillColor(CGColor(red: 0.22, green: 0.89, blue: 0.45, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(x: ledCenter.x - ledR, y: ledCenter.y - ledR, width: ledR * 2, height: ledR * 2))
    let ledSpecR = ledR * 0.42
    ctx.setFillColor(CGColor(red: 0.88, green: 1.0, blue: 0.92, alpha: 0.90))
    ctx.fillEllipse(in: CGRect(x: ledCenter.x - ledR * 0.25 - ledSpecR * 0.5, y: ledCenter.y + ledR * 0.25 - ledSpecR * 0.5, width: ledSpecR, height: ledSpecR))

    ctx.restoreGState()
    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    try data.write(to: url)
}

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "Resources/AppIcon.icns"
let outURL = URL(fileURLWithPath: outPath)
let tempIconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("AppIcon-\(UUID().uuidString).iconset", isDirectory: true)

try FileManager.default.createDirectory(at: tempIconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempIconset) }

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
    let img = drawMevoIcon(size: CGFloat(spec.px))
    try savePNG(img, to: tempIconset.appendingPathComponent(spec.name))
}

if args.count > 2 {
    let previewURL = URL(fileURLWithPath: args[2])
    let img = drawMevoIcon(size: 512)
    try savePNG(img, to: previewURL)
}

try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tempIconset.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Generated \(outURL.path)")
