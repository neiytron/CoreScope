// Renders the CoreScope app icon (all iconset sizes) with CoreGraphics.
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let inset = s * 0.098
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(squircle)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Background gradient
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let colors = [NSColor(srgbRed: 0.06, green: 0.08, blue: 0.16, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.05, green: 0.20, blue: 0.30, alpha: 1).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])

    // Subtle grid
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.06).cgColor)
    ctx.setLineWidth(max(1, s * 0.004))
    for i in 1..<6 {
        let y = rect.minY + rect.height * CGFloat(i) / 6
        ctx.move(to: CGPoint(x: rect.minX, y: y)); ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
        let x = rect.minX + rect.width * CGFloat(i) / 6
        ctx.move(to: CGPoint(x: x, y: rect.minY)); ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
    }
    ctx.strokePath()

    // Chip outline with pins
    let chip = rect.insetBy(dx: rect.width * 0.27, dy: rect.height * 0.27)
    let chipPath = CGPath(roundedRect: chip, cornerWidth: chip.width * 0.14, cornerHeight: chip.width * 0.14, transform: nil)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(s * 0.018)
    ctx.addPath(chipPath)
    ctx.strokePath()
    ctx.setLineCap(.round)
    for i in 0..<4 {
        let t = chip.minX + chip.width * (0.2 + 0.2 * CGFloat(i))
        let u = chip.minY + chip.height * (0.2 + 0.2 * CGFloat(i))
        let pin = s * 0.045
        ctx.move(to: CGPoint(x: t, y: chip.maxY + s * 0.012)); ctx.addLine(to: CGPoint(x: t, y: chip.maxY + pin))
        ctx.move(to: CGPoint(x: t, y: chip.minY - s * 0.012)); ctx.addLine(to: CGPoint(x: t, y: chip.minY - pin))
        ctx.move(to: CGPoint(x: chip.minX - s * 0.012, y: u)); ctx.addLine(to: CGPoint(x: chip.minX - pin, y: u))
        ctx.move(to: CGPoint(x: chip.maxX + s * 0.012, y: u)); ctx.addLine(to: CGPoint(x: chip.maxX + pin, y: u))
    }
    ctx.strokePath()

    // Pulse line
    let pts: [(CGFloat, CGFloat)] = [(0.0, 0.42), (0.22, 0.42), (0.32, 0.36), (0.42, 0.70), (0.52, 0.22), (0.61, 0.56), (0.70, 0.46), (0.80, 0.50), (1.0, 0.50)]
    let line = CGMutablePath()
    for (i, p) in pts.enumerated() {
        let point = CGPoint(x: rect.minX + rect.width * p.0, y: rect.minY + rect.height * p.1)
        if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
    }
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.04, color: NSColor(srgbRed: 0.2, green: 0.9, blue: 1.0, alpha: 0.9).cgColor)
    ctx.addPath(line)
    ctx.setLineWidth(s * 0.034)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let lineColors = [NSColor(srgbRed: 0.25, green: 0.95, blue: 0.75, alpha: 1).cgColor,
                      NSColor(srgbRed: 0.25, green: 0.65, blue: 1.0, alpha: 1).cgColor,
                      NSColor(srgbRed: 0.85, green: 0.45, blue: 1.0, alpha: 1).cgColor] as CFArray
    let lineGradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: lineColors, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(lineGradient, start: CGPoint(x: rect.minX, y: 0), end: CGPoint(x: rect.maxX, y: 0), options: [])
    ctx.restoreGState()

    // Glass highlight
    ctx.addPath(squircle)
    ctx.clip()
    let highlight = [NSColor.white.withAlphaComponent(0.10).cgColor, NSColor.white.withAlphaComponent(0.0).cgColor] as CFArray
    let hg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: highlight, locations: [0, 1])!
    ctx.drawLinearGradient(hg, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY), options: [])
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (base, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! render(base * scale).write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
print("wrote \(outDir)")
