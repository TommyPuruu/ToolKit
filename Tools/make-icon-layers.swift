// Draws the glass layers of Resources/AppIcon.icon: swift Tools/make-icon-layers.swift <Assets folder>
// Original artwork (no SF Symbols: Apple's license excludes them from app icons).
// Both tools are built to reach exactly the same distance from the centre on all four sides.
import CoreGraphics
import Foundation

let extent: CGFloat = 360          // half size of the square both tools fill, on a 1024 canvas
let q = CGFloat(2).squareRoot()
func reach(_ r: CGFloat) -> CGFloat { (extent - r) * q }   // axis distance of a round end of radius r
func circle(_ y: CGFloat, _ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: -r, y: y - r, width: 2 * r, height: 2 * r), transform: nil) }
func bar(_ half: CGFloat, _ y0: CGFloat, _ y1: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: -half, y: y0, width: 2 * half, height: y1 - y0), cornerWidth: radius, cornerHeight: radius, transform: nil)
}
func ring(_ p: CGPath, _ k: CGFloat) -> CGPath { p.copy(strokingWithWidth: 2 * k, lineCap: .round, lineJoin: .round, miterLimit: 10) }
func grow(_ p: CGPath, _ k: CGFloat) -> CGPath { p.union(ring(p, k)) }
func shrink(_ p: CGPath, _ k: CGFloat) -> CGPath { p.subtracting(ring(p, k)) }
/// Softens inner corners by `inner` and outer corners by `outer`.
func soften(_ p: CGPath, inner: CGFloat, outer: CGFloat) -> CGPath { grow(shrink(shrink(grow(p, inner), inner), outer), outer) }

// Wrench: open jaw at the top (y negative = up), round tail.
let headR: CGFloat = 168, tailR: CGFloat = 82
let headY = -reach(headR)
var wrench = circle(headY, headR).union(bar(tailR, headY, reach(tailR) + tailR, tailR))
wrench = wrench.subtracting(bar(62, headY - 400, headY + 40, 62))
wrench = soften(wrench, inner: 40, outer: 24)

// Screwdriver: flat blade at the top, thick round handle.
let gripR: CGFloat = 100
let tipHalf: CGFloat = 72, tipRound: CGFloat = 26
let tipY = -((extent - tipRound) * q + 2 * tipRound - tipHalf)
var driver = bar(tipHalf, tipY, tipY + 104, tipRound).union(bar(54, tipY + 50, 130, 10))
driver = driver.union(bar(gripR, 70, reach(gripR) + gripR, gripR))
driver = shrink(grow(driver, 26), 26)   // only inner corners: the outer ones are already round

func svg(_ path: CGPath, degrees: CGFloat) -> String {
    var t = CGAffineTransform(translationX: 512, y: 512).rotated(by: degrees * .pi / 180)
    let p = path.copy(using: &t)!
    let b = p.boundingBoxOfPath
    print(String(format: "x %.1f…%.1f  y %.1f…%.1f", b.minX, b.maxX, b.minY, b.maxY))
    var d = ""
    func f(_ p: CGPoint) -> String { String(format: "%.2f %.2f ", p.x, p.y) }
    p.applyWithBlock { e in
        let a = e.pointee.points
        switch e.pointee.type {
        case .moveToPoint: d += "M" + f(a[0])
        case .addLineToPoint: d += "L" + f(a[0])
        case .addQuadCurveToPoint: d += "Q" + f(a[0]) + f(a[1])
        case .addCurveToPoint: d += "C" + f(a[0]) + f(a[1]) + f(a[2])
        case .closeSubpath: d += "Z"
        @unknown default: break
        }
    }
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\" width=\"1024\" height=\"1024\"><path fill=\"#FFFFFF\" d=\"\(d)\"/></svg>\n"
}
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try svg(wrench, degrees: 45).write(to: out.appending(path: "wrench.svg"), atomically: true, encoding: .utf8)
try svg(driver, degrees: -45).write(to: out.appending(path: "screwdriver.svg"), atomically: true, encoding: .utf8)
// Light inside the glass: nested insets of each tool, fading towards the edge. The glass above refracts them.
func core(_ path: CGPath, degrees: CGFloat, deepest: CGFloat) -> String {
    let steps = 14
    let rings = (1...steps).map { i -> String in
        let full = svg(shrink(path, 10 + (deepest - 10) * CGFloat(i) / CGFloat(steps)), degrees: degrees)
        let d = full.components(separatedBy: " d=\"")[1].components(separatedBy: "\"")[0]
        return "<path fill=\"#FFFFFF\" fill-opacity=\"0.11\" d=\"\(d)\"/>"
    }
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\" width=\"1024\" height=\"1024\">\(rings.joined())</svg>\n"
}
try core(wrench, degrees: 45, deepest: 74).write(to: out.appending(path: "wrench-light.svg"), atomically: true, encoding: .utf8)
try core(driver, degrees: -45, deepest: 84).write(to: out.appending(path: "screwdriver-light.svg"), atomically: true, encoding: .utf8)
func turned(_ p: CGPath, _ degrees: CGFloat) -> CGPath { var t = CGAffineTransform(rotationAngle: degrees * .pi / 180); return p.copy(using: &t)! }
// Reflection on the surface: the sliver of each tool's inset that faces the light (top of the icon).
func shine(_ path: CGPath, degrees: CGFloat) -> String {
    let inset = shrink(turned(path, degrees), 17)
    var shift = CGAffineTransform(translationX: 0, y: 15)
    let sliver = soften(inset.subtracting(inset.copy(using: &shift)!), inner: 0.5, outer: 3)
    return svg(sliver, degrees: 0)
}
try shine(wrench, degrees: 45).write(to: out.appending(path: "wrench-shine.svg"), atomically: true, encoding: .utf8)
try shine(driver, degrees: -45).write(to: out.appending(path: "screwdriver-shine.svg"), atomically: true, encoding: .utf8)
// Coloured glow under each tool. Drawn here because the automatic layer shadow leaves a thin seam
// across refracting glass. The colour is in the SVG: a layer fill would discard the fading.
func glow(_ path: CGPath, degrees: CGFloat, color: String) -> String {
    var t = CGAffineTransform(translationX: 0, y: 16)
    let base = turned(path, degrees).copy(using: &t)!
    let rings = (0..<18).map { i -> String in
        let d = svg(grow(base, 40 - CGFloat(i) * 2.2), degrees: 0).components(separatedBy: " d=\"")[1].components(separatedBy: "\"")[0]
        return "<path fill=\"\(color)\" fill-opacity=\"\(String(format: "%.3f", 0.008 + 0.0022 * Double(i)))\" d=\"\(d)\"/>"
    }
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\" width=\"1024\" height=\"1024\">\(rings.joined())</svg>\n"
}
try glow(wrench, degrees: 45, color: "#2A80FF").write(to: out.appending(path: "wrench-glow.svg"), atomically: true, encoding: .utf8)
try glow(driver, degrees: -45, color: "#FF4A80").write(to: out.appending(path: "screwdriver-glow.svg"), atomically: true, encoding: .utf8)

// Where the tools cross. The wrench's inner light opens up so the screwdriver shows through the glass,
// a lens of its own catches the light there, and the wrench casts a soft contact shadow.
let crossing = turned(wrench, 45).intersection(turned(driver, -45))
let openCore = shrink(turned(wrench, 45), 15).subtracting(grow(crossing, 6))
try svg(soften(openCore, inner: 0.5, outer: 12), degrees: 0).write(to: out.appending(path: "wrench-light.svg"), atomically: true, encoding: .utf8)
try svg(soften(crossing, inner: 0.5, outer: 10), degrees: 0).write(to: out.appending(path: "crossing.svg"), atomically: true, encoding: .utf8)
/// The two edges of the screwdriver seen through the wrench, as thin lines of light.
let seen = shrink(turned(driver, -45), 5).intersection(shrink(turned(wrench, 45), 14))
let edges = seen.subtracting(shrink(turned(driver, -45), 11))
try svg(edges, degrees: 0).write(to: out.appending(path: "crossing-edges.svg"), atomically: true, encoding: .utf8)
let shadowRings = (0..<14).map { i -> String in
    let band = grow(turned(wrench, 45), 34 - CGFloat(i) * 2.4).intersection(turned(driver, -45))
    let d = svg(band, degrees: 0).components(separatedBy: " d=\"")[1].components(separatedBy: "\"")[0]
    return "<path fill=\"#2A0A50\" fill-opacity=\"0.045\" d=\"\(d)\"/>"
}
try "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\" width=\"1024\" height=\"1024\">\(shadowRings.joined())</svg>\n"
    .write(to: out.appending(path: "crossing-shadow.svg"), atomically: true, encoding: .utf8)
/// Light gathered by the lens: pink entering from the screwdriver's side, blue from the wrench's, a bright spot where they mix.
let lensPath = svg(soften(shrink(crossing, 4), inner: 0.5, outer: 10), degrees: 0).components(separatedBy: " d=\"")[1].components(separatedBy: "\"")[0]
try """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024"><defs>
<radialGradient id="p" gradientUnits="userSpaceOnUse" cx="452" cy="452" r="105"><stop offset="0" stop-color="#FF6FC8" stop-opacity="0.95"/><stop offset="1" stop-color="#FF6FC8" stop-opacity="0"/></radialGradient>
<radialGradient id="r" gradientUnits="userSpaceOnUse" cx="578" cy="578" r="95"><stop offset="0" stop-color="#FF4F93" stop-opacity="0.9"/><stop offset="1" stop-color="#FF4F93" stop-opacity="0"/></radialGradient>
<radialGradient id="w" gradientUnits="userSpaceOnUse" cx="500" cy="492" r="62"><stop offset="0" stop-color="#FFFFFF" stop-opacity="0.85"/><stop offset="0.45" stop-color="#E7CCFF" stop-opacity="0.4"/><stop offset="1" stop-color="#E7CCFF" stop-opacity="0"/></radialGradient>
</defs><path fill="url(#p)" d="\(lensPath)"/><path fill="url(#r)" d="\(lensPath)"/><path fill="url(#w)" d="\(lensPath)"/></svg>

""".write(to: out.appending(path: "crossing-light.svg"), atomically: true, encoding: .utf8)
