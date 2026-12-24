#!/usr/bin/env swift
// Renders the app icon (docs/design/branding-icons-10.html · 01 反白屏) into the
// asset set `scripts/build-app.sh` consumes.
//
// Two things make this "system compliant" rather than just a picture:
//
//  1. Apple's macOS icon grid — a 1024×1024 canvas with the icon body
//     occupying 824×824, centred (100pt of air on every side). A full-bleed
//     tile ships an icon that visually overpowers its neighbours in the Dock
//     and Finder.
//  2. The body is a SQUIRCLE (superellipse), not a circular-corner rounded
//     rect. macOS icons are superellipses; circular corners read subtly wrong
//     next to system icons at large sizes.
//
// Every slot is drawn from the vector at its own pixel size — the mark is a
// hairline prompt on a light plate, and downscaling a 1024 master thickens it
// into mush at 16/32px.
//
// Usage: swift scripts/render-app-icon.swift [outputRoot]
//   default outputRoot = <repo>/branding

import AppKit
import CoreGraphics
import Foundation

// Design tokens, straight from the icon study.
let backgroundHex: (CGFloat, CGFloat, CGFloat) = (0x0f / 255, 0x1a / 255, 0x29 / 255) // #0f1a29
let gradientStart: (CGFloat, CGFloat, CGFloat) = (0xe8 / 255, 0xee / 255, 1.0)         // #e8eeff
let gradientEnd: (CGFloat, CGFloat, CGFloat) = (0x94 / 255, 0xb2 / 255, 1.0)           // #94b2ff

// Apple's macOS icon grid.
let canvas: CGFloat = 1024
let body: CGFloat = 824
let bodyInset: CGFloat = (canvas - body) / 2   // 100
/// Superellipse exponent. Apple's app-icon shape sits near 5: squarer than a
/// circle, softer than a rounded rect's circular arc.
let squircleExponent: CGFloat = 5

func rgb(_ c: (CGFloat, CGFloat, CGFloat), alpha: CGFloat = 1) -> CGColor {
    CGColor(red: c.0, green: c.1, blue: c.2, alpha: alpha)
}

/// The icon body as a superellipse path in `rect`'s coordinate space.
/// Sampled rather than bezier-approximated: at 720 points the polygon is
/// visually identical to the curve, and it can't drift from the definition.
func squirclePath(in rect: CGRect, exponent n: CGFloat = squircleExponent) -> CGPath {
    let path = CGMutablePath()
    let cx = rect.midX
    let cy = rect.midY
    let a = rect.width / 2
    let b = rect.height / 2
    let steps = 720
    for step in 0...steps {
        let t = CGFloat(step) / CGFloat(steps) * 2 * .pi
        let ct = cos(t)
        let st = sin(t)
        // |x/a|^n + |y/b|^n = 1, parameterised by the angle.
        let x = cx + a * copysign(pow(abs(ct), 2 / n), ct)
        let y = cy + b * copysign(pow(abs(st), 2 / n), st)
        if step == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

/// Detail level for a given pixel size.
///
/// The design's proportions (screen at 56% of the body, prompt at 12.5% of the
/// screen) are what they should be at Dock / Finder sizes, but at 16–32px a
/// 56% screen is 7px and the prompt inside it collapses into a smudge. So the
/// small slots get the same drawing with the screen grown and the prompt
/// thickened — ordinary icon hinting, interpolated across 32…128px so no two
/// sizes look like different marks.
func detail(forPixels pixels: Int) -> (screenInset: CGFloat, promptWeight: CGFloat) {
    let t = min(max((CGFloat(pixels) - 32) / (128 - 32), 0), 1)
    let inset = 14 + (22 - 14) * t          // design units, 0…100
    let weight = 16 + (12.5 - 16) * t       // prompt stroke, % of screen width
    return (inset, weight)
}

/// One icon at one pixel size. All geometry is expressed on the design's
/// 100×100 grid *of the icon body* and mapped onto the 824 body, so the
/// proportions the designer drew are preserved at every size.
func renderIcon(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let scale = size / canvas       // canvas units → target pixels
    let b = body * scale            // body edge in pixels
    let inset = bodyInset * scale
    /// Design grid (0…100) → pixels, relative to the body's origin.
    let k = b / 100

    let detail = detail(forPixels: pixels)
    let screenInset = detail.screenInset
    let screenSide = 100 - 2 * screenInset

    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { fatalError("could not create \(pixels)px context") }

    // The design is authored top-left origin; CoreGraphics is bottom-left.
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let bodyRect = CGRect(x: inset, y: inset, width: b, height: b)

    // 1. Dark plate — the squircle body.
    ctx.setFillColor(rgb(backgroundHex))
    ctx.addPath(squirclePath(in: bodyRect))
    ctx.fillPath()

    // 2. The screen — light rounded rect with the one gradient. A screen is a
    //    UI rect, not an icon body, so it keeps circular corners.
    let screenRect = CGRect(
        x: inset + screenInset * k,
        y: inset + screenInset * k,
        width: screenSide * k,
        height: screenSide * k
    )
    let screen = CGPath(
        roundedRect: screenRect,
        cornerWidth: 15 * k,
        cornerHeight: 15 * k,
        transform: nil
    )
    ctx.saveGState()
    ctx.addPath(screen)
    ctx.clip()
    if let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [rgb(gradientStart), rgb(gradientEnd)] as CFArray,
        locations: [0, 1]
    ) {
        // objectBoundingBox gradient: top-left → bottom-right of the screen.
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: screenRect.minX, y: screenRect.minY),
            end: CGPoint(x: screenRect.maxX, y: screenRect.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    // 3. The prompt — negative-space ">" then its underscore. Expressed in
    //    SCREEN-relative units (the design's screen is 56 wide: 34→0.214,
    //    47→0.446, 63→0.732, 66→0.786) so it grows and thickens with the
    //    hinted screen instead of staying pinned to absolute design coords.
    func px(_ u: CGFloat) -> CGFloat { screenRect.minX + u * screenRect.width }
    func py(_ v: CGFloat) -> CGFloat { screenRect.minY + v * screenRect.height }

    ctx.setStrokeColor(rgb(backgroundHex))
    ctx.setLineWidth(detail.promptWeight / 100 * screenRect.width)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    ctx.beginPath()
    ctx.move(to: CGPoint(x: px(0.214), y: py(0.268)))
    ctx.addLine(to: CGPoint(x: px(0.446), y: py(0.5)))
    ctx.addLine(to: CGPoint(x: px(0.214), y: py(0.732)))
    ctx.strokePath()

    ctx.beginPath()
    ctx.move(to: CGPoint(x: px(0.5), y: py(0.732)))
    ctx.addLine(to: CGPoint(x: px(0.786), y: py(0.732)))
    ctx.strokePath()

    guard let image = ctx.makeImage() else { fatalError("render failed at \(pixels)px") }
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: pixels, height: pixels)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fatalError("png encode failed at \(pixels)px")
    }
    return data
}

// `#filePath` rather than argv[0]: the script is run as `swift scripts/…`,
// where argv[0] is the script itself, but a compiled copy or a different cwd
// would silently redirect the output (it once wrote into scripts/branding/).
let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // scripts/
    .deletingLastPathComponent()  // repo root

let outputRoot = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : repoRoot.appendingPathComponent("branding")

// Asset-catalog names the Xcode project (and build-app.sh) expects: the 1024
// master is `icon-512@2x.png`, and its `@1x` sibling is the 512 slot.
let slots: [(name: String, pixels: Int)] = [
    ("icon-16.png", 16),
    ("icon-16@2x.png", 32),
    ("icon-32.png", 32),
    ("icon-32@2x.png", 64),
    ("icon-128.png", 128),
    ("icon-128@2x.png", 256),
    ("icon-256.png", 256),
    ("icon-256@2x.png", 512),
    ("icon-512.png", 512),
    ("icon-512@2x.png", 1024),
]

let fm = FileManager.default
let iconsDir = outputRoot.appendingPathComponent("icons", isDirectory: true)
try fm.createDirectory(at: iconsDir, withIntermediateDirectories: true)

for slot in slots {
    let url = iconsDir.appendingPathComponent(slot.name)
    try renderIcon(pixels: slot.pixels).write(to: url)
    print("wrote \(slot.name) (\(slot.pixels)px)")
}

// Legacy flat master some older tooling reads; same 1024 render.
try renderIcon(pixels: 1024).write(to: outputRoot.appendingPathComponent("AppIcon.png"))
print("wrote AppIcon.png (1024px)")
