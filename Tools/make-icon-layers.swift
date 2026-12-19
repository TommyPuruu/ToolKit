// Draws the glass layers of Resources/AppIcon.icon: swift Tools/make-icon-layers.swift <Assets folder>
// Original artwork (no SF Symbols: Apple's license excludes them from app icons).
// Both tools are built to reach exactly the same distance from the centre on all four sides.
import CoreGraphics
import Foundation

let extent: CGFloat = 345          // half size of the square both tools fill, on a 1024 canvas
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
let headR: CGFloat = 146, tailR: CGFloat = 62
let headY = -reach(headR)
var wrench = circle(headY, headR).union(bar(tailR, headY, reach(tailR) + tailR, tailR))
wrench = wrench.subtracting(bar(56, headY - 400, headY + 40, 56))
wrench = soften(wrench, inner: 34, outer: 14)

// Screwdriver: flat blade at the top, thick round handle.
let gripR: CGFloat = 84
let tipHalf: CGFloat = 54, tipRound: CGFloat = 14
let tipY = -((extent - tipRound) * q + 2 * tipRound - tipHalf)
var driver = bar(tipHalf, tipY, tipY + 104, tipRound).union(bar(40, tipY + 50, 130, 10))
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
// Where the tools cross: a layer of its own, so the mixed colour can be chosen.
func turned(_ p: CGPath, _ degrees: CGFloat) -> CGPath { var t = CGAffineTransform(rotationAngle: degrees * .pi / 180); return p.copy(using: &t)! }
let crossing = turned(wrench, 45).intersection(turned(driver, -45))
try svg(crossing, degrees: 0).write(to: out.appending(path: "crossing.svg"), atomically: true, encoding: .utf8)
