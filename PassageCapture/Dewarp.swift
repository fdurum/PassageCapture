import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Flattens a curved or tilted book page, using the printed text lines as the guide.
///
/// Printed lines are straight and parallel on the paper. In a photo of a curved page they bend, and how
/// much they bend changes smoothly from line to line. So instead of looking for the page's outline (which
/// isn't in the photo when only part of the page was captured), this fits one smooth surface to the lines
/// that Vision found, and then straightens it.
///
/// The model, in a frame rotated so that the text runs left to right:
///
///     y = v + D(x, v)
///
/// Each printed line has its own height `v` on the flat page, and `D` is a low-order polynomial (cubic
/// across the line, quadratic down the page) that says how far the photo pushes the line up or down at
/// position `x`. Fitting it is a small linear least-squares problem, so it takes well under a millisecond
/// and needs no iterative optimiser, no camera model and no trained network.
///
/// Horizontally, the flat page is measured by arc length along each bent line, which undoes the squeeze
/// where the page tilts away from the camera.
///
/// Everything here is pure arithmetic, so it runs on any platform and is covered by unit tests.
/// `DewarpRenderer` (macOS/iOS only) turns a `DewarpMap` into a flattened image.
struct PageWarp {

    /// One printed line, as seen in the photo.
    struct Line {
        /// Points along the middle of the line, in reading order, in photo pixels (origin top-left).
        /// Word centres work well; the line's two end points are enough when word boxes aren't available.
        var points: [CGPoint]
        /// The line's text height in pixels.
        var height: CGFloat
    }

    // MARK: Fitted model

    /// Direction of the text in the photo, in radians (0 = left to right, positive = sloping down).
    let angle: Double
    /// Point the rotation is about.
    let pivot: CGPoint
    /// Polynomial coefficients, in pixels: `coefficients[k - 1][j]` multiplies x̂^k · v̂^j.
    let coefficients: [[Double]]
    /// Typical text height, in pixels.
    let textHeight: Double
    /// Each input line's flat height `v`, in the rotated frame (nil for lines that were rejected).
    let lineHeights: [Double?]
    /// Root-mean-square distance of the line samples from the fitted surface, in pixels.
    let rmsResidual: Double
    /// Extent of the text the surface was fitted to, in the rotated frame.
    let xRange: ClosedRange<Double>
    let vRange: ClosedRange<Double>

    /// Middle of the text along the lines, in the rotated frame. The flat page's `u` is measured from here.
    let xCentre: Double
    private let vCentre: Double
    private let scale: Double

    // MARK: Fitting

    /// Fits the surface to the given lines. Returns nil when there isn't enough text to go on
    /// (fewer than three usable lines).
    static func fit(_ lines: [Line]) -> PageWarp? {
        let usable = lines.indices.filter { lines[$0].points.count >= 2 && lines[$0].height > 0 }
        guard usable.count >= 3 else { return nil }

        let heights = usable.map { Double(lines[$0].height) }
        let textHeight = median(heights)

        // 1. The text direction: a length-weighted median of each line's slope.
        var angles: [(angle: Double, weight: Double)] = []
        for i in usable {
            let p = lines[i].points, a = p.first!, b = p.last!
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
            let length = hypot(dx, dy)
            if length > textHeight { angles.append((atan2(dy, dx), length)) }
        }
        guard !angles.isEmpty else { return nil }
        let angle = weightedMedian(angles)

        // Points in the rotated frame. Lines that run in a different direction (a page number set
        // sideways, the other page of a badly crooked photo) are left out.
        let allPoints = usable.flatMap { lines[$0].points }
        let pivot = CGPoint(x: allPoints.map(\.x).reduce(0, +) / CGFloat(allPoints.count),
                            y: allPoints.map(\.y).reduce(0, +) / CGFloat(allPoints.count))
        let (c, s) = (cos(angle), sin(angle))
        func rotate(_ p: CGPoint) -> (x: Double, y: Double) {
            let dx = Double(p.x - pivot.x), dy = Double(p.y - pivot.y)
            return (c * dx + s * dy, -s * dx + c * dy)
        }

        struct Sample { var line: Int; var x: Double; var y: Double }
        var samples: [Sample] = []
        var lineIndex: [Int: Int] = [:]   // input index -> unknown index
        for i in usable {
            let pts = lines[i].points.map(rotate)
            let dx = pts.last!.x - pts.first!.x, dy = pts.last!.y - pts.first!.y
            if hypot(dx, dy) > textHeight, abs(atan2(dy, dx)) > .pi / 6 { continue }
            let k = lineIndex.count
            lineIndex[i] = k
            samples += pts.map { Sample(line: k, x: $0.x, y: $0.y) }
        }
        guard lineIndex.count >= 3 else { return nil }

        let xs = samples.map(\.x)
        let xCentre = median(xs)
        let vCentre = median(samples.map(\.y))
        let scale = max(1, (xs.max()! - xs.min()!) / 2)

        // Fewer lines can only support a simpler shape down the page.
        let degreeX = 3
        let degreeV = lineIndex.count >= 8 ? 2 : (lineIndex.count >= 4 ? 1 : 0)

        func solve(_ samples: [Sample], lineCount: Int) -> (v: [Double], coef: [[Double]])? {
            // Start with each line's mean height, then alternate: the basis depends on v, so re-solve
            // with the updated v until it settles. A few rounds is plenty.
            var sum = [Double](repeating: 0, count: lineCount), n = sum
            for s in samples { sum[s.line] += s.y; n[s.line] += 1 }
            var v = zip(sum, n).map { $0 / max($1, 1) }
            var coef = [[Double]](repeating: [Double](repeating: 0, count: degreeV + 1), count: degreeX)
            let terms = degreeX * (degreeV + 1)
            let unknowns = lineCount + terms
            for _ in 0..<12 {
                var ata = [Double](repeating: 0, count: unknowns * unknowns)
                var atb = [Double](repeating: 0, count: unknowns)
                var row = [Double](repeating: 0, count: terms)
                for s in samples {
                    let xh = (s.x - xCentre) / scale, vh = (v[s.line] - vCentre) / scale
                    var t = 0, xp = 1.0
                    for _ in 1...degreeX {
                        xp *= xh
                        var vp = 1.0
                        for _ in 0...degreeV { row[t] = xp * vp; vp *= vh; t += 1 }
                    }
                    // Columns: [line intercepts | polynomial terms]
                    let li = s.line
                    ata[li * unknowns + li] += 1
                    atb[li] += s.y
                    for a in 0..<terms {
                        let ia = lineCount + a
                        ata[li * unknowns + ia] += row[a]
                        ata[ia * unknowns + li] += row[a]
                        atb[ia] += row[a] * s.y
                        for b in 0..<terms { ata[ia * unknowns + lineCount + b] += row[a] * row[b] }
                    }
                }
                // A light ridge keeps the shape sensible where the text gives little evidence.
                let ridge = 1e-3 * Double(samples.count)
                for a in 0..<terms { ata[(lineCount + a) * unknowns + lineCount + a] += ridge }
                guard let x = solveLinear(ata, atb, n: unknowns) else { return nil }
                let newV = Array(x[0..<lineCount])
                var t = lineCount
                for k in 0..<degreeX { for j in 0...degreeV { coef[k][j] = x[t]; t += 1 } }
                let change = zip(newV, v).map { abs($0 - $1) }.max() ?? 0
                v = newV
                if change < 0.01 { break }
            }
            return (v, coef)
        }

        func residuals(_ samples: [Sample], _ v: [Double], _ coef: [[Double]]) -> [Double] {
            samples.map { s in
                s.y - v[s.line] - polynomial(coef, (s.x - xCentre) / scale, (v[s.line] - vCentre) / scale)
            }
        }

        guard var (v, coef) = solve(samples, lineCount: lineIndex.count) else { return nil }

        // 2. Drop outliers (a word box that swallowed its neighbour, a stray mark) and fit again.
        let r = residuals(samples, v, coef)
        let spread = 1.4826 * median(r.map(abs))
        let limit = max(3 * spread, 0.25 * textHeight)
        let kept = zip(samples, r).filter { abs($0.1) <= limit }.map(\.0)
        if kept.count < samples.count, Set(kept.map(\.line)).count == lineIndex.count,
           let refit = solve(kept, lineCount: lineIndex.count) {
            (v, coef) = refit
            samples = kept
        }
        let finalResiduals = residuals(samples, v, coef)
        let rms = sqrt(finalResiduals.map { $0 * $0 }.reduce(0, +) / Double(max(1, finalResiduals.count)))

        let normX = samples.map { ($0.x - xCentre) / scale }
        let normV = v.map { ($0 - vCentre) / scale }
        var lineHeights = [Double?](repeating: nil, count: lines.count)
        for (input, k) in lineIndex { lineHeights[input] = v[k] }

        return PageWarp(angle: angle, pivot: pivot, coefficients: coef, textHeight: textHeight,
                        lineHeights: lineHeights, rmsResidual: rms,
                        xRange: normX.min()!...normX.max()!, vRange: normV.min()!...normV.max()!,
                        xCentre: xCentre, vCentre: vCentre, scale: scale)
    }

    // MARK: Evaluating

    /// How far the photo pushes the line at flat height `v` up or down at `x` (rotated frame, pixels).
    /// Outside the text the surface carries on in a straight line, so it can't swing off wildly.
    func displacement(x: Double, v: Double) -> Double {
        let (xh, vh) = normalized(x, v)
        let xc = min(max(xh, xRange.lowerBound), xRange.upperBound)
        return Self.polynomial(coefficients, xc, vh) + Self.polynomialSlope(coefficients, xc, vh) * (xh - xc)
    }

    /// Slope dy/dx of the line at flat height `v`, at `x` (rotated frame).
    func slope(x: Double, v: Double) -> Double {
        let (xh, vh) = normalized(x, v)
        let xc = min(max(xh, xRange.lowerBound), xRange.upperBound)
        return Self.polynomialSlope(coefficients, xc, vh) / scale
    }

    private func normalized(_ x: Double, _ v: Double) -> (Double, Double) {
        let vh = min(max((v - vCentre) / scale, vRange.lowerBound), vRange.upperBound)
        return ((x - xCentre) / scale, vh)
    }

    /// The largest bend over the text area, in pixels: how far a line strays from a straight line
    /// through its middle. Tilt of the whole page doesn't count, because Vision copes with that already.
    var bend: Double {
        var worst = 0.0
        let steps = 12
        for j in 0...steps {
            let v = vCentre + scale * (vRange.lowerBound + (vRange.upperBound - vRange.lowerBound) * Double(j) / Double(steps))
            let x0 = xCentre + scale * xRange.lowerBound, x1 = xCentre + scale * xRange.upperBound
            let d0 = displacement(x: x0, v: v), d1 = displacement(x: x1, v: v)
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let d = displacement(x: x0 + (x1 - x0) * t, v: v)
                worst = max(worst, abs(d - (d0 + (d1 - d0) * t)))
            }
        }
        return worst
    }

    /// How much the line direction changes across the text, in radians (perspective makes lines at the
    /// top and bottom of a page tilt differently).
    var tiltSpread: Double {
        var lo = Double.infinity, hi = -Double.infinity
        for j in 0...8 {
            let v = vCentre + scale * (vRange.lowerBound + (vRange.upperBound - vRange.lowerBound) * Double(j) / 8)
            for i in 0...8 {
                let x = xCentre + scale * (xRange.lowerBound + (xRange.upperBound - xRange.lowerBound) * Double(i) / 8)
                let a = atan(slope(x: x, v: v))
                lo = min(lo, a); hi = max(hi, a)
            }
        }
        return hi - lo
    }

    /// Whether straightening the page is worth a second recognition pass: the lines bend by more than
    /// half a text height, or their direction varies by more than about 3°.
    var isWorthFlattening: Bool { bend > 0.5 * textHeight || tiltSpread > 0.05 }

    // MARK: Coordinates

    /// Photo pixel -> rotated frame.
    func rotated(_ p: CGPoint) -> (x: Double, y: Double) {
        let dx = Double(p.x - pivot.x), dy = Double(p.y - pivot.y)
        return (cos(angle) * dx + sin(angle) * dy, -sin(angle) * dx + cos(angle) * dy)
    }

    /// Rotated frame -> photo pixel.
    func photoPoint(x: Double, y: Double) -> CGPoint {
        CGPoint(x: pivot.x + CGFloat(cos(angle) * x - sin(angle) * y),
                y: pivot.y + CGFloat(sin(angle) * x + cos(angle) * y))
    }

    /// Arc length along the line at flat height `v`, from the middle of the text to `x`.
    func arcLength(to x: Double, v: Double) -> Double {
        let steps = max(8, Int(abs(x - xCentre) / 8))
        let h = (x - xCentre) / Double(steps)
        var total = 0.0
        for i in 0..<steps {   // midpoint rule; the curve is smooth
            let m = slope(x: xCentre + h * (Double(i) + 0.5), v: v)
            total += sqrt(1 + m * m) * h
        }
        return total
    }

    /// Flat page position of a photo pixel: `u` runs along the lines, `w` down the page.
    func flatPoint(_ p: CGPoint) -> CGPoint {
        let (x, y) = rotated(p)
        var v = y
        for _ in 0..<20 {   // y = v + D(x, v): D changes slowly with v, so this settles quickly
            let next = y - displacement(x: x, v: v)
            if abs(next - v) < 1e-4 { v = next; break }
            v = next
        }
        return CGPoint(x: xCentre + arcLength(to: x, v: v), y: v)
    }

    /// Photo pixel for a flat page position. Exact, but slow for whole images; `DewarpMap` tabulates it.
    func photoPoint(flat q: CGPoint) -> CGPoint {
        let u = Double(q.x) - xCentre, v = Double(q.y)
        // Find x whose arc length is u (arc length grows at least as fast as x, so bisect within ±|u|).
        var lo = xCentre - abs(u) - 1, hi = xCentre + abs(u) + 1
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if arcLength(to: mid, v: v) < u { lo = mid } else { hi = mid }
        }
        let x = (lo + hi) / 2
        return photoPoint(x: x, y: v + displacement(x: x, v: v))
    }

    // MARK: Maths helpers

    static func polynomial(_ c: [[Double]], _ x: Double, _ v: Double) -> Double {
        var total = 0.0, xp = 1.0
        for k in 0..<c.count {
            xp *= x
            var vp = 1.0
            for j in 0..<c[k].count { total += c[k][j] * xp * vp; vp *= v }
        }
        return total
    }

    /// d/dx of `polynomial`, still in normalised x.
    static func polynomialSlope(_ c: [[Double]], _ x: Double, _ v: Double) -> Double {
        var total = 0.0, xp = 1.0   // x^(k-1)
        for k in 0..<c.count {
            var vp = 1.0
            for j in 0..<c[k].count { total += Double(k + 1) * c[k][j] * xp * vp; vp *= v }
            xp *= x
        }
        return total
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func weightedMedian(_ items: [(angle: Double, weight: Double)]) -> Double {
        let s = items.sorted { $0.angle < $1.angle }
        let half = s.reduce(0) { $0 + $1.weight } / 2
        var acc = 0.0
        for item in s { acc += item.weight; if acc >= half { return item.angle } }
        return s.last!.angle
    }

    /// Gaussian elimination with partial pivoting. `a` is n×n, row-major.
    static func solveLinear(_ a: [Double], _ b: [Double], n: Int) -> [Double]? {
        var m = a, r = b
        for col in 0..<n {
            var pivot = col
            for row in col + 1..<n where abs(m[row * n + col]) > abs(m[pivot * n + col]) { pivot = row }
            guard abs(m[pivot * n + col]) > 1e-12 else { return nil }
            if pivot != col {
                for k in 0..<n { m.swapAt(col * n + k, pivot * n + k) }
                r.swapAt(col, pivot)
            }
            let d = m[col * n + col]
            for row in col + 1..<n {
                let f = m[row * n + col] / d
                if f == 0 { continue }
                for k in col..<n { m[row * n + k] -= f * m[col * n + k] }
                r[row] -= f * r[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var s = r[row]
            for k in row + 1..<n { s -= m[row * n + k] * x[k] }
            x[row] = s / m[row * n + row]
        }
        return x
    }

    private init(angle: Double, pivot: CGPoint, coefficients: [[Double]], textHeight: Double,
                 lineHeights: [Double?], rmsResidual: Double, xRange: ClosedRange<Double>,
                 vRange: ClosedRange<Double>, xCentre: Double, vCentre: Double, scale: Double) {
        self.angle = angle; self.pivot = pivot; self.coefficients = coefficients
        self.textHeight = textHeight; self.lineHeights = lineHeights; self.rmsResidual = rmsResidual
        self.xRange = xRange; self.vRange = vRange
        self.xCentre = xCentre; self.vCentre = vCentre; self.scale = scale
    }
}

/// A lookup grid from the flattened image back to the photo, and the code to resample with it.
struct DewarpMap {
    /// Size of the flattened image, in pixels.
    let width: Int
    let height: Int
    /// The flattened image's top-left corner, in flat page coordinates.
    let origin: CGPoint
    /// Flattened-image pixels per flat page unit (one photo pixel). Above 1 draws the page larger than
    /// the working photo, so detail from a higher-resolution original survives the resampling.
    let scale: Double
    /// Grid spacing, in flattened-image pixels.
    let spacing: Int
    let columns: Int
    let rows: Int
    /// Photo position of each grid node, row by row, as x, y pairs.
    private(set) var grid: [Float]

    /// Builds the map for the part of the flat page given by `bounds` (flat page coordinates), drawn at
    /// `scale` flattened-image pixels per flat unit. Grid positions are in photo pixels either way.
    init(warp: PageWarp, bounds: CGRect, scale: Double = 1, spacing: Int = 16) {
        let width = max(1, Int((Double(bounds.width) * scale).rounded()))
        let height = max(1, Int((Double(bounds.height) * scale).rounded()))
        self.width = width; self.height = height
        self.origin = bounds.origin
        self.scale = scale
        self.spacing = spacing
        let unit = Double(spacing) / scale   // grid spacing in flat page units
        columns = width / spacing + 2
        rows = height / spacing + 2
        grid = [Float](repeating: 0, count: columns * rows * 2)

        // For each grid row (one flat height v), tabulate arc length against x once, then read off the
        // x for every column. Much faster than inverting point by point.
        let step = unit / 4
        for r in 0..<rows {
            let v = Double(bounds.minY) + Double(r) * unit
            let uMin = Double(bounds.minX), uMax = Double(bounds.minX) + Double(columns - 1) * unit
            // Walk outward from the middle of the text (where u = x) until the arc length covers the row.
            var left: [(x: Double, u: Double)] = [(warp.xCentre, warp.xCentre)], right = left
            while left.last!.u > uMin - step {
                let (x, u) = left.last!
                let m = warp.slope(x: x - step / 2, v: v)
                left.append((x - step, u - step * sqrt(1 + m * m)))
            }
            while right.last!.u < uMax + step {
                let (x, u) = right.last!
                let m = warp.slope(x: x + step / 2, v: v)
                right.append((x + step, u + step * sqrt(1 + m * m)))
            }
            let table = left.reversed() + right.dropFirst()
            var i = 0
            for c in 0..<columns {
                let u = uMin + Double(c) * unit
                while i + 2 < table.count && table[i + 1].u < u { i += 1 }
                let a = table[i], b = table[i + 1]
                let t = b.u == a.u ? 0 : (u - a.u) / (b.u - a.u)
                let x = a.x + (b.x - a.x) * t
                let p = warp.photoPoint(x: x, y: v + warp.displacement(x: x, v: v))
                grid[(r * columns + c) * 2] = Float(p.x)
                grid[(r * columns + c) * 2 + 1] = Float(p.y)
            }
        }
    }

    /// Photo position of a pixel in the flattened image (bilinear between grid nodes).
    func photoPoint(_ p: CGPoint) -> CGPoint {
        let gx = min(max(Double(p.x) / Double(spacing), 0), Double(columns - 1))
        let gy = min(max(Double(p.y) / Double(spacing), 0), Double(rows - 1))
        let c = min(Int(gx), columns - 2), r = min(Int(gy), rows - 2)
        let fx = Float(gx - Double(c)), fy = Float(gy - Double(r))
        func node(_ c: Int, _ r: Int, _ k: Int) -> Float { grid[(r * columns + c) * 2 + k] }
        func lerp(_ k: Int) -> Float {
            let top = node(c, r, k) * (1 - fx) + node(c + 1, r, k) * fx
            let bottom = node(c, r + 1, k) * (1 - fx) + node(c + 1, r + 1, k) * fx
            return top * (1 - fy) + bottom * fy
        }
        return CGPoint(x: CGFloat(lerp(0)), y: CGFloat(lerp(1)))
    }

    /// Resamples an 8-bit greyscale photo into the flattened image. Pixels that fall outside the photo
    /// become `background`. Rows are processed in parallel.
    ///
    /// `sourceScale` is the size of `source` relative to the photo the page was fitted on: pass 1.6 to
    /// sample a 4032 px original when the fit used the 2560 px working copy.
    func remap(gray source: UnsafeBufferPointer<UInt8>, width sw: Int, height sh: Int, rowBytes: Int,
               sourceScale: Float = 1,
               into out: UnsafeMutableBufferPointer<UInt8>, outRowBytes: Int, background: UInt8 = 255) {
        let grid = self.grid, columns = self.columns, spacing = self.spacing, width = self.width
        let inv = 1 / Float(spacing)
        let maxX = Float(sw - 1), maxY = Float(sh - 1)
        DispatchQueue.concurrentPerform(iterations: height) { y in
            let gy = Float(y) * inv
            let r = min(Int(gy), rows - 2)
            let fy = gy - Float(r)
            var o = y * outRowBytes
            for x in 0..<width {
                let gx = Float(x) * inv
                let c = min(Int(gx), columns - 2)
                let fx = gx - Float(c)
                let i00 = (r * columns + c) * 2, i10 = i00 + 2
                let i01 = i00 + columns * 2, i11 = i01 + 2
                let w00 = (1 - fx) * (1 - fy), w10 = fx * (1 - fy), w01 = (1 - fx) * fy, w11 = fx * fy
                let sx = (grid[i00] * w00 + grid[i10] * w10 + grid[i01] * w01 + grid[i11] * w11) * sourceScale
                let sy = (grid[i00 + 1] * w00 + grid[i10 + 1] * w10 + grid[i01 + 1] * w01 + grid[i11 + 1] * w11) * sourceScale
                if sx < 0 || sy < 0 || sx > maxX || sy > maxY {
                    out[o] = background
                } else {
                    let ix = min(Int(sx), sw - 2), iy = min(Int(sy), sh - 2)
                    let ax = sx - Float(ix), ay = sy - Float(iy)
                    let p = iy * rowBytes + ix
                    let top = Float(source[p]) * (1 - ax) + Float(source[p + 1]) * ax
                    let bottom = Float(source[p + rowBytes]) * (1 - ax) + Float(source[p + rowBytes + 1]) * ax
                    out[o] = UInt8(min(255, max(0, top * (1 - ay) + bottom * ay + 0.5)))
                }
                o += 1
            }
        }
    }
}
