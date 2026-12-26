#!/usr/bin/env swift
// Renders the app icon (spark-prompt-rebalance.html · 主推档 R17 / 终端 44 / 底线 26)
// into the asset set `scripts/build-app.sh` consumes.
//
// The mark is the "spark prompt": a hard-cut ivory chevron (>), an amber
// four-point spark with a tiny ivory pupil, and a short ivory underscore, on
// a deep navy plate. Every slot is drawn from the same 120×120 vector grid at
// its own pixel size, so the 16px slot stays crisp instead of inheriting a
// downscale kernel's blur.
//
// Usage: swift scripts/render-app-icon.swift [outputRoot]
//   default outputRoot = <repo>/branding

import AppKit
import CoreGraphics
import Foundation

// Design tokens, straight from spark-prompt-rebalance.html (主推档).
let plateHex: (CGFloat, CGFloat, CGFloat) = (0x0e / 255, 0x15 / 255, 0x25 / 255) // #0E1525
let ivoryHex: (CGFloat, CGFloat, CGFloat) = (0xf2 / 255, 0xf7 / 255, 0xf5 / 255) // #F2F7F5
let amberHex: (CGFloat, CGFloat, CGFloat) = (0xff / 255, 0xb5 / 255, 0x47 / 255) // #FFB547

let designGrid: CGFloat = 120

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ c: (CGFloat, CGFloat, CGFloat), alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [c.0, c.1, c.2, alpha])!
}

/// One icon at one pixel size. All geometry is expressed on the 120×120 design
/// grid and scaled to `pixels`, matching the authored SVG point for point.
func renderIcon(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let k = size / designGrid
    func px(_ v: CGFloat) -> CGFloat { v * k }

    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { fatalError("could not create \(pixels)px context") }

    // The design is authored top-left origin; CoreGraphics is bottom-left.
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // 1. Deep navy plate — inset 4, corner radius 22.
    ctx.setFillColor(rgb(plateHex))
    ctx.addPath(CGPath(
        roundedRect: CGRect(x: px(4), y: px(4), width: px(112), height: px(112)),
        cornerWidth: px(22),
        cornerHeight: px(22),
        transform: nil
    ))
    ctx.fillPath()

    // 2. Prompt chevron: M28 38 L50 60 L28 82, ivory, width 7, butt/miter.
    ctx.setStrokeColor(rgb(ivoryHex))
    ctx.setLineWidth(px(7))
    ctx.setLineCap(.butt)
    ctx.setLineJoin(.miter)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: px(28), y: px(38)))
    ctx.addLine(to: CGPoint(x: px(50), y: px(60)))
    ctx.addLine(to: CGPoint(x: px(28), y: px(82)))
    ctx.strokePath()

    // 3. Amber four-point spark: R17 @ (83, 55), k = 0.22R, stroke = 0.082R,
    //    plus the ivory pupil at (cx - 0.07R, cy - 0.07R), radius 0.125R.
    let R: CGFloat = 17
    let cx: CGFloat = 83
    let cy: CGFloat = 55
    let kStar = R * 0.22
    let starStroke = R * 0.082
    let pupilR = R * 0.125
    let star = CGMutablePath()
    star.move(to: CGPoint(x: px(cx), y: px(cy - R)))
    star.addQuadCurve(to: CGPoint(x: px(cx + R), y: px(cy)),
                      control: CGPoint(x: px(cx + kStar), y: px(cy - kStar)))
    star.addQuadCurve(to: CGPoint(x: px(cx), y: px(cy + R)),
                      control: CGPoint(x: px(cx + kStar), y: px(cy + kStar)))
    star.addQuadCurve(to: CGPoint(x: px(cx - R), y: px(cy)),
                      control: CGPoint(x: px(cx - kStar), y: px(cy + kStar)))
    star.addQuadCurve(to: CGPoint(x: px(cx), y: px(cy - R)),
                      control: CGPoint(x: px(cx - kStar), y: px(cy - kStar)))
    star.closeSubpath()
    ctx.setFillColor(rgb(amberHex))
    ctx.setStrokeColor(rgb(amberHex))
    ctx.setLineWidth(px(starStroke))
    ctx.setLineJoin(.round)
    ctx.addPath(star)
    ctx.drawPath(using: .fillStroke)

    ctx.setFillColor(rgb(ivoryHex))
    ctx.addArc(
        center: CGPoint(x: px(cx - R * 0.07), y: px(cy - R * 0.07)),
        radius: px(pupilR),
        startAngle: 0,
        endAngle: 2 * .pi,
        clockwise: false
    )
    ctx.fillPath()

    // 4. Underscore: M53 97 H79, ivory, width 6, butt cap.
    ctx.setStrokeColor(rgb(ivoryHex))
    ctx.setLineWidth(px(6))
    ctx.setLineCap(.butt)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: px(53), y: px(97)))
    ctx.addLine(to: CGPoint(x: px(79), y: px(97)))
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
