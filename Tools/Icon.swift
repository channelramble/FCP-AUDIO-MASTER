import AppKit
// Draws the app icon in every size macOS wants, from scratch. A window of the helper that is a program of its own has a place in the Dock.
//
//   swiftc -parse-as-library Tools/Icon.swift -o /tmp/icon && /tmp/icon /tmp && iconutil -c icns /tmp/AppIcon.iconset -o Helper/Resources/AppIcon.icns
@main struct Draw {
    static func icon(_ side: CGFloat) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let c = NSGraphicsContext.current!.cgContext, u = side / 1024
        c.interpolationQuality = .high
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
        func shade(_ top: CGColor, _ bottom: CGColor) -> CGGradient { CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [top, bottom] as CFArray, locations: [0, 1])! }
        // The plate: macOS's own shape and margins.
        let plate = CGRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u), shape = CGPath(roundedRect: plate, cornerWidth: 186 * u, cornerHeight: 186 * u, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -10 * u), blur: 24 * u, color: color(0, 0, 0, 0.35))
        c.addPath(shape); c.setFillColor(color(28, 29, 38)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(shape); c.clip()
        c.drawLinearGradient(shade(color(58, 60, 78), color(20, 21, 29)), start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
        // Three clips in a timeline. The middle one is a voice, and the playhead stands in it.
        func clip(_ x: CGFloat, _ width: CGFloat, _ y: CGFloat, _ height: CGFloat, _ top: CGColor, _ bottom: CGColor) {
            let box = CGRect(x: x * u, y: y * u, width: width * u, height: height * u), path = CGPath(roundedRect: box, cornerWidth: 34 * u, cornerHeight: 34 * u, transform: nil)
            c.saveGState(); c.addPath(path); c.clip()
            c.drawLinearGradient(shade(top, bottom), start: CGPoint(x: 0, y: box.maxY), end: CGPoint(x: 0, y: box.minY), options: [])
            c.restoreGState()
        }
        clip(60, 214, 392, 240, color(92, 96, 122), color(66, 69, 90))
        clip(298, 428, 392, 240, color(74, 158, 255), color(26, 98, 230))
        clip(750, 214, 392, 240, color(92, 96, 122), color(66, 69, 90))
        // The voice.
        let bars: [CGFloat] = [44, 92, 150, 108, 172, 128, 72, 138, 96, 48]
        c.setFillColor(color(255, 255, 255, 0.95))
        for (index, height) in bars.enumerated() {
            let box = CGRect(x: (330 + CGFloat(index) * 38) * u, y: (512 - height / 2) * u, width: 22 * u, height: height * u)
            c.addPath(CGPath(roundedRect: box, cornerWidth: 11 * u, cornerHeight: 11 * u, transform: nil))
        }
        c.fillPath()
        // The playhead.
        c.setFillColor(color(255, 176, 46))
        let line = CGRect(x: 505 * u, y: 268 * u, width: 14 * u, height: 474 * u)
        c.addPath(CGPath(roundedRect: line, cornerWidth: 7 * u, cornerHeight: 7 * u, transform: nil))
        c.fillPath()
        c.move(to: CGPoint(x: 460 * u, y: 790 * u)); c.addLine(to: CGPoint(x: 564 * u, y: 790 * u)); c.addLine(to: CGPoint(x: 564 * u, y: 742 * u)); c.addLine(to: CGPoint(x: 512 * u, y: 690 * u)); c.addLine(to: CGPoint(x: 460 * u, y: 742 * u)); c.closePath()
        c.setLineJoin(.round); c.setLineWidth(16 * u); c.setStrokeColor(color(255, 176, 46)); c.drawPath(using: .fillStroke)
        c.restoreGState()
        // A light edge, as from above.
        c.addPath(CGPath(roundedRect: plate.insetBy(dx: 2 * u, dy: 2 * u), cornerWidth: 184 * u, cornerHeight: 184 * u, transform: nil))
        c.setStrokeColor(color(255, 255, 255, 0.14)); c.setLineWidth(4 * u); c.strokePath()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppIcon.iconset")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] { for scale in [1, 2] { try icon(CGFloat(size * scale)).write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png")) } }
    }
}
