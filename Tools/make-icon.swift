import AppKit
import CoreGraphics

let S: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.displayP3)!
func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 0xFF) / 255, CGFloat(hex >> 8 & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, a])!
}
func squircle(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }

let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Coordinates: origin bottom-left.
let outer = CGRect(x: 100, y: 100, width: 824, height: 824)
// Drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: c(0x000000, 0.45))
ctx.addPath(squircle(outer, 200)); ctx.setFillColor(c(0x1a1a1d)); ctx.fillPath()
ctx.restoreGState()
// Bezel gradient
ctx.saveGState()
ctx.addPath(squircle(outer, 200)); ctx.clip()
ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: [c(0x45444a), c(0x1f1f22), c(0x111113)] as CFArray, locations: [0, 0.45, 1])!,
                       start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
ctx.restoreGState()
// Screen
let inner = CGRect(x: 162, y: 162, width: 700, height: 700)
ctx.saveGState()
ctx.addPath(squircle(inner, 140)); ctx.clip()
ctx.drawLinearGradient(CGGradient(colorsSpace: space,
                                  colors: [c(0x120b3a), c(0x2a1b86), c(0x4b2fb8), c(0x7a52d6), c(0xb79ae9)] as CFArray,
                                  locations: [0, 0.3, 0.55, 0.8, 1])!,
                       start: CGPoint(x: 512, y: 862), end: CGPoint(x: 512, y: 162), options: [])
// soft glow bottom
ctx.drawRadialGradient(CGGradient(colorsSpace: space, colors: [c(0xffffff, 0.12), c(0xffffff, 0)] as CFArray, locations: [0, 1])!,
                       startCenter: CGPoint(x: 512, y: 170), startRadius: 0, endCenter: CGPoint(x: 512, y: 170), endRadius: 420, options: [])
// inner top shade
ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: [c(0x000000, 0.35), c(0x000000, 0)] as CFArray, locations: [0, 1])!,
                       start: CGPoint(x: 512, y: 862), end: CGPoint(x: 512, y: 800), options: [])
ctx.restoreGState()
ctx.addPath(squircle(inner, 140)); ctx.setStrokeColor(c(0x000000, 0.5)); ctx.setLineWidth(3); ctx.strokePath()

// ---- Glyph: monochrome, geometric, original drawing
// (no SF Symbols/emoji: Apple's license excludes them from app icons)
let variant = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "tools"
let glyphGradient = CGGradient(colorsSpace: space, colors: [c(0xffffff), c(0xd9cff2)] as CFArray, locations: [0, 1])!
func rotated(_ path: CGPath, _ degrees: CGFloat, around p: CGPoint) -> CGPath {
    var t = CGAffineTransform(translationX: p.x, y: p.y).rotated(by: degrees * .pi / 180).translatedBy(x: -p.x, y: -p.y)
    return path.copy(using: &t)!
}
func paint(_ shapes: [CGPath]) {
    for shape in shapes {   // painted one by one so overlapping sub-paths never cancel out
        ctx.saveGState(); ctx.addPath(shape); ctx.clip()
        ctx.drawLinearGradient(glyphGradient, start: CGPoint(x: 512, y: 780), end: CGPoint(x: 512, y: 250), options: [])
        ctx.restoreGState()
    }
}
func cut(_ shapes: [CGPath]) {
    ctx.setBlendMode(.clear)
    for shape in shapes { ctx.addPath(shape); ctx.fillPath() }
    ctx.setBlendMode(.normal)
}
/// Open-end wrench along +y from `base`, `length` long; returns solid shape and holes to cut.
func wrench(at base: CGPoint, length: CGFloat, angle: CGFloat) -> ([CGPath], [CGPath]) {
    let w: CGFloat = 58
    let shaft = squircle(CGRect(x: base.x - w / 2, y: base.y, width: w, height: length), w / 2)
    let head = CGPath(ellipseIn: CGRect(x: base.x - 78, y: base.y + length - 70, width: 156, height: 156), transform: nil)
    let ring = CGPath(ellipseIn: CGRect(x: base.x - 56, y: base.y - 50, width: 112, height: 112), transform: nil)
    let jaw = squircle(CGRect(x: base.x - 30, y: base.y + length + 4, width: 60, height: 110), 12)
    let hole = CGPath(ellipseIn: CGRect(x: base.x - 26, y: base.y - 20, width: 52, height: 52), transform: nil)
    let pivot = CGPoint(x: base.x, y: base.y + length / 2)
    return ([shaft, head, ring].map { rotated($0, angle, around: pivot) }, [jaw, hole].map { rotated($0, angle, around: pivot) })
}
/// Flat screwdriver along +y from `base` (tip at the top).
func screwdriver(at base: CGPoint, length: CGFloat, angle: CGFloat) -> ([CGPath], [CGPath]) {
    let grip = squircle(CGRect(x: base.x - 46, y: base.y, width: 92, height: length * 0.46), 40)
    let ferrule = squircle(CGRect(x: base.x - 30, y: base.y + length * 0.44, width: 60, height: 40), 10)
    let shaft = CGPath(rect: CGRect(x: base.x - 15, y: base.y + length * 0.46, width: 30, height: length * 0.46), transform: nil)
    let tip = CGMutablePath()
    tip.move(to: CGPoint(x: base.x - 15, y: base.y + length * 0.92))
    tip.addLine(to: CGPoint(x: base.x - 22, y: base.y + length))
    tip.addLine(to: CGPoint(x: base.x + 22, y: base.y + length))
    tip.addLine(to: CGPoint(x: base.x + 15, y: base.y + length * 0.92))
    tip.closeSubpath()
    var grooves: [CGPath] = []
    for i in 0..<3 {
        grooves.append(squircle(CGRect(x: base.x - 6 + CGFloat(i - 1) * 26, y: base.y + 40, width: 12, height: length * 0.30), 6))
    }
    let pivot = CGPoint(x: base.x, y: base.y + length / 2)
    return ([grip, ferrule, shaft, tip].map { rotated($0, angle, around: pivot) }, grooves.map { rotated($0, angle, around: pivot) })
}

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: c(0x0a0526, 0.55))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
if variant == "tools" {
    // Crossed wrench and screwdriver.
    let (w, wh) = wrench(at: CGPoint(x: 512, y: 250), length: 440, angle: -45)
    let (s, sh) = screwdriver(at: CGPoint(x: 512, y: 240), length: 560, angle: 45)
    paint(w); cut(wh)
    // thin gap where the screwdriver crosses over the wrench
    ctx.setBlendMode(.clear); ctx.setLineWidth(22)
    for shape in s { ctx.addPath(shape); ctx.strokePath() }
    ctx.setBlendMode(.normal)
    paint(s); cut(sh)
} else {
    // Classic toolbox: tapered lid, carry bar across the top, tools peeking out.
    let (w, wh) = wrench(at: CGPoint(x: 600, y: 520), length: 170, angle: -18)
    let (s, sh) = screwdriver(at: CGPoint(x: 420, y: 500), length: 300, angle: 12)
    paint(w); cut(wh); paint(s); cut(sh)
    let lid = CGMutablePath()
    lid.move(to: CGPoint(x: 212, y: 548)); lid.addLine(to: CGPoint(x: 812, y: 548))
    lid.addLine(to: CGPoint(x: 752, y: 640)); lid.addLine(to: CGPoint(x: 272, y: 640)); lid.closeSubpath()
    let lidRounded = lid.copy(strokingWithWidth: 24, lineCap: .round, lineJoin: .round, miterLimit: 4)
    let body = squircle(CGRect(x: 212, y: 290, width: 600, height: 250), 30)
    // gap between tools and lid
    ctx.setBlendMode(.clear); ctx.addPath(lid); ctx.addPath(lidRounded); ctx.fillPath(); ctx.setBlendMode(.normal)
    paint([lid, lidRounded, body])
    let bar = squircle(CGRect(x: 302, y: 700, width: 420, height: 34), 17)
    let posts = [CGRect(x: 302, y: 640, width: 34, height: 80), CGRect(x: 688, y: 640, width: 34, height: 80)].map { squircle($0, 10) }
    paint([bar] + posts)
    // seam between lid and body, latch slot
    cut([CGPath(rect: CGRect(x: 200, y: 536, width: 624, height: 16), transform: nil),
         squircle(CGRect(x: 462, y: 470, width: 100, height: 90), 18)])
    paint([squircle(CGRect(x: 478, y: 484, width: 68, height: 62), 12)])
}
ctx.endTransparencyLayer()
ctx.restoreGState()

let image = ctx.makeImage()!
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var entries: [String] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let small = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
        let name = "icon_\(base)x\(base)@\(scale)x.png"
        try NSBitmapImageRep(cgImage: small.makeImage()!).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
        entries.append("{\"idiom\":\"mac\",\"scale\":\"\(scale)x\",\"size\":\"\(base)x\(base)\",\"filename\":\"\(name)\"}")
    }
}
try "{\"images\":[\(entries.joined(separator: ","))],\"info\":{\"version\":1,\"author\":\"xcode\"}}".write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
