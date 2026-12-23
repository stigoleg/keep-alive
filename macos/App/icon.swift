// Draws the app icon: swift icon.swift AppIcon.icns
//
// What the app does: the warm circle of a Mac that is kept awake flows out over
// the cool night. The cup is the one of the menu bar app that keepalive 1.x had.
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    let cg = context.cgContext
    cg.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // The shape and margins of the macOS icon grid.
    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
    cg.addPath(plate)
    cg.setFillColor(CGColor(gray: 1, alpha: 1))
    cg.fillPath()
    cg.restoreGState()
    cg.saveGState()
    cg.addPath(plate)
    cg.clip()
    // From the top left to the bottom right of a square.
    func fill(_ colors: [CGColor], _ rect: CGRect) {
        cg.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!,
                              start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY),
                              options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    fill([color(0x8E9BFF), color(0x4A6FD8)], CGRect(x: 100, y: 100, width: 824, height: 824))

    // The moon: a disc without another disc.
    cg.saveGState()
    cg.addRect(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    cg.addEllipse(in: CGRect(x: 706, y: 748, width: 150, height: 150))
    cg.clip(using: .evenOdd)
    cg.setFillColor(CGColor(gray: 1, alpha: 0.95))
    cg.fillEllipse(in: CGRect(x: 672, y: 696, width: 168, height: 168))
    cg.restoreGState()

    // The circle, larger than what is seen of it.
    let circle = CGRect(x: -38, y: -38, width: 860, height: 860)
    cg.saveGState()
    cg.setShadow(offset: .zero, blur: 40 * CGFloat(pixels) / 1024, color: CGColor(gray: 0, alpha: 0.28))
    cg.setFillColor(color(0xEE7B45))
    cg.fillEllipse(in: circle)
    cg.restoreGState()
    cg.saveGState()
    cg.addEllipse(in: circle)
    cg.clip()
    fill([color(0xFFB27D), color(0xE2602F)], circle)
    cg.restoreGState()

    // The cup: straight sides, a round bottom.
    cg.translateBy(x: -42, y: -34)
    cg.setShadow(offset: CGSize(width: 0, height: -8 * CGFloat(pixels) / 1024), blur: 18 * CGFloat(pixels) / 1024, color: color(0x8A2F1C, 0.35))
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    let white = CGColor(gray: 1, alpha: 1)
    cg.setFillColor(white)
    cg.setStrokeColor(white)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    let (left, right, top): (CGFloat, CGFloat, CGFloat) = (292, 612, 528)
    let radius = (right - left) / 2
    cg.move(to: CGPoint(x: left, y: top))
    cg.addLine(to: CGPoint(x: right, y: top))
    cg.addLine(to: CGPoint(x: right, y: 460))
    cg.addArc(center: CGPoint(x: left + radius, y: 460), radius: radius, startAngle: 0, endAngle: .pi, clockwise: true)
    cg.closePath()
    cg.setLineWidth(28)
    cg.drawPath(using: .fillStroke)
    // The handle and the saucer.
    cg.setLineWidth(38)
    cg.move(to: CGPoint(x: right, y: 500))
    cg.addLine(to: CGPoint(x: right + 18, y: 500))
    cg.addArc(center: CGPoint(x: right + 18, y: 438), radius: 62, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
    cg.addLine(to: CGPoint(x: right - 14, y: 376))
    cg.strokePath()
    cg.move(to: CGPoint(x: left, y: 262))
    cg.addLine(to: CGPoint(x: right, y: 262))
    cg.strokePath()
    // Steam.
    cg.setLineWidth(32)
    for x: CGFloat in [362, 452, 542] {
        cg.move(to: CGPoint(x: x + 8, y: 604))
        cg.addCurve(to: CGPoint(x: x, y: 668), control1: CGPoint(x: x - 32, y: 628), control2: CGPoint(x: x - 22, y: 650))
        cg.addCurve(to: CGPoint(x: x - 8, y: 732), control1: CGPoint(x: x + 22, y: 686), control2: CGPoint(x: x + 32, y: 708))
    }
    cg.strokePath()
    cg.endTransparencyLayer()
    cg.restoreGState()
    return rep.representation(using: .png, properties: [:])!
}

let output = URL(filePath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appending(path: "icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let iconutil = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", "-o", output.path, set.path])
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(iconutil.terminationStatus)
