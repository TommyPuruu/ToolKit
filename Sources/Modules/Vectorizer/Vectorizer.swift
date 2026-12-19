import CoreGraphics
import Foundation
import ImageIO

struct VectorizerOptions: Sendable, Equatable {
    enum Style: String, CaseIterable, Identifiable, Sendable {
        case logo, illustration, photo, blackAndWhite
        var id: String { rawValue }
    }

    var style: Style = .logo
    /// Upper limit: nearly identical colours are merged.
    var colors = 12
    var detail = 0.5
    var smoothness = 0.5
    /// Black and white only: 0.5 is the automatic threshold.
    var threshold = 0.5
    var removeBackground = false

    static func preset(_ style: Style) -> VectorizerOptions {
        switch style {
        case .logo: return VectorizerOptions(style: style, colors: 12, detail: 0.6, smoothness: 0.4)
        case .illustration: return VectorizerOptions(style: style, colors: 24, detail: 0.6, smoothness: 0.4)
        case .photo: return VectorizerOptions(style: style, colors: 48, detail: 0.6, smoothness: 0.5)
        case .blackAndWhite: return VectorizerOptions(style: style, colors: 2, detail: 0.6, smoothness: 0.4)
        }
    }
}

/// Bitmap → vector, entirely on device.
///
/// 1. The image is smoothed (edges kept) and reduced to a few flat colours in OKLab.
/// 2. Specks are absorbed by the surrounding area.
/// 3. The borders between areas are traced once and shared by both sides, so shapes never overlap or leave gaps.
/// 4. Every border is split at its corners and fitted with lines and cubic Béziers.
enum Vectorizer {
    typealias Lab = SIMD4<Float>   // L, a, b, opacity (0 or 1)

    static func vectorize(_ url: URL, options: VectorizerOptions) throws -> VectorDrawing {
        let bitmap = try load(url, options: options)
        let pixels = bitmap.pixels
        try Task.checkCancellation()
        var (labels, palette) = options.style == .blackAndWhite
            ? threshold(pixels, offset: Float(options.threshold - 0.5) * 0.8)
            : quantize(pixels, bitmap.width, bitmap.height, scale: bitmap.scale, options: options)
        try Task.checkCancellation()

        // Specks smaller than this (in working pixels) disappear; strongly contrasting ones survive longer.
        let coarse = 1 - options.detail
        let minArea = (options.style == .photo ? 260 : 130) * coarse * coarse + 5
        var regions = Regions(labels: &labels, width: bitmap.width, height: bitmap.height, palette: palette, minArea: minArea)
        try Task.checkCancellation()
        if options.removeBackground { regions.removeBackground(allOf: options.style == .blackAndWhite ? 1 : nil) }

        let chains = BorderTracer.trace(regions)
        try Task.checkCancellation()
        let scale = bitmap.originalWidth / Double(bitmap.width)
        let scaleY = bitmap.originalHeight / Double(bitmap.height)
        let fitter = CurveFitter(smoothness: options.smoothness, scale: bitmap.scale)
        var fitted = [[CurveFitter.Piece]](repeating: [], count: chains.count)
        fitted.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            parallel(chains.count) { range in
                for i in range { out[i] = fitter.fit(chains[i]) }
            }
        }
        try Task.checkCancellation()
        let layers = assemble(regions, chains, fitted, palette) { CGPoint(x: $0.x * scale, y: $0.y * scaleY) }
        guard !layers.isEmpty else { throw VectorizerError.empty }
        let touching = layers.count > 1
        return VectorDrawing(width: bitmap.originalWidth, height: bitmap.originalHeight, layers: layers, seam: touching ? 0.8 * scale : 0)
    }

    /// Splits `0..<count` in slices that run on as many cores as the power and thermal state allow.
    static func parallel(_ count: Int, _ body: @Sendable (Range<Int>) -> Void) {
        guard count > 0 else { return }
        let slices = min(count, max(1, ThermalAwareTaskScheduler.currentBudget().concurrency))
        DispatchQueue.concurrentPerform(iterations: slices) { i in
            body(count * i / slices ..< count * (i + 1) / slices)
        }
    }

    // MARK: - Loading

    struct Bitmap {
        let width: Int, height: Int
        let originalWidth: Double, originalHeight: Double
        /// How much the source was enlarged, 1 when it was not.
        let scale: Double
        let pixels: [Lab]
    }

    /// Upright thumbnail of the source, also used for the "before" preview.
    static func readImage(_ url: URL, maxPixel: Int) -> (image: CGImage, width: Double, height: Double)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any]
        var w = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? Double(image.width)
        var h = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? Double(image.height)
        if let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation >= 5 { swap(&w, &h) }
        return (image, w, h)
    }

    private static func load(_ url: URL, options: VectorizerOptions) throws -> Bitmap {
        let target = 900 + 1100 * options.detail
        guard let (image, originalWidth, originalHeight) = readImage(url, maxPixel: Int(target)) else { throw VectorizerError.unreadable }
        // Small images are enlarged: their soft edges then give sub-pixel borders.
        let scale = min(3, max(1, target / Double(max(image.width, image.height))))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        let iw = image.width, ih = image.height
        var bytes = [UInt8](repeating: 0, count: iw * ih * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: iw, height: ih, bitsPerComponent: 8, bytesPerRow: iw * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: iw, height: ih))
            return true
        }
        guard drawn else { throw VectorizerError.unreadable }

        let source = bytes
        let linear = (0..<256).map { i -> Float in
            let v = Float(i) / 255
            return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
        }
        var pixels = [Lab](repeating: .zero, count: iw * ih)
        pixels.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            parallel(ih) { rows in
                for i in rows.lowerBound * iw ..< rows.upperBound * iw {
                    let alpha = Int(source[i * 4 + 3])
                    guard alpha > 0 else { continue }
                    func channel(_ c: Int) -> Float { linear[min(255, (Int(source[i * 4 + c]) * 255 + alpha / 2) / alpha)] }
                    out[i] = lab(channel(0), channel(1), channel(2))
                    out[i].w = Float(alpha) / 255
                }
            }
        }
        // Cleaned before being enlarged: afterwards every soft edge would turn into a band of its own.
        for _ in 0..<(options.style == .photo ? 2 : 1) {
            try Task.checkCancellation()
            pixels = smooth(pixels, iw, ih, range: options.style == .photo ? 0.07 : 0.045)
        }
        pixels = resample(pixels, iw, ih, w, h)
        return Bitmap(width: w, height: h, originalWidth: originalWidth, originalHeight: originalHeight, scale: scale, pixels: pixels)
    }

    /// Enlarges the image and makes the opacity all or nothing.
    private static func resample(_ input: [Lab], _ iw: Int, _ ih: Int, _ w: Int, _ h: Int) -> [Lab] {
        let columns = resampling(from: iw, to: w), lines = resampling(from: ih, to: h)
        var wide = [Lab](repeating: .zero, count: w * ih)
        wide.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            parallel(ih) { rows in
                for y in rows {
                    func pixel(_ x: Int) -> Lab { let p = input[y * iw + x]; return Lab(p.x * p.w, p.y * p.w, p.z * p.w, p.w) }
                    for x in 0..<w {
                        let c = columns[x]
                        let first = pixel(c.index.x) * c.weight.x + pixel(c.index.y) * c.weight.y
                        out[y * w + x] = first + pixel(c.index.z) * c.weight.z + pixel(c.index.w) * c.weight.w
                    }
                }
            }
        }
        let middle = wide
        var output = [Lab](repeating: .zero, count: w * h)
        output.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            parallel(h) { rows in
                for y in rows {
                    let c = lines[y]
                    for x in 0..<w {
                        let first = middle[c.index.x * w + x] * c.weight.x + middle[c.index.y * w + x] * c.weight.y
                        var p = first + middle[c.index.z * w + x] * c.weight.z + middle[c.index.w * w + x] * c.weight.w
                        guard p.w >= 0.5 else { continue }
                        p /= p.w
                        p.w = 1
                        out[y * w + x] = p
                    }
                }
            }
        }
        return output
    }

    /// Cubic (Mitchell) weights: enlarging this way turns soft edges into smooth sub-pixel borders.
    private static func resampling(from source: Int, to target: Int) -> [(index: SIMD4<Int>, weight: SIMD4<Float>)] {
        (0..<target).map { i in
            guard source != target else { return (SIMD4(repeating: i), SIMD4(1, 0, 0, 0)) }
            let position = (Float(i) + 0.5) * Float(source) / Float(target) - 0.5
            let base = Int(position.rounded(.down))
            var index = SIMD4<Int>.zero, weight = SIMD4<Float>.zero
            for k in 0..<4 {
                index[k] = max(0, min(source - 1, base + k - 1))
                let x = abs(position - Float(base + k - 1))
                weight[k] = x < 1 ? (7 * x * x * x - 12 * x * x + 16.0 / 3) / 6
                    : (x < 2 ? (-7.0 / 3 * x * x * x + 12 * x * x - 20 * x + 32.0 / 3) / 6 : 0)
            }
            return (index, weight / weight.sum())
        }
    }

    private static func lab(_ r: Float, _ g: Float, _ b: Float) -> Lab {
        let l = cbrtf(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrtf(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrtf(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return Lab(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                   1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                   0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s, 1)
    }

    private static func sRGB(_ c: Lab) -> (UInt8, UInt8, UInt8) {
        let l = powf(c.x + 0.3963377774 * c.y + 0.2158037573 * c.z, 3)
        let m = powf(c.x - 0.1055613458 * c.y - 0.0638541728 * c.z, 3)
        let s = powf(c.x - 0.0894841775 * c.y - 1.2914855480 * c.z, 3)
        func encode(_ v: Float) -> UInt8 {
            let x = max(0, min(1, v))
            let e = (x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055) * 255
            return UInt8(max(0, min(255, e.rounded())))
        }
        let rgb = (encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                   encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                   encode(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
        // Compression noise turns pure white and black into almost-white and almost-black.
        if min(rgb.0, rgb.1, rgb.2) >= 250 { return (255, 255, 255) }
        if max(rgb.0, rgb.1, rgb.2) <= 5 { return (0, 0, 0) }
        return rgb
    }

    @inline(__always) static func distance2(_ a: Lab, _ b: Lab) -> Float {
        let d = a - b
        return d.x * d.x + d.y * d.y + d.z * d.z
    }

    // MARK: - Smoothing and colours

    /// Bilateral filter: removes noise and compression artefacts without blurring the edges.
    private static func smooth(_ input: [Lab], _ w: Int, _ h: Int, range: Float) -> [Lab] {
        var output = input
        let k = 1 / (2 * range * range)
        output.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            input.withUnsafeBufferPointer { source in
                nonisolated(unsafe) let src = source
                parallel(h) { rows in
                    for y in rows {
                        for x in 0..<w {
                            let center = src[y * w + x]
                            guard center.w > 0 else { continue }
                            var sum = Lab.zero, total: Float = 0
                            for yy in max(0, y - 2)...min(h - 1, y + 2) {
                                for xx in max(0, x - 2)...min(w - 1, x + 2) {
                                    let p = src[yy * w + xx]
                                    guard p.w > 0 else { continue }
                                    let t = distance2(p, center) * k
                                    let weight = 1 / (1 + t * t * 4) / Float(2 + (xx - x) * (xx - x) + (yy - y) * (yy - y))
                                    sum += p * weight
                                    total += weight
                                }
                            }
                            var value = sum / total
                            value.w = center.w
                            out[y * w + x] = value
                        }
                    }
                }
            }
        }
        return output
    }

    /// Otsu threshold on lightness. Label 0 is black, 1 is white, -1 is transparent.
    private static func threshold(_ pixels: [Lab], offset: Float) -> ([Int16], [Lab]) {
        var histogram = [Double](repeating: 0, count: 256)
        for p in pixels where p.w > 0 { histogram[max(0, min(255, Int(p.x * 255)))] += 1 }
        let total = histogram.reduce(0, +), sum = histogram.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element }
        var best = -1.0, first = 127, last = 127, weight = 0.0, partial = 0.0
        for i in 0..<255 {
            weight += histogram[i]; partial += Double(i) * histogram[i]
            guard weight > 0, total - weight > 0 else { continue }
            let difference = partial / weight - (sum - partial) / (total - weight)
            let score = weight * (total - weight) * difference * difference
            if score > best * (1 + 1e-9) { best = score; first = i; last = i } else if score >= best * (1 - 1e-9) { last = i }
        }
        let limit = (Float(first + last) / 2 + 1) / 255 + offset
        let labels = pixels.map { $0.w == 0 ? Int16(-1) : ($0.x < limit ? 0 : 1) }
        return (labels, [Lab(0, 0, 0, 1), Lab(1, 0, 0, 1)])
    }

    private static func quantize(_ pixels: [Lab], _ w: Int, _ h: Int, scale: Double, options: VectorizerOptions) -> ([Int16], [Lab]) {
        // How much each pixel differs from its neighbours: soft edges must not become colours of their own.
        var differences = [Float](repeating: 0, count: w * h)
        differences.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            parallel(h) { rows in
                for y in rows {
                    for x in 0..<w {
                        let i = y * w + x, p = pixels[i]
                        guard p.w > 0 else { continue }
                        var most: Float = 0
                        if x > 0, pixels[i - 1].w > 0 { most = max(most, distance2(p, pixels[i - 1])) }
                        if x < w - 1, pixels[i + 1].w > 0 { most = max(most, distance2(p, pixels[i + 1])) }
                        if y > 0, pixels[i - w].w > 0 { most = max(most, distance2(p, pixels[i - w])) }
                        if y < h - 1, pixels[i + w].w > 0 { most = max(most, distance2(p, pixels[i + w])) }
                        out[i] = most
                    }
                }
            }
        }

        let gradient = differences
        var palette = makePalette(pixels, gradient, options: options)
        var nearest = assign(pixels, palette, h)
        if options.style != .photo {
            let kept = withoutBlends(palette, nearest, w, h, reach: Int((scale * 2).rounded(.up)))
            if kept.count < palette.count {
                palette = kept
                nearest = assign(pixels, palette, h)
            }
        }
        // A pixel on a soft edge is a blend of the two areas beside it: give it to the closer one,
        // not to a third colour that happens to look like the blend.
        let base = nearest, colors = palette
        let pure: Float = 0.04 * 0.04, reach = max(3, Int((scale * 1.7).rounded(.up)))
        var labels = nearest
        labels.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            parallel(h) { rows in
                var around: [Int16] = []
                for y in rows {
                    for x in 0..<w {
                        let i = y * w + x, p = pixels[i]
                        guard base[i] >= 0, gradient[i] > 1e-6, distance2(p, colors[Int(base[i])]) > pure else { continue }
                        around.removeAll(keepingCapacity: true)
                        for yy in max(0, y - reach)...min(h - 1, y + reach) {
                            for xx in max(0, x - reach)...min(w - 1, x + reach) {
                                let j = yy * w + xx, other = base[j]
                                if other >= 0, !around.contains(other), distance2(pixels[j], colors[Int(other)]) <= pure { around.append(other) }
                            }
                        }
                        guard around.count > 1 else { continue }
                        var best: Float = 0.09 * 0.09
                        for (n, first) in around.enumerated() {
                            for second in around[(n + 1)...] {
                                let a = colors[Int(first)], d = colors[Int(second)] - a, q = p - a
                                let length = d.x * d.x + d.y * d.y + d.z * d.z
                                let t = max(0, min(1, (q.x * d.x + q.y * d.y + q.z * d.z) / length))
                                let off = distance2(q, d * t)
                                if off < best { best = off; out[i] = t < 0.5 ? first : second }
                            }
                        }
                    }
                }
            }
        }
        return (labels, palette)
    }

    private static func assign(_ pixels: [Lab], _ palette: [Lab], _ h: Int) -> [Int16] {
        let w = pixels.count / max(1, h)
        var nearest = [Int16](repeating: -1, count: pixels.count)
        nearest.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            parallel(h) { rows in
                for i in rows.lowerBound * w ..< rows.upperBound * w where pixels[i].w > 0 {
                    var best = Float.infinity, label = 0
                    for c in palette.indices {
                        let d = distance2(pixels[i], palette[c])
                        if d < best { best = d; label = c }
                    }
                    out[i] = Int16(label)
                }
            }
        }
        return nearest
    }

    /// Drops the colours that only exist as a thin soft edge between two others. A thin line of its own
    /// colour is kept, because it has the same colour on both sides.
    private static func withoutBlends(_ palette: [Lab], _ labels: [Int16], _ w: Int, _ h: Int, reach: Int) -> [Lab] {
        let n = palette.count
        guard n > 2 else { return palette }
        var between = [Bool](repeating: false, count: n * n * n)
        for c in 0..<n {
            for a in 0..<n where a != c {
                for b in 0..<n where b != c && b != a {
                    let d = palette[b] - palette[a], q = palette[c] - palette[a]
                    let t = (q.x * d.x + q.y * d.y + q.z * d.z) / max(1e-9, distance2(palette[a], palette[b]))
                    between[(c * n + a) * n + b] = t > 0.03 && t < 0.97 && distance2(q, d * t) < 0.08 * 0.08
                }
            }
        }
        var total = [Int](repeating: 0, count: n), blended = total
        let steps = [(1, 0), (1, 1), (0, 1), (-1, 1)]
        for y in 0..<h {
            for x in 0..<w where labels[y * w + x] >= 0 {
                let c = Int(labels[y * w + x])
                total[c] += 1
                search: for (dx, dy) in steps {
                    // First different colour on each side, along one direction.
                    func first(_ sign: Int) -> Int? {
                        for k in 1...reach {
                            let xx = x + dx * k * sign, yy = y + dy * k * sign
                            guard xx >= 0, yy >= 0, xx < w, yy < h else { return nil }
                            let other = Int(labels[yy * w + xx])
                            if other >= 0, other != c { return other }
                        }
                        return nil
                    }
                    guard let a = first(1), let b = first(-1), a != b, between[(c * n + a) * n + b] else { continue }
                    blended[c] += 1
                    break search
                }
            }
        }
        let kept = palette.indices.filter { total[$0] > 0 && Double(blended[$0]) < Double(total[$0]) * 0.45 }
        return kept.count > 1 ? kept.map { palette[$0] } : palette
    }

    /// Weighted k-means over a colour histogram. Deterministic: the same image always gives the same result.
    private static func makePalette(_ pixels: [Lab], _ gradient: [Float], options: VectorizerOptions) -> [Lab] {
        var sums = [Lab](repeating: .zero, count: 32768), weights = [Float](repeating: 0, count: 32768)
        for i in pixels.indices where pixels[i].w > 0 {
            let p = pixels[i]
            func bin(_ v: Float) -> Int { max(0, min(31, Int(v * 32))) }
            let key = bin(p.x) << 10 | bin((p.y + 0.4) / 0.8) << 5 | bin((p.z + 0.4) / 0.8)
            let weight = 1 / (1 + gradient[i] / (0.015 * 0.015))
            sums[key] += p * weight
            weights[key] += weight
        }
        let bins = weights.indices.filter { weights[$0] > 0 }
        guard !bins.isEmpty else { return [] }
        let colors = bins.map { sums[$0] / weights[$0] }
        // The square root lets small but distinctive areas get a colour.
        let importance = bins.map { weights[$0].squareRoot() }

        var palette = [colors[importance.indices.max { importance[$0] < importance[$1] }!]]
        var gap = colors.map { distance2($0, palette[0]) }
        while palette.count < max(2, options.colors) {
            let next = gap.indices.max { gap[$0] * importance[$0] < gap[$1] * importance[$1] }!
            guard gap[next] > 1e-5 else { break }
            palette.append(colors[next])
            for i in gap.indices { gap[i] = min(gap[i], distance2(colors[i], colors[next])) }
        }
        var counts = [Float](repeating: 0, count: palette.count)
        for _ in 0..<14 {
            var total = [Lab](repeating: .zero, count: palette.count)
            counts = [Float](repeating: 0, count: palette.count)
            for i in colors.indices {
                var best = Float.infinity, label = 0
                for c in palette.indices {
                    let d = distance2(colors[i], palette[c])
                    if d < best { best = d; label = c }
                }
                total[label] += colors[i] * weights[bins[i]]
                counts[label] += weights[bins[i]]
            }
            for c in palette.indices where counts[c] > 0 { palette[c] = total[c] / counts[c] }
        }
        // Shades that look the same become one.
        let limit: Float = options.style == .logo ? 0.05 : (options.style == .illustration ? 0.03 : 0.015)
        var merged: [(color: Lab, weight: Float)] = zip(palette, counts).filter { $0.1 > 0 }.map { ($0.0, $0.1) }
        while merged.count > 1 {
            var best = limit * limit, pair: (Int, Int)?
            for a in 0..<merged.count {
                for b in (a + 1)..<max(a + 1, merged.count) {
                    let d = distance2(merged[a].color, merged[b].color)
                    if d < best { best = d; pair = (a, b) }
                }
            }
            guard let (a, b) = pair else { break }
            let weight = merged[a].weight + merged[b].weight
            merged[a] = ((merged[a].color * merged[a].weight + merged[b].color * merged[b].weight) / weight, weight)
            merged.remove(at: b)
        }
        return merged.map { Lab($0.color.x, $0.color.y, $0.color.z, 1) }
    }

    // MARK: - Assembly

    /// Joins the shared borders into closed shapes, one per area, grouped by colour.
    private static func assemble(_ regions: Regions, _ chains: [BorderTracer.Chain], _ fitted: [[CurveFitter.Piece]], _ palette: [Lab],
                                 _ convert: (SIMD2<Double>) -> CGPoint) -> [VectorDrawing.Layer] {
        // Every border belongs to the area on its right as it is, and to the one on its left reversed.
        var borders = [[(chain: Int, forward: Bool)]](repeating: [], count: regions.colors.count)
        for (i, chain) in chains.enumerated() {
            if chain.right >= 0 { borders[chain.right].append((i, true)) }
            if chain.left >= 0 { borders[chain.left].append((i, false)) }
        }
        var shapes = [[(area: Int, path: [VectorDrawing.Segment])]](repeating: [], count: palette.count)
        for region in regions.colors.indices where regions.colors[region] >= 0 {
            var path: [VectorDrawing.Segment] = []
            var outgoing: [Int: [(chain: Int, forward: Bool)]] = [:]
            func append(_ item: (chain: Int, forward: Bool)) {
                for piece in item.forward ? fitted[item.chain] : fitted[item.chain].reversed() {
                    if let c = piece.controls {
                        path.append(item.forward ? .curve(convert(c.0), convert(c.1), convert(piece.end)) : .curve(convert(c.1), convert(c.0), convert(piece.start)))
                    } else {
                        path.append(.line(convert(item.forward ? piece.end : piece.start)))
                    }
                }
            }
            func startPoint(_ item: (chain: Int, forward: Bool)) -> SIMD2<Double> {
                item.forward ? fitted[item.chain].first!.start : fitted[item.chain].last!.end
            }
            for item in borders[region] {
                let chain = chains[item.chain]
                if chain.closed {
                    path.append(.move(convert(startPoint(item))))
                    append(item)
                    path.append(.close)
                } else {
                    outgoing[item.forward ? chain.startNode : chain.endNode, default: []].append(item)
                }
            }
            for first in borders[region] where !chains[first.chain].closed {
                let start = first.forward ? chains[first.chain].startNode : chains[first.chain].endNode
                while var item = outgoing[start]?.popLast() {
                    path.append(.move(convert(startPoint(item))))
                    while true {
                        append(item)
                        let end = item.forward ? chains[item.chain].endNode : chains[item.chain].startNode
                        if end == start { break }
                        guard let next = outgoing[end]?.popLast() else { break }
                        item = next
                    }
                    path.append(.close)
                }
            }
            if !path.isEmpty { shapes[regions.colors[region]].append((regions.areas[region], path)) }
        }
        return shapes.indices.filter { !shapes[$0].isEmpty }
            .sorted { shapes[$0].reduce(0) { $0 + $1.area } > shapes[$1].reduce(0) { $0 + $1.area } }
            .map { index in
                let rgb = sRGB(palette[index])
                return VectorDrawing.Layer(red: rgb.0, green: rgb.1, blue: rgb.2, shapes: shapes[index].sorted { $0.area > $1.area }.map(\.path))
            }
    }
}

// MARK: - Regions

/// Connected areas of one colour, after the specks have been absorbed.
struct Regions: Sendable {
    let width: Int, height: Int
    private(set) var ids: [Int32]      // region of every pixel
    private(set) var colors: [Int]     // palette index of every region, -1 when transparent
    private(set) var areas: [Int]

    init(labels: inout [Int16], width: Int, height: Int, palette: [Vectorizer.Lab], minArea: Double) {
        self.width = width
        self.height = height
        (ids, colors, areas) = Self.components(labels, width, height)
        for _ in 0..<6 {
            guard Self.absorb(ids, &colors, areas, width, height, palette, minArea) else { break }
            for i in labels.indices { labels[i] = Int16(colors[Int(ids[i])]) }
            (ids, colors, areas) = Self.components(labels, width, height)
            if Task.isCancelled { break }
        }
    }

    private static func components(_ labels: [Int16], _ w: Int, _ h: Int) -> ([Int32], [Int], [Int]) {
        var ids = [Int32](repeating: -1, count: labels.count), colors: [Int] = [], areas: [Int] = [], stack: [Int] = []
        for seed in labels.indices where ids[seed] < 0 {
            let id = Int32(colors.count), label = labels[seed]
            var area = 0
            ids[seed] = id
            stack.append(seed)
            while let i = stack.popLast() {
                area += 1
                let x = i % w
                if x > 0, ids[i - 1] < 0, labels[i - 1] == label { ids[i - 1] = id; stack.append(i - 1) }
                if x < w - 1, ids[i + 1] < 0, labels[i + 1] == label { ids[i + 1] = id; stack.append(i + 1) }
                if i >= w, ids[i - w] < 0, labels[i - w] == label { ids[i - w] = id; stack.append(i - w) }
                if i < w * (h - 1), ids[i + w] < 0, labels[i + w] == label { ids[i + w] = id; stack.append(i + w) }
            }
            colors.append(Int(label))
            areas.append(area)
        }
        return (ids, colors, areas)
    }

    /// Recolours the small regions like their best neighbour. Returns false when there is nothing left to do.
    private static func absorb(_ ids: [Int32], _ colors: inout [Int], _ areas: [Int], _ w: Int, _ h: Int,
                               _ palette: [Vectorizer.Lab], _ minArea: Double) -> Bool {
        var borders: [Int: [Int: Int]] = [:]
        func touch(_ a: Int, _ b: Int) {
            if Double(areas[a]) < minArea { borders[a, default: [:]][b, default: 0] += 1 }
            if Double(areas[b]) < minArea { borders[b, default: [:]][a, default: 0] += 1 }
        }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if x < w - 1, ids[i] != ids[i + 1] { touch(Int(ids[i]), Int(ids[i + 1])) }
                if y < h - 1, ids[i] != ids[i + w] { touch(Int(ids[i]), Int(ids[i + w])) }
            }
        }
        func contrast(_ a: Int, _ b: Int) -> Float {
            guard colors[a] >= 0, colors[b] >= 0 else { return 0.3 }
            return Vectorizer.distance2(palette[colors[a]], palette[colors[b]]).squareRoot()
        }
        var changed = false
        for region in borders.keys.sorted(by: { (areas[$0], $0) < (areas[$1], $1) }) {
            let candidates = borders[region]!.filter { areas[$0.key] >= areas[region] && colors[$0.key] != colors[region] }
            func score(_ item: (key: Int, value: Int)) -> Float { Float(item.value) / (0.05 + contrast(region, item.key)) }
            guard let best = candidates.max(by: { (score($0), $1.key) < (score($1), $0.key) }) else { continue }
            if contrast(region, best.key) > 0.22, Double(areas[region]) > minArea / 4 { continue }
            colors[region] = colors[best.key]
            changed = true
        }
        return changed
    }

    /// Makes the main colour along the image border transparent wherever it reaches the border.
    mutating func removeBackground(allOf color: Int? = nil) {
        if let color {
            for i in colors.indices where colors[i] == color { colors[i] = -1 }
            return
        }
        var count: [Int: Int] = [:], touching = Set<Int>()
        func visit(_ i: Int) {
            let id = Int(ids[i])
            touching.insert(id)
            count[colors[id], default: 0] += 1
        }
        for x in 0..<width { visit(x); visit((height - 1) * width + x) }
        for y in 0..<height { visit(y * width); visit(y * width + width - 1) }
        guard let main = count.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key, main >= 0 else { return }
        for id in touching where colors[id] == main { colors[id] = -1 }
    }
}

// MARK: - Borders

/// Walks the lines between pixels of different regions. Each border is found once, from junction to junction.
enum BorderTracer {
    struct Chain: Sendable {
        var points: [SIMD2<Double>]   // corners of pixels, one step apart
        let closed: Bool
        let left: Int, right: Int     // regions beside it, -1 outside the image
        let startNode: Int, endNode: Int
    }

    static func trace(_ regions: Regions) -> [Chain] {
        let w = regions.width, h = regions.height, stride = w + 1
        let ids = regions.ids
        func region(_ x: Int, _ y: Int) -> Int { x < 0 || y < 0 || x >= w || y >= h ? -1 : Int(ids[y * w + x]) }
        // Bits: 0 right, 1 down, 2 left, 3 up.
        var edges = [UInt8](repeating: 0, count: stride * (h + 1)), node = [Bool](repeating: false, count: stride * (h + 1))
        for y in 0...h {
            for x in 0...w {
                let a = region(x - 1, y - 1), b = region(x, y - 1), c = region(x - 1, y), d = region(x, y)
                let mask: UInt8 = (b != d ? 1 : 0) | (c != d ? 2 : 0) | (a != c ? 4 : 0) | (a != b ? 8 : 0)
                let v = y * stride + x
                edges[v] = mask
                node[v] = mask.nonzeroBitCount > 2 || ((x == 0 || x == w) && (y == 0 || y == h))
            }
        }
        let dx = [1, 0, -1, 0], dy = [0, 1, 0, -1]
        var chains: [Chain] = []

        func walk(from start: Int, direction first: Int, closed: Bool) {
            var x = start % stride, y = start / stride, direction = first, v = start
            let sides: (left: Int, right: Int)
            switch first {
            case 0: sides = (region(x, y - 1), region(x, y))
            case 1: sides = (region(x, y), region(x - 1, y))
            case 2: sides = (region(x - 1, y), region(x - 1, y - 1))
            default: sides = (region(x - 1, y - 1), region(x, y - 1))
            }
            var points = [SIMD2(Double(x), Double(y))]
            while true {
                edges[v] &= ~(UInt8(1) << UInt8(direction))
                x += dx[direction]; y += dy[direction]
                v = y * stride + x
                edges[v] &= ~(UInt8(1) << UInt8((direction + 2) % 4))
                points.append(SIMD2(Double(x), Double(y)))
                if v == start || node[v] { break }
                direction = edges[v].trailingZeroBitCount
            }
            chains.append(Chain(points: points, closed: closed, left: sides.left, right: sides.right, startNode: start, endNode: v))
        }
        for v in node.indices where node[v] {
            for direction in 0..<4 where edges[v] & (1 << UInt8(direction)) != 0 { walk(from: v, direction: direction, closed: false) }
        }
        for v in edges.indices where edges[v] != 0 { walk(from: v, direction: edges[v].trailingZeroBitCount, closed: true) }
        return chains
    }
}

// MARK: - Curves

/// Turns a pixel staircase into lines and cubic Béziers (least squares, after Schneider's method).
struct CurveFitter: Sendable {
    typealias Point = SIMD2<Double>

    struct Piece: Sendable {
        let start: Point, end: Point
        let controls: (Point, Point)?   // nil for a straight line
    }

    let tolerance: Double
    let cornerAngle: Double
    let passes: Int
    let reach: Int       // steps looked at on each side of a corner
    let slack: Double    // how much straight sides may wobble, more when the image was enlarged

    init(smoothness: Double, scale: Double) {
        slack = 1 + (scale - 1) * 0.35
        tolerance = (0.45 + smoothness * 0.8) * (1 + (scale - 1) * 0.15)
        cornerAngle = (38 + smoothness * 35) * .pi / 180
        reach = Int((5 + (scale - 1) * 2).rounded())
        // The enlarged staircase has longer steps.
        passes = Int(((1 + smoothness * 6) * scale * scale.squareRoot()).rounded())
    }

    func fit(_ chain: BorderTracer.Chain) -> [Piece] {
        var points = chain.points
        if chain.closed {
            points.removeLast()
            let corners = self.corners(points, closed: true)
            if corners.isEmpty { return fitLoop(points) }
            // Start from a corner, then treat it as an open border.
            points = Array(points[corners[0]...] + points[..<corners[0]]) + [points[corners[0]]]
            let offset = corners[0]
            return fitOpen(points, breaks: corners.dropFirst().map { $0 - offset }, movableEnds: true)
        }
        return fitOpen(points, breaks: corners(points, closed: false))
    }

    private func fitOpen(_ points: [Point], breaks: [Int], movableEnds: Bool = false) -> [Piece] {
        let stops = [0] + breaks + [points.count - 1], count = stops.count - 1
        let lines = (0..<count).map { straightLine(points, stops[$0], stops[$0 + 1]) }
        // Soft edges round the corners off: where two straight sides meet, the corner is their intersection.
        func sharpen(_ point: Point, _ before: Line?, _ after: Line?) -> Point {
            var best = point
            if let a = before, let b = after {
                let cross = a.direction.x * b.direction.y - a.direction.y * b.direction.x
                guard abs(cross) > 0.15 else { return point }
                let d = b.origin - a.origin
                best = a.origin + a.direction * ((d.x * b.direction.y - d.y * b.direction.x) / cross)
            } else if let line = before ?? after {
                best = line.origin + line.direction * dot(point - line.origin, line.direction)
            }
            return simdLength(best - point) < 4 * slack ? best : point
        }
        var ends = stops.map { points[$0] }
        for i in 1..<max(1, count) { ends[i] = sharpen(ends[i], lines[i - 1], lines[i]) }
        if movableEnds {
            ends[0] = sharpen(ends[0], lines[count - 1], lines[0])
            ends[count] = ends[0]
        }
        var result: [Piece] = []
        for i in 0..<count where stops[i + 1] > stops[i] {
            if lines[i] != nil {
                result.append(Piece(start: ends[i], end: ends[i + 1], controls: nil))
                continue
            }
            // Midpoints of the steps already follow the real edge much better than the corners of the pixels.
            var line = [ends[i]]
            for j in stops[i]..<stops[i + 1] { line.append((points[j] + points[j + 1]) / 2) }
            line.append(ends[i + 1])
            relax(&line, closed: false)
            if isStraight(line) {
                result.append(Piece(start: ends[i], end: ends[i + 1], controls: nil))
            } else {
                let last = line.count - 1
                fitCubic(line, 0, last, tangent(line, 0, 1), tangent(line, last, -1), depth: 0, &result)
            }
        }
        return result
    }

    private struct Line { let origin: Point, direction: Point }

    /// Best line through a side, ignoring its rounded ends; nil when the side is curved.
    private func straightLine(_ points: [Point], _ start: Int, _ end: Int) -> Line? {
        let count = end - start, skip = min(Int(6 * slack), count / 4)
        guard count >= 8 else { return nil }
        let middle = (start + skip..<end - skip).map { (points[$0] + points[$0 + 1]) / 2 }
        let center = middle.reduce(Point.zero, +) / Double(middle.count)
        var xx = 0.0, xy = 0.0, yy = 0.0
        for p in middle { let d = p - center; xx += d.x * d.x; xy += d.x * d.y; yy += d.y * d.y }
        let angle = atan2(2 * xy, xx - yy) / 2, direction = Point(cos(angle), sin(angle))
        func distance(_ p: Point) -> Double { abs((p.x - center.x) * direction.y - (p.y - center.y) * direction.x) }
        guard middle.allSatisfy({ distance($0) < 0.85 * slack }), distance(points[start]) < 3 * slack, distance(points[end]) < 3 * slack else { return nil }
        // A shallow arc stays on one side in the middle and on the other at the ends.
        let third = middle.count / 3
        func side(_ part: ArraySlice<Point>) -> Double { part.reduce(0) { $0 + ($1.x - center.x) * direction.y - ($1.y - center.y) * direction.x } / Double(max(1, part.count)) }
        let bend = side(middle[third..<(middle.count - third)]) - (side(middle[..<third]) + side(middle[(middle.count - third)...])) / 2
        return abs(bend) < 0.3 * slack ? Line(origin: center, direction: direction) : nil
    }

    private func fitLoop(_ corners: [Point]) -> [Piece] {
        var line = corners.indices.map { (corners[$0] + corners[($0 + 1) % corners.count]) / 2 }
        relax(&line, closed: true)
        let direction = normalize(line[1] - line[line.count - 1])
        line.append(line[0])
        var result: [Piece] = []
        // Two halves: a loop has no chord to start from.
        let middle = line.count / 2
        let turn = normalize(line[middle + 1] - line[middle - 1])
        fitCubic(line, 0, middle, direction, -turn, depth: 0, &result)
        fitCubic(line, middle, line.count - 1, turn, -direction, depth: 0, &result)
        return result
    }

    // MARK: Corners

    private func corners(_ points: [Point], closed: Bool) -> [Int] {
        let n = points.count, reach = min(self.reach, points.count / 4)
        guard n >= 8 else { return [] }
        var soft = points
        for _ in 0..<3 { relaxOnce(&soft, closed: closed) }
        func index(_ i: Int) -> Int { closed ? (i % n + n) % n : max(0, min(n - 1, i)) }
        var turns = [Double](repeating: 0, count: n)
        for i in 0..<n where closed || (i >= 2 && i <= n - 3) {
            let a = soft[i] - soft[index(i - reach)], b = soft[index(i + reach)] - soft[i]
            turns[i] = abs(atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y))
        }
        var found: [Int] = []
        for i in 0..<n where turns[i] > cornerAngle {
            let isPeak = (1...reach).allSatisfy { k in
                let before = index(i - k), after = index(i + k)
                return (before == i || turns[before] < turns[i]) && (after == i || turns[after] <= turns[i])
            }
            guard isPeak else { continue }
            // The true corner is the pixel corner that sticks out the most.
            let a = soft[index(i - reach)], chord = normalize(soft[index(i + reach)] - a)
            func height(_ j: Int) -> Double { let d = points[j] - a; return abs(d.x * chord.y - d.y * chord.x) }
            let best = [0, -1, 1, -2, 2].map { index(i + $0) }.max { height($0) < height($1) }!
            if closed || (best > 0 && best < n - 1) { found.append(best) }
        }
        return Array(Set(found)).sorted()
    }

    // MARK: Smoothing

    private func relax(_ line: inout [Point], closed: Bool) { for _ in 0..<passes { relaxOnce(&line, closed: closed) } }

    private func relaxOnce(_ line: inout [Point], closed: Bool) {
        let n = line.count
        guard n > 2 else { return }
        let first = line[0]
        var previous = closed ? line[n - 1] : line[0]
        for i in (closed ? 0 : 1)..<(closed ? n : n - 1) {
            let current = line[i], next = i + 1 < n ? line[i + 1] : first
            line[i] = (previous + current * 2 + next) / 4
            previous = current
        }
    }

    private func isStraight(_ line: [Point]) -> Bool {
        let a = line[0], d = line[line.count - 1] - a, length = simdLength(d)
        guard length > 0 else { return false }
        return line.allSatisfy { abs(($0.x - a.x) * d.y - ($0.y - a.y) * d.x) / length < min(0.7, tolerance) }
    }

    // MARK: Least squares

    private func tangent(_ line: [Point], _ i: Int, _ step: Int) -> Point {
        let reach = min(5, line.count - 1)
        return normalize(line[i + step * reach] - line[i])
    }

    private func fitCubic(_ p: [Point], _ first: Int, _ last: Int, _ t1: Point, _ t2: Point, depth: Int, _ out: inout [Piece]) {
        let a = p[first], b = p[last]
        let chord = simdLength(b - a)
        if last - first < 3 {
            out.append(Piece(start: a, end: b, controls: (a + t1 * (chord / 3), b + t2 * (chord / 3))))
            return
        }
        var u = [0.0]
        u.reserveCapacity(last - first + 1)
        for i in (first + 1)...last { u.append(u[u.count - 1] + simdLength(p[i] - p[i - 1])) }
        let total = u[u.count - 1]
        for i in u.indices { u[i] /= total }

        var worst = (index: (first + last) / 2, error: Double.infinity)
        for round in 0..<5 {
            let (c1, c2) = controls(p, first, u, a, b, t1, t2, chord)
            worst = (first + 1, 0)
            for i in (first + 1)..<last {
                let d = bezier(a, c1, c2, b, u[i - first]) - p[i], error = d.x * d.x + d.y * d.y
                if error > worst.error { worst = (i, error) }
            }
            if worst.error < tolerance * tolerance {
                out.append(Piece(start: a, end: b, controls: (c1, c2)))
                return
            }
            if round == 4 || worst.error > tolerance * tolerance * 30 { break }
            for i in u.indices { u[i] = improve(a, c1, c2, b, p[first + i], u[i]) }
        }
        let split = max(first + 2, min(last - 2, worst.index))
        guard split > first, split < last, depth < 40 else {
            out.append(Piece(start: a, end: b, controls: nil))
            return
        }
        let reach = min(3, split - first, last - split)
        var middle = normalize(p[split - reach] - p[split + reach])
        if middle == .zero { middle = normalize(p[split - 1] - p[split]) }
        fitCubic(p, first, split, t1, middle, depth: depth + 1, &out)
        fitCubic(p, split, last, -middle, t2, depth: depth + 1, &out)
    }

    private func controls(_ p: [Point], _ first: Int, _ u: [Double], _ a: Point, _ b: Point, _ t1: Point, _ t2: Point, _ chord: Double) -> (Point, Point) {
        var c00 = 0.0, c01 = 0.0, c11 = 0.0, x0 = 0.0, x1 = 0.0
        for i in u.indices {
            let t = u[i], s = 1 - t
            let b0 = s * s * s, b1 = 3 * t * s * s, b2 = 3 * t * t * s, b3 = t * t * t
            let a1 = t1 * b1, a2 = t2 * b2
            c00 += dot(a1, a1); c01 += dot(a1, a2); c11 += dot(a2, a2)
            let rest = p[first + i] - (a * (b0 + b1) + b * (b2 + b3))
            x0 += dot(a1, rest); x1 += dot(a2, rest)
        }
        let determinant = c00 * c11 - c01 * c01
        var alpha1 = 0.0, alpha2 = 0.0
        if abs(determinant) > 1e-9 {
            alpha1 = (x0 * c11 - x1 * c01) / determinant
            alpha2 = (c00 * x1 - c01 * x0) / determinant
        }
        // Implausible handles would make loops and spikes.
        let length = u.count > 1 ? max(chord, 1e-6) : 1
        if alpha1 < length * 0.01 || alpha2 < length * 0.01 || alpha1 > length * 4 || alpha2 > length * 4 {
            alpha1 = length / 3
            alpha2 = length / 3
        }
        return (a + t1 * alpha1, b + t2 * alpha2)
    }

    private func bezier(_ a: Point, _ c1: Point, _ c2: Point, _ b: Point, _ t: Double) -> Point {
        let s = 1 - t
        let start = a * (s * s * s) + c1 * (3 * s * s * t)
        return start + c2 * (3 * s * t * t) + b * (t * t * t)
    }

    /// One Newton step towards the closest point on the curve.
    private func improve(_ a: Point, _ c1: Point, _ c2: Point, _ b: Point, _ p: Point, _ t: Double) -> Double {
        let s = 1 - t
        let d = bezier(a, c1, c2, b, t) - p
        let first = (c1 - a) * (3 * s * s) + (c2 - c1) * (6 * s * t) + (b - c2) * (3 * t * t)
        let bend1 = c2 - c1 * 2 + a, bend2 = b - c2 * 2 + c1
        let second = bend1 * (6 * s) + bend2 * (6 * t)
        let denominator = dot(first, first) + dot(d, second)
        guard abs(denominator) > 1e-12 else { return t }
        return max(0, min(1, t - dot(d, first) / denominator))
    }

    private func dot(_ a: Point, _ b: Point) -> Double { a.x * b.x + a.y * b.y }
    private func simdLength(_ a: Point) -> Double { (a.x * a.x + a.y * a.y).squareRoot() }
    private func normalize(_ a: Point) -> Point {
        let length = simdLength(a)
        return length > 0 ? a / length : .zero
    }
}
