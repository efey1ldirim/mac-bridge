// Draws Resources/AppIcon.icns: a bridge on an indigo→blue rounded square (macOS icon grid: 824 pt body on 1024).
import AppKit

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func draw(size: Int) -> Data {
    let s = CGFloat(size) / 1024
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s, y: s)
    // Body with a soft drop shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.3))
    ctx.addPath(path); ctx.setFillColor(color(0x6155F5)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0x6155F5), color(0x0088FF)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Bridge (y grows upwards here).
    let white = CGColor(gray: 1, alpha: 1)
    ctx.setStrokeColor(white); ctx.setFillColor(white); ctx.setLineCap(.round)
    let left: CGFloat = 250, right: CGFloat = 774, deckY: CGFloat = 430, archTop: CGFloat = 700
    // Arch: a parabola from deck to deck.
    let arch = CGMutablePath()
    arch.move(to: CGPoint(x: left, y: deckY))
    arch.addQuadCurve(to: CGPoint(x: right, y: deckY), control: CGPoint(x: 512, y: archTop * 2 - deckY))
    ctx.addPath(arch); ctx.setLineWidth(46); ctx.strokePath()
    // Hangers between arch and deck.
    ctx.setLineWidth(18)
    for i in 1...5 {
        let t = CGFloat(i) / 6
        let x = left + (right - left) * t
        let y = (1 - t) * (1 - t) * deckY + 2 * (1 - t) * t * (archTop * 2 - deckY) + t * t * deckY
        ctx.move(to: CGPoint(x: x, y: deckY)); ctx.addLine(to: CGPoint(x: x, y: y - 10)); ctx.strokePath()
    }
    // Deck.
    ctx.addPath(CGPath(roundedRect: CGRect(x: 200, y: deckY - 30, width: 624, height: 56), cornerWidth: 28, cornerHeight: 28, transform: nil))
    ctx.fillPath()
    // Piers.
    for x in [300.0, 724.0] {
        ctx.addPath(CGPath(roundedRect: CGRect(x: x - 22, y: 250, width: 44, height: deckY - 260), cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.fillPath()
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! draw(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
try! draw(size: 512).write(to: out.deletingPathExtension().appendingPathExtension("png"))
print("Wrote \(out.path)")
