// Draws the app icon: swift icon.swift AppIcon.icns
//
// The cup is the one of the menu bar app that keepalive 1.x had.
import AppKit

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
    let colors = [CGColor(srgbRed: 1.00, green: 0.72, blue: 0.30, alpha: 1), CGColor(srgbRed: 0.91, green: 0.38, blue: 0.17, alpha: 1)]
    cg.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1])!,
                          start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    cg.restoreGState()

    let white = CGColor(gray: 1, alpha: 1)
    cg.setFillColor(white)
    cg.setStrokeColor(white)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    // The cup: straight sides, a round bottom.
    let (left, right, top): (CGFloat, CGFloat, CGFloat) = (292, 652, 548)
    cg.move(to: CGPoint(x: left, y: top))
    cg.addLine(to: CGPoint(x: right, y: top))
    cg.addLine(to: CGPoint(x: right, y: 470))
    cg.addArc(center: CGPoint(x: 472, y: 470), radius: 180, startAngle: 0, endAngle: .pi, clockwise: true)
    cg.closePath()
    cg.setLineWidth(28)
    cg.drawPath(using: .fillStroke)
    // The handle and the saucer.
    cg.setLineWidth(40)
    cg.move(to: CGPoint(x: right, y: 515))
    cg.addLine(to: CGPoint(x: 672, y: 515))
    cg.addArc(center: CGPoint(x: 672, y: 447), radius: 68, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
    cg.addLine(to: CGPoint(x: 638, y: 379))
    cg.strokePath()
    cg.move(to: CGPoint(x: left, y: 262))
    cg.addLine(to: CGPoint(x: right, y: 262))
    cg.strokePath()
    // Steam.
    cg.setLineWidth(34)
    for x: CGFloat in [372, 472, 572] {
        cg.move(to: CGPoint(x: x + 8, y: 628))
        cg.addCurve(to: CGPoint(x: x, y: 700), control1: CGPoint(x: x - 34, y: 655), control2: CGPoint(x: x - 24, y: 680))
        cg.addCurve(to: CGPoint(x: x - 8, y: 772), control1: CGPoint(x: x + 24, y: 720), control2: CGPoint(x: x + 34, y: 745))
    }
    cg.strokePath()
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
