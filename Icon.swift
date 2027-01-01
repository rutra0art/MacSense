import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let ctx = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
        let r = NSRect(x: 53, y: 53, width: 918, height: 918)
        let shape = NSBezierPath(roundedRect: r, xRadius: 212, yRadius: 212)
        NSGradient(colors: [
            NSColor(red: 0.1, green: 0.18, blue: 0.60, alpha: 1),
            NSColor(red: 0.18, green: 0.62, blue: 0.99, alpha: 1),
        ])!.draw(in: shape, angle: 70)
        NSColor.white.withAlphaComponent(0.24).setStroke()
        shape.lineWidth = 7
        shape.stroke()
        let c = NSBezierPath(ovalIn: r.insetBy(dx: 121, dy: 121))
        c.lineWidth = 28
        NSColor(red: 0.74, green: 0.99, blue: 0.85, alpha: 0.3).setStroke()
        c.stroke()
        let path = NSBezierPath()
        path.move(to: .init(x: 154, y: 506))
        for (x, y) in [(321, 506), (402, 657), (489, 315), (599, 759), (690, 506), (864, 506)] {
            path.line(to: NSPoint(x: x, y: y))
        }
        path.lineWidth = 60
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor(red: 0.95, green: 1, blue: 1, alpha: 1).setStroke()
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
        try image.representation(using: .png, properties: [:])!.write(
            to: out.appendingPathComponent("icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"))
    }
}
