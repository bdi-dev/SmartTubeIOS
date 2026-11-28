#!/usr/bin/env swift
// Generates the OurTube app icon (iOS/macOS AppIcon set, tvOS layered icon and top shelf images,
// Safari extension icons, launch icon) from one vector drawing. No external assets or fonts.
//
//   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift scripts/generate-app-icon.swift
//
// The mark is a rounded play triangle with a small heart cut into it, on a warm gradient. It has no
// text and no Apple or YouTube artwork. iOS and macOS icons are full-bleed opaque squares (the OS
// applies the corner mask); tvOS Back is opaque, Middle and Front keep their transparency.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath
let app = "\(root)/OurTubeApp"
let ios = "\(app)/OurTubeApp/Assets.xcassets"
let tv = "\(app)/OurTubeTV/Assets.xcassets/App Icon & Top Shelf Image.brandassets"

// MARK: - Palette

struct RGB {
    let r: CGFloat, g: CGFloat, b: CGFloat
    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

struct Theme {
    let top: RGB, bottom: RGB, mark: RGB, heart: RGB
}

let light = Theme(top: RGB(0xFFB347), bottom: RGB(0xEE4B3A), mark: RGB(0xFFF7EC), heart: RGB(0xE8412F))
let dark = Theme(top: RGB(0x4A2A22), bottom: RGB(0x1E1210), mark: RGB(0xFFC46B), heart: RGB(0x2A1712))

// MARK: - Drawing

func gradient(_ theme: Theme) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [theme.top.cg, theme.bottom.cg] as CFArray,
        locations: [0, 1])!
}

func fillBackground(_ ctx: CGContext, width: CGFloat, height: CGFloat, theme: Theme) {
    ctx.drawLinearGradient(
        gradient(theme), start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
}

func heartPath(center: CGPoint, size: CGFloat) -> CGPath {
    // Classic two-lobe heart inside a size x size box centred on `center` (y up).
    let p = CGMutablePath()
    let x = center.x - size / 2, y = center.y - size / 2
    func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: x + u * size, y: y + v * size) }
    p.move(to: pt(0.5, 0.08))
    p.addCurve(to: pt(0.0, 0.64), control1: pt(0.30, 0.20), control2: pt(0.0, 0.34))
    p.addCurve(to: pt(0.25, 0.97), control1: pt(0.0, 0.84), control2: pt(0.10, 0.97))
    p.addCurve(to: pt(0.5, 0.80), control1: pt(0.38, 0.97), control2: pt(0.46, 0.89))
    p.addCurve(to: pt(0.75, 0.97), control1: pt(0.54, 0.89), control2: pt(0.62, 0.97))
    p.addCurve(to: pt(1.0, 0.64), control1: pt(0.90, 0.97), control2: pt(1.0, 0.84))
    p.addCurve(to: pt(0.5, 0.08), control1: pt(1.0, 0.34), control2: pt(0.70, 0.20))
    p.closeSubpath()
    return p
}

/// Draws the play mark centred on `center`, scaled so the triangle's bounding box is about `unit` wide.
func drawMark(
    _ ctx: CGContext, center: CGPoint, unit: CGFloat, theme: Theme, mark: Bool = true, heart: Bool = true,
    shadow: Bool = true
) {
    // Triangle in unit coordinates (y up), optically centred: the centroid sits left of the box centre.
    let corner = unit * 0.07
    let a = CGPoint(x: center.x - unit * 0.30, y: center.y + unit * 0.34)
    let b = CGPoint(x: center.x - unit * 0.30, y: center.y - unit * 0.34)
    let c = CGPoint(x: center.x + unit * 0.40, y: center.y)
    let tri = CGMutablePath()
    tri.move(to: a)
    tri.addLine(to: c)
    tri.addLine(to: b)
    tri.closeSubpath()

    if mark {
        ctx.saveGState()
        if shadow {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -unit * 0.025), blur: unit * 0.06,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28))
        }
        // One transparency layer so the shadow follows the combined fill + stroke outline only.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(theme.mark.cg)
        ctx.setStrokeColor(theme.mark.cg)
        ctx.setLineWidth(corner * 2)
        ctx.setLineJoin(.round)
        ctx.addPath(tri)
        ctx.drawPath(using: .fillStroke)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
    if heart {
        ctx.setFillColor(theme.heart.cg)
        let heartCenter = CGPoint(x: center.x - unit * 0.035, y: center.y - unit * 0.005)
        ctx.addPath(heartPath(center: heartCenter, size: unit * 0.27))
        ctx.fillPath()
    }
}

// MARK: - PNG output

func context(_ width: Int, _ height: Int, alpha: Bool) -> CGContext {
    CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
}

func write(_ ctx: CGContext, to path: String) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let image = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fatalError("cannot write \(path)") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("cannot finalize \(path)") }
}

func square(_ size: Int, theme: Theme, to path: String) {
    let ctx = context(size, size, alpha: false)
    let s = CGFloat(size)
    fillBackground(ctx, width: s, height: s, theme: theme)
    drawMark(ctx, center: CGPoint(x: s / 2, y: s / 2), unit: s * 0.62, theme: theme)
    write(ctx, to: path)
}

enum TVLayer { case back, middle, front, flat }

/// A wide tvOS image. `flat` is the full composition; the layers split background, soft glow and mark.
func wide(_ width: Int, _ height: Int, layer: TVLayer, to path: String) {
    let w = CGFloat(width), h = CGFloat(height)
    let ctx = context(width, height, alpha: layer != .flat)
    let center = CGPoint(x: w / 2, y: h / 2)
    switch layer {
    case .back:
        fillBackground(ctx, width: w, height: h, theme: light)
    case .middle:
        // Soft light disc behind the mark so the parallax layers read as separate depth.
        let glow = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22), CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
            ] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(
            glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: h * 0.55, options: [])
    case .front:
        drawMark(ctx, center: center, unit: h * 0.60, theme: light)
    case .flat:
        fillBackground(ctx, width: w, height: h, theme: light)
        drawMark(ctx, center: center, unit: h * 0.62, theme: light)
    }
    write(ctx, to: path)
}

// MARK: - Slots

// iOS, iPadOS and macOS AppIcon set (file names match Contents.json).
for size in [16, 20, 29, 32, 40, 58, 60, 64, 76, 80, 87, 120, 128, 152, 167, 180, 256, 512, 1024] {
    square(size, theme: light, to: "\(ios)/AppIcon.appiconset/icon-\(size).png")
}
square(1024, theme: dark, to: "\(ios)/AppIcon.appiconset/icon-dark-1024.png")
square(1024, theme: light, to: "\(ios)/LaunchIcon.imageset/icon-1024.png")

// Safari extension toolbar icons (the file names are the manifest's sizes).
for size in [16, 48, 96, 128] {
    square(size, theme: light, to: "\(app)/SafariExtension/icons/Icon-\(size).png")
}

// tvOS layered icons: Back (opaque), Middle (glow), Front (mark).
let stacks: [(String, [(Int, Int)])] = [
    ("App Icon.imagestack", [(400, 240), (800, 480)]),
    ("App Icon - App Store.imagestack", [(1280, 768)]),
]
for (stack, sizes) in stacks {
    for (name, layer) in [("Back", TVLayer.back), ("Middle", .middle), ("Front", .front)] {
        for (w, h) in sizes {
            let file = stack.hasPrefix("App Icon -") ? "icon-tv-appstore-\(w)x\(h).png" : "icon-tv-\(w)x\(h).png"
            wide(w, h, layer: layer, to: "\(tv)/\(stack)/\(name).imagestacklayer/Content.imageset/\(file)")
        }
    }
}

// tvOS top shelf images.
wide(1920, 720, layer: .flat, to: "\(tv)/Top Shelf Image.imageset/icon-tv-topshelf-1920x720.png")
wide(2320, 720, layer: .flat, to: "\(tv)/Top Shelf Image Wide.imageset/icon-tv-topshelf-wide-2320x720.png")
wide(4640, 1440, layer: .flat, to: "\(tv)/Top Shelf Image Wide.imageset/icon-tv-topshelf-wide-4640x1440.png")

print("OurTube icons written under \(app)")
