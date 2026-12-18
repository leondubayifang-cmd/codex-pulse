import AppKit

// Render at each icon representation's native size so the fine edge stays sharp.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let transform = NSAffineTransform()
        transform.scale(by: CGFloat(pixels) / 128)
        transform.concat()
        let base = NSBezierPath(roundedRect: CGRect(x: 8, y: 8, width: 112, height: 112), xRadius: 27, yRadius: 27)
        NSGradient(starting: NSColor(srgbRed: 0.12, green: 0.16, blue: 0.15, alpha: 1),
                   ending: NSColor(srgbRed: 0.21, green: 0.27, blue: 0.24, alpha: 1))!.draw(in: base, angle: 65)
        NSColor(white: 0.75, alpha: 0.34).setStroke()
        base.lineWidth = 0.8
        base.stroke()
        let trace = NSBezierPath()
        trace.move(to: CGPoint(x: 23, y: 62))
        for (x,y) in [(41,62),(49,47),(60,87),(71,34),(81,70),(87,62),(105,62)] {
            trace.line(to: CGPoint(x: x, y: y))
        }
        trace.lineWidth = 5.8
        trace.lineCapStyle = .round
        trace.lineJoinStyle = .round
        NSColor(srgbRed: 0.58, green: 0.94, blue: 0.79, alpha: 1).setStroke()
        trace.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
