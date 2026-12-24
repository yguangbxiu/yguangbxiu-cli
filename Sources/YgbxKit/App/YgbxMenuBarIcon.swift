import AppKit

/// Menu-bar mark for the app icon (docs/design/branding-icons-10.html · 01 反白屏).
///
/// The Dock icon is a three-layer picture — dark body, light screen, negative
/// prompt. None of that survives an 18pt menu bar: the body eats the canvas,
/// the screen leaves the prompt four points wide, and at 1x the whole thing
/// resamples into a grey chip. So the menu bar keeps the *glyph* and drops the
/// container — which is also the platform contract: menu-bar extras are
/// template images (one ink, no baked colour) so macOS draws them dark on a
/// light bar and light on a dark one.
///
/// Crispness is engineered, not hoped for:
///
///  • **Hinting instead of scaling.** Each scale is rasterised on its own, and
///    the stroke weight is chosen for that scale: 1pt at 1x (a single device
///    pixel) and 1.5pt at 2x (three). A single 1.5pt stroke would blur across
///    two pixels at 1x; a single 1pt stroke would look thin on Retina.
///  • **Pixel-aligned horizontals.** The underscore sits on y = 4.5 with an
///    even stroke, so it covers whole pixels at both scales instead of
///    straddling an edge.
///  • **45° arms.** A chevron rasterises as a clean staircase only on the
///    diagonal; the arms here are exactly 5×5, and the join is rounded so the
///    apex keeps its notch at 1x instead of welding shut.
@MainActor
enum YgbxMenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    /// Design-space geometry, in the 18pt box (bottom-left origin).
    private static let chevronPoints: [NSPoint] = [
        NSPoint(x: 4.5, y: 13.5),
        NSPoint(x: 9.5, y: 8.5),
        NSPoint(x: 4.5, y: 3.5),
    ]
    private static let underscorePoints: [NSPoint] = [
        NSPoint(x: 10.5, y: 4.5),
        NSPoint(x: 14.0, y: 4.5),
    ]

    /// Stroke weight per backing scale — see the hinting note above.
    private static func strokeWidth(forScale scale: Int) -> CGFloat {
        scale >= 2 ? 1.5 : 1.0
    }

    /// Ink for the rasterised reps. Template images are recoloured by AppKit,
    /// so only alpha matters; black keeps the antialiasing honest if the
    /// system ever draws it untinted.
    private static let ink = NSColor.black

    static func make() -> NSImage {
        let image = NSImage(size: size)
        for scale in 1...2 {
            image.addRepresentation(bitmapRepresentation(scale: scale))
        }
        image.isTemplate = true
        return image
    }

    private static func bitmapRepresentation(scale: Int) -> NSBitmapImageRep {
        let pixels = Int(size.width) * scale
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!

        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        context.shouldAntialias = true
        NSGraphicsContext.current = context

        // Work in the 18pt design space; the context scales it to pixels.
        context.cgContext.concatenate(
            CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale))
        )

        ink.setStroke()
        let width = strokeWidth(forScale: scale)

        let chevron = NSBezierPath()
        chevron.move(to: chevronPoints[0])
        chevron.line(to: chevronPoints[1])
        chevron.line(to: chevronPoints[2])

        let underscore = NSBezierPath()
        underscore.move(to: underscorePoints[0])
        underscore.line(to: underscorePoints[1])

        for path in [chevron, underscore] {
            path.lineWidth = width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        }

        NSGraphicsContext.restoreGraphicsState()

        // Represent 18×18 points regardless of how many pixels were drawn.
        rep.size = size
        return rep
    }
}
