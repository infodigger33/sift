import AppKit
import CoreGraphics

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
/// `--full-bleed`: the iPhone version. Square and opaque, because iOS cuts the rounded corners itself.
let fullBleed = CommandLine.arguments.contains("--full-bleed")
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: (fullBleed ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue)!
// Work in a top-left origin.
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)
if fullBleed {
    // Zoom so the 824 pt icon body fills the whole canvas.
    ctx.scaleBy(x: S / 824, y: S / 824); ctx.translateBy(x: -100, y: -92)
}

func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
func linear(_ colors: [CGColor], _ from: CGPoint, _ to: CGPoint) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
/// Continuous-corner rounded rect (squircle-ish), like Apple's icon shape.
func squircle(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let k: CGFloat = 1.28 * radius   // corner extends further for a smoother, continuous curve
    let (x0, y0, x1, y1) = (r.minX, r.minY, r.maxX, r.maxY)
    p.move(to: CGPoint(x: x0 + k, y: y0))
    p.addLine(to: CGPoint(x: x1 - k, y: y0))
    p.addCurve(to: CGPoint(x: x1, y: y0 + k), control1: CGPoint(x: x1 - k * 0.32, y: y0), control2: CGPoint(x: x1, y: y0 + k * 0.32))
    p.addLine(to: CGPoint(x: x1, y: y1 - k))
    p.addCurve(to: CGPoint(x: x1 - k, y: y1), control1: CGPoint(x: x1, y: y1 - k * 0.32), control2: CGPoint(x: x1 - k * 0.32, y: y1))
    p.addLine(to: CGPoint(x: x0 + k, y: y1))
    p.addCurve(to: CGPoint(x: x0, y: y1 - k), control1: CGPoint(x: x0 + k * 0.32, y: y1), control2: CGPoint(x: x0, y: y1 - k * 0.32))
    p.addLine(to: CGPoint(x: x0, y: y0 + k))
    p.addCurve(to: CGPoint(x: x0 + k, y: y0), control1: CGPoint(x: x0, y: y0 + k * 0.32), control2: CGPoint(x: x0 + k * 0.32, y: y0))
    p.closeSubpath()
    return p
}

// 1. Icon body with soft drop shadow (macOS grid: 824 pt body inside 1024 canvas).
let body = CGRect(x: 100, y: 92, width: 824, height: 824)
let bodyPath = fullBleed ? CGPath(rect: body.insetBy(dx: -2, dy: -2), transform: nil) : squircle(body, 150)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: c(0x000000, 0.35))
ctx.addPath(bodyPath); ctx.setFillColor(c(0x3B6FE0)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
linear([c(0x6FD3FF), c(0x4C8DF6), c(0x5B4FE0)], CGPoint(x: 300, y: 92), CGPoint(x: 724, y: 916))
// Soft top highlight.
let glow = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.35), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 380, y: 160), startRadius: 0, endCenter: CGPoint(x: 380, y: 160), endRadius: 520, options: [])
ctx.restoreGState()

// A photo card: white frame with a picture inside.
func card(center: CGPoint, size: CGSize, angle: CGFloat, shadow: CGFloat, picture: (CGRect) -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle * .pi / 180)
    let r = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    let outer = squircle(r, 46)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: c(0x10124A, shadow))
    ctx.addPath(outer); ctx.setFillColor(c(0xFFFFFF)); ctx.fillPath()
    ctx.restoreGState()
    let inner = r.insetBy(dx: 26, dy: 26)
    ctx.saveGState()
    ctx.addPath(squircle(inner, 26)); ctx.clip()
    picture(inner)
    ctx.restoreGState()
    ctx.restoreGState()
}

// 2. Back card: the duplicate, cooler and quieter.
card(center: CGPoint(x: 440, y: 470), size: CGSize(width: 430, height: 520), angle: -11, shadow: 0.35) { r in
    linear([c(0xC9D6F2), c(0xA9B9E4)], CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.midX, y: r.maxY))
    ctx.setFillColor(c(0xEEF3FF)); ctx.fillEllipse(in: CGRect(x: r.minX + 70, y: r.minY + 80, width: 90, height: 90))
    let hill = CGMutablePath()
    hill.move(to: CGPoint(x: r.minX, y: r.maxY))
    hill.addLine(to: CGPoint(x: r.minX, y: r.maxY - 150))
    hill.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - 200), control: CGPoint(x: r.midX, y: r.maxY - 330))
    hill.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); hill.closeSubpath()
    ctx.addPath(hill); ctx.setFillColor(c(0x8EA3D6)); ctx.fillPath()
}

// 3. Front card: the one you keep, a warm sunset.
card(center: CGPoint(x: 572, y: 548), size: CGSize(width: 450, height: 550), angle: 7, shadow: 0.45) { r in
    linear([c(0xFFC56E), c(0xFF8A65), c(0xF0607E)], CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.midX, y: r.maxY - 120))
    // Sun with a soft halo.
    let sun = CGPoint(x: r.midX + 40, y: r.minY + 215)
    let halo = CGGradient(colorsSpace: cs, colors: [c(0xFFF4C2, 0.9), c(0xFFF4C2, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(halo, startCenter: sun, startRadius: 40, endCenter: sun, endRadius: 170, options: [])
    ctx.setFillColor(c(0xFFF1B8)); ctx.fillEllipse(in: CGRect(x: sun.x - 62, y: sun.y - 62, width: 124, height: 124))
    // Two layers of hills.
    let far = CGMutablePath()
    far.move(to: CGPoint(x: r.minX, y: r.maxY))
    far.addLine(to: CGPoint(x: r.minX, y: r.maxY - 190))
    far.addQuadCurve(to: CGPoint(x: r.midX + 20, y: r.maxY - 210), control: CGPoint(x: r.minX + 110, y: r.maxY - 320))
    far.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - 260), control: CGPoint(x: r.maxX - 90, y: r.maxY - 330))
    far.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); far.closeSubpath()
    ctx.addPath(far); ctx.setFillColor(c(0x7C4F9E)); ctx.fillPath()
    let near = CGMutablePath()
    near.move(to: CGPoint(x: r.minX, y: r.maxY))
    near.addLine(to: CGPoint(x: r.minX, y: r.maxY - 110))
    near.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - 90), control: CGPoint(x: r.midX + 60, y: r.maxY - 250))
    near.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); near.closeSubpath()
    ctx.addPath(near); ctx.setFillColor(c(0x4A2F7A)); ctx.fillPath()
}

// 4. Green "keep" badge with a checkmark.
let badge = CGPoint(x: 776, y: 300)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: c(0x0B3D1A, 0.35))
ctx.setFillColor(c(0xFFFFFF)); ctx.fillEllipse(in: CGRect(x: badge.x - 96, y: badge.y - 96, width: 192, height: 192))
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: badge.x - 80, y: badge.y - 80, width: 160, height: 160)); ctx.clip()
linear([c(0x5EE07D), c(0x24B14B)], CGPoint(x: badge.x, y: badge.y - 80), CGPoint(x: badge.x, y: badge.y + 80))
ctx.restoreGState()
ctx.setStrokeColor(c(0xFFFFFF)); ctx.setLineWidth(26); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: badge.x - 40, y: badge.y + 2))
ctx.addLine(to: CGPoint(x: badge.x - 10, y: badge.y + 32))
ctx.addLine(to: CGPoint(x: badge.x + 44, y: badge.y - 30))
ctx.strokePath()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments.dropFirst().first { !$0.hasPrefix("--") }!))
