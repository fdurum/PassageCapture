import XCTest
@testable import PassageCaptureCore

final class DewarpTests: XCTestCase {

    // MARK: - Synthetic pages, where the true shape is known

    /// A page photographed at an angle, bending more towards the bottom, rotated 4°.
    /// Photo position of flat point (x, v): y = v + bend(x, v), then rotated about (900, 1200).
    private func curvedPage(lineCount: Int = 20, from x0: Double = 300, to x1: Double = 1500,
                            angle: Double = 4 * .pi / 180) -> [PageWarp.Line] {
        (0..<lineCount).map { i in
            let v = 500 + Double(i) * 70
            let points = stride(from: x0, through: x1, by: 60).map { x -> CGPoint in
                let bend = 0.00025 * (x - 900) * (x - 900) * (0.4 + (v - 500) / 1400) + 0.03 * (x - 900) * (v - 1200) / 700
                return rotate(CGPoint(x: x, y: v + bend), by: angle)
            }
            return PageWarp.Line(points: points, height: 30)
        }
    }

    private func rotate(_ p: CGPoint, by angle: Double) -> CGPoint {
        let dx = Double(p.x) - 900, dy = Double(p.y) - 1200
        return CGPoint(x: 900 + cos(angle) * dx - sin(angle) * dy, y: 1200 + sin(angle) * dx + cos(angle) * dy)
    }

    /// Largest vertical spread of each line's points on the flat page: 0 means perfectly straight.
    private func straightness(_ warp: PageWarp, _ lines: [PageWarp.Line]) -> [Double] {
        lines.map { line in
            let w = line.points.map { Double(warp.flatPoint($0).y) }
            return w.max()! - w.min()!
        }
    }

    func testCurvedPageLinesComeOutStraight() throws {
        let lines = curvedPage()
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        // The model is a polynomial and this bend isn't exactly one, so allow a small fraction of the
        // 30 px text height.
        XCTAssertLessThan(warp.rmsResidual, 1.0)
        XCTAssertEqual(warp.angle, 4 * .pi / 180, accuracy: 0.02)
        XCTAssertLessThan(straightness(warp, lines).max()!, 3.0)
        XCTAssertTrue(warp.isWorthFlattening)
        XCTAssertGreaterThan(warp.bend, 30)
    }

    func testLinesStayInOrderAndEvenlySpaced() throws {
        let lines = curvedPage()
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        let heights = lines.map { Double(warp.flatPoint($0.points[$0.points.count / 2]).y) }
        let gaps = zip(heights.dropFirst(), heights).map { $0 - $1 }
        XCTAssertTrue(gaps.allSatisfy { $0 > 0 }, "lines out of order: \(gaps)")
        // Perspective changes the spacing a little, but neighbouring gaps should be close.
        for (a, b) in zip(gaps, gaps.dropFirst()) { XCTAssertEqual(a, b, accuracy: 0.1 * a) }
    }

    func testPartialPageStillFits() throws {
        // Only the right-hand half of the lines is in the photo (no page edge, no left margin).
        let lines = curvedPage(lineCount: 8, from: 950, to: 1500)
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        XCTAssertLessThan(straightness(warp, lines).max()!, 3.0)
        XCTAssertTrue(warp.isWorthFlattening)
    }

    func testFlatPageIsLeftAlone() throws {
        // Straight, parallel lines, tilted 7°: Vision reads these fine, so no second pass.
        let angle = 7 * Double.pi / 180
        let lines = (0..<15).map { i in
            PageWarp.Line(points: stride(from: 300.0, through: 1500, by: 80).map {
                rotate(CGPoint(x: $0, y: 500 + Double(i) * 60), by: angle)
            }, height: 28)
        }
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        XCTAssertEqual(warp.angle, angle, accuracy: 0.001)
        XCTAssertLessThan(warp.bend, 1)
        XCTAssertLessThan(warp.tiltSpread, 0.01)
        XCTAssertFalse(warp.isWorthFlattening)
    }

    func testTooFewLinesGivesNoFit() {
        XCTAssertNil(PageWarp.fit(Array(curvedPage().prefix(2))))
    }

    func testOutlierWordDoesNotBendTheFit() throws {
        var lines = curvedPage()
        // A word box that swallowed the line below it.
        lines[5].points[7].y += 45
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        var clean = lines
        clean[5].points.remove(at: 7)
        XCTAssertLessThan(straightness(warp, clean).max()!, 3.0)
    }

    // MARK: - Map and resampling

    func testFlatAndPhotoPointsRoundTrip() throws {
        let lines = curvedPage()
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        for p in [CGPoint(x: 420, y: 610), CGPoint(x: 1400, y: 1700), CGPoint(x: 950, y: 1100), CGPoint(x: 100, y: 300)] {
            let back = warp.photoPoint(flat: warp.flatPoint(p))
            XCTAssertEqual(Double(back.x), Double(p.x), accuracy: 0.1)
            XCTAssertEqual(Double(back.y), Double(p.y), accuracy: 0.1)
        }
    }

    func testMapAgreesWithExactModel() throws {
        let lines = curvedPage()
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        let bounds = flatBounds(warp, lines, margin: 90)
        let map = DewarpMap(warp: warp, bounds: bounds)
        XCTAssertEqual(map.width, Int(bounds.width.rounded()))
        XCTAssertEqual(map.height, Int(bounds.height.rounded()))
        for line in lines {
            for p in line.points {
                let f = warp.flatPoint(p)
                let q = map.photoPoint(CGPoint(x: f.x - bounds.minX, y: f.y - bounds.minY))
                XCTAssertEqual(Double(hypot(q.x - p.x, q.y - p.y)), 0, accuracy: 0.5)
            }
        }
    }

    func testRemapSamplesThePhotoThroughTheMap() throws {
        let lines = curvedPage()
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        let (sw, sh) = (1800, 2400)
        // A photo whose brightness tells you where you are: x / 8 in the low bits, so any sample is checkable.
        var photo = [UInt8](repeating: 0, count: sw * sh)
        for y in 0..<sh { for x in 0..<sw { photo[y * sw + x] = UInt8((x / 8 + y / 8) % 256) } }
        let map = DewarpMap(warp: warp, bounds: flatBounds(warp, lines, margin: 90))
        var out = [UInt8](repeating: 0, count: map.width * map.height)
        photo.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                map.remap(gray: src, width: sw, height: sh, rowBytes: sw, into: dst, outRowBytes: map.width)
            }
        }
        for (x, y) in [(10, 10), (600, 700), (map.width - 5, map.height - 5), (333, 1000)] {
            let p = map.photoPoint(CGPoint(x: x, y: y))
            let expected = Int((Int(p.x) / 8 + Int(p.y) / 8) % 256)
            XCTAssertEqual(Int(out[y * map.width + x]), expected, accuracy: 2, "at \(x), \(y)")
        }
    }

    func testHigherResolutionMapCoversTheSamePage() throws {
        let lines = curvedPage()
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        let bounds = flatBounds(warp, lines, margin: 90)
        let base = DewarpMap(warp: warp, bounds: bounds)
        let sharp = DewarpMap(warp: warp, bounds: bounds, scale: 1.6)
        XCTAssertEqual(Double(sharp.width), Double(base.width) * 1.6, accuracy: 1)
        XCTAssertEqual(Double(sharp.height), Double(base.height) * 1.6, accuracy: 1)
        // The same spot on the page lands on the same photo pixel at either size.
        for (x, y) in [(40.0, 40.0), (500.0, 800.0), (Double(base.width) - 20, Double(base.height) - 20)] {
            let a = base.photoPoint(CGPoint(x: x, y: y))
            let b = sharp.photoPoint(CGPoint(x: x * 1.6, y: y * 1.6))
            XCTAssertEqual(Double(hypot(a.x - b.x, a.y - b.y)), 0, accuracy: 0.5)
        }
    }

    func testRemapSamplesAHigherResolutionOriginal() throws {
        let lines = curvedPage()
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        // The fit used an 1800 × 2400 working copy; the original is twice the size.
        let (sw, sh, k) = (3600, 4800, 2)
        var photo = [UInt8](repeating: 0, count: sw * sh)
        for y in 0..<sh { for x in 0..<sw { photo[y * sw + x] = UInt8((x / 16 + y / 16) % 256) } }
        let map = DewarpMap(warp: warp, bounds: flatBounds(warp, lines, margin: 90), scale: 2)
        var out = [UInt8](repeating: 0, count: map.width * map.height)
        photo.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                map.remap(gray: src, width: sw, height: sh, rowBytes: sw, sourceScale: Float(k),
                          into: dst, outRowBytes: map.width)
            }
        }
        for (x, y) in [(20, 20), (1200, 1400), (map.width - 9, map.height - 9), (666, 2000)] {
            let p = map.photoPoint(CGPoint(x: x, y: y))   // working-copy pixels
            let expected = Int((Int(p.x * CGFloat(k)) / 16 + Int(p.y * CGFloat(k)) / 16) % 256)
            XCTAssertEqual(Int(out[y * map.width + x]), expected, accuracy: 2, "at \(x), \(y)")
        }
    }

    func testRemapFillsOutsideThePhotoWithBackground() throws {
        let warp = try XCTUnwrap(PageWarp.fit(curvedPage()))
        let map = DewarpMap(warp: warp, bounds: CGRect(x: -6000, y: -6000, width: 64, height: 64))
        let photo = [UInt8](repeating: 0, count: 100 * 100)
        var out = [UInt8](repeating: 0, count: map.width * map.height)
        photo.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                map.remap(gray: src, width: 100, height: 100, rowBytes: 100, into: dst, outRowBytes: map.width, background: 200)
            }
        }
        XCTAssertTrue(out.allSatisfy { $0 == 200 })
    }

    // MARK: - The real test photo

    func testSarumanPhotoFits() throws {
        let lines = try loadLines("voice-of-saruman-p577-words")
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        // The samples come from word boxes, which are noisy; the fit should still be within a
        // fraction of a text height, and every line should come out much straighter than it went in.
        XCTAssertLessThan(warp.rmsResidual, 0.2 * warp.textHeight)
        XCTAssertTrue(warp.isWorthFlattening)
        let before = lines.map { line -> Double in
            let ys = line.points.map { Double($0.y) }
            return ys.max()! - ys.min()!
        }
        let after = straightness(warp, lines)
        XCTAssertLessThan(PageWarp.median(after), 0.4 * warp.textHeight)
        // Word-box centres jump up and down by a few pixels with ascenders and descenders, so even a
        // perfectly flat line spreads by roughly a third of a text height here.
        XCTAssertLessThan(PageWarp.median(after), 0.5 * PageWarp.median(before))
    }

    func testSarumanPhotoKeepsReadingOrder() throws {
        let lines = try loadLines("voice-of-saruman-p577-words")
        let warp = try XCTUnwrap(PageWarp.fit(lines))
        // Lines that overlap horizontally must keep their top-to-bottom order once flattened.
        for a in lines {
            for b in lines where a.points.first!.x < b.points.last!.x && b.points.first!.x < a.points.last!.x {
                let ya = a.points.map { Double($0.y) }.reduce(0, +) / Double(a.points.count)
                let yb = b.points.map { Double($0.y) }.reduce(0, +) / Double(b.points.count)
                guard abs(ya - yb) > 2 * warp.textHeight else { continue }
                let fa = Double(warp.flatPoint(a.points[a.points.count / 2]).y)
                let fb = Double(warp.flatPoint(b.points[b.points.count / 2]).y)
                XCTAssertEqual(ya < yb, fa < fb)
            }
        }
    }

    // MARK: - Helpers

    /// The flat page area covered by the lines, plus a margin (flat coordinates are relative to the text).
    private func flatBounds(_ warp: PageWarp, _ lines: [PageWarp.Line], margin: CGFloat) -> CGRect {
        let flat = lines.flatMap { $0.points.map(warp.flatPoint) }
        let xs = flat.map(\.x), ys = flat.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            .insetBy(dx: -margin, dy: -margin)
    }

    private func loadLines(_ name: String) throws -> [PageWarp.Line] {
        struct File: Decodable {
            struct Line: Decodable { var height: Double; var points: [[Double]] }
            var lines: [Line]
        }
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).lines.map {
            PageWarp.Line(points: $0.points.map { CGPoint(x: $0[0], y: $0[1]) }, height: CGFloat($0.height))
        }
    }
}
