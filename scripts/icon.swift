import AppKit
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}
func circle(_ r: CGFloat) -> NSBezierPath {
    NSBezierPath(ovalIn: NSRect(x: 512 - r, y: 512 - r, width: r * 2, height: r * 2))
}
func draw() {
    let tile = NSBezierPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 190, yRadius: 190)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x12182a, 0.34)
    shadow.shadowBlurRadius = 25
    shadow.shadowOffset = .init(width: 0, height: -16)
    shadow.set()
    color(0x11162a).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0x424b68),color(0x1c2235),color(0x080c17)])!.draw(in: tile, angle: -72)
    color(0xb7c7e5, 0.24).setStroke()
    tile.lineWidth = 6
    tile.stroke()
    NSGradient(starting: color(0x0a0d17), ending: color(0x707991))!.draw(in: circle(291), angle: -90)
    NSGradient(starting: color(0x040712), ending: color(0x161825))!.draw(in: circle(280), angle: -90)
    NSGradient(colors: [color(0xffab0a, 0.96),color(0xff6400, 0.27),color(0xff5500, 0)])!
        .draw(in: circle(278), relativeCenterPosition: .zero)
    do {
        let wave = NSBezierPath()
        wave.appendArc(withCenter: NSPoint(x: 512, y: 512), radius: 218, startAngle: 26, endAngle: 154)
        wave.lineWidth = 18
        wave.lineCapStyle = .round
        color(0xffb334).setStroke()
        wave.stroke()
    }
    NSGradient(colors: [color(0xfff5ae),color(0xffc131),color(0xff6f07)])!
        .draw(in: circle(151), relativeCenterPosition: CGPoint(x: -0.28, y: 0.45))
    color(0xffeca0, 0.6).setStroke()
    let edge = circle(150)
    edge.lineWidth = 3
    edge.stroke()
}
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        let n = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let g = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = g
        g.cgContext.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
        draw()
        NSGraphicsContext.current = nil
        let suffix = scale == 1 ? "" : "@2x"
        let name = "icon_\(size)x\(size)\(suffix).png"
        try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
    }
}
