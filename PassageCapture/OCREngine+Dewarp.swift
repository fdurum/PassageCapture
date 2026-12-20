import Foundation
import CoreGraphics
import Accelerate
import Vision

/// Recognition with page flattening: read the photo once, use the lines Vision found to measure how the
/// page is bent, straighten the page, read it again, and map the new lines back onto the photo.
/// See `PageWarp` for the model. Everything runs on the device.
extension OCREngine {

    struct PageRecognition {
        /// Lines in photo pixel coordinates (origin top-left), whichever pass they came from.
        var lines: [OCRLine]
        /// The straightened page that was read the second time, or nil if the page was flat enough as it was.
        var flattenedImage: CGImage?
        var timing: Timing

        struct Timing {
            /// First Vision pass, on the photo.
            var firstPass: Double = 0
            /// Fitting the page shape and building the straightened image.
            var dewarp: Double = 0
            /// Second Vision pass, on the straightened image (0 if skipped).
            var secondPass: Double = 0
            var total: Double { firstPass + dewarp + secondPass }
        }
    }

    /// Reads the page, flattening it first when the text lines show that it is curved or skewed.
    /// `original` is the same photo at a higher resolution, if there is one: the straightened page is drawn
    /// from it, so that thin marks such as quotes and commas survive the resampling. Line positions are
    /// always returned in `image`'s pixels.
    /// `progress` is called (on a background queue) with values from 0 to 1.
    static func recognizePage(_ image: CGImage,
                              original: CGImage? = nil,
                              languageCorrection: Bool,
                              flatten: Bool = true,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws -> PageRecognition {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try recognizePageNow(image, original: original ?? image,
                                                                        languageCorrection: languageCorrection,
                                                                        flatten: flatten, progress: progress))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func recognizePageNow(_ image: CGImage, original: CGImage, languageCorrection: Bool, flatten: Bool,
                                         progress: (@Sendable (Double) -> Void)?) throws -> PageRecognition {
        var timing = PageRecognition.Timing()
        var clock = DispatchTime.now()
        func lap() -> Double {
            let now = DispatchTime.now()
            defer { clock = now }
            return Double(now.uptimeNanoseconds - clock.uptimeNanoseconds) / 1e9
        }

        // 1. First pass on the photo. Progress shows as the first half; if no second pass is needed
        //    it simply jumps to the end.
        let first = lines(from: try observe(image, languageCorrection: languageCorrection,
                                            progress: { progress?($0 * 0.5) }),
                          imageSize: size(of: image))
        timing.firstPass = lap()
        let firstLines = first.map { $0.line }
        func unflattened() -> PageRecognition {
            progress?(1)
            return PageRecognition(lines: firstLines, flattenedImage: nil, timing: timing)
        }
        guard flatten else { return unflattened() }

        // 2. Fit the page shape to the main page's lines only: on an open book the two pages bend in
        //    opposite directions, so one surface can't describe both.
        let columns = Reflow.columns(from: firstLines)
        guard let main = Reflow.mainColumnIndex(columns) else { return unflattened() }
        let mainIDs = Set(columns[main].lines.map(\.id))
        let mainLines = first.filter { mainIDs.contains($0.line.id) }
        let samples = mainLines.map { warpSamples(for: $0, imageSize: size(of: image)) }
        guard let warp = PageWarp.fit(samples), warp.isWorthFlattening else {
            timing.dewarp = lap()
            return unflattened()
        }

        // The flattened image covers the main page's text plus a margin, so that lines the first pass
        // missed at the edges still get read.
        let flatPoints = samples.flatMap { $0.points.map(warp.flatPoint) }
        let margin = 3 * warp.textHeight
        let textBounds = boundingBox(flatPoints)
        let bounds = textBounds.insetBy(dx: -margin, dy: -margin).integral
        // A sanity check: a good fit never needs a canvas much bigger than the photo.
        guard bounds.width * bounds.height < 2 * CGFloat(image.width * image.height) else {
            timing.dewarp = lap()
            return unflattened()
        }
        // Draw the straightened page at the original photo's resolution (up to 4096 px on the long side),
        // sampling the original rather than the working copy.
        let sourceScale = max(1, Double(original.width) / Double(image.width))
        let outputScale = max(1, min(sourceScale, maxFlattenedSide / Double(max(bounds.width, bounds.height))))
        let map = DewarpMap(warp: warp, bounds: bounds, scale: outputScale)
        guard let flat = DewarpRenderer.render(original, sourceScale: sourceScale, with: map) else {
            timing.dewarp = lap()
            return unflattened()
        }
        timing.dewarp = lap()

        // 3. Second pass on the flattened page.
        let second = lines(from: try observe(flat, languageCorrection: languageCorrection,
                                             progress: { progress?(0.5 + $0 * 0.5) }),
                           imageSize: size(of: flat))
        timing.secondPass = lap()
        progress?(1)

        // 4. Map the new lines back onto the photo. Lines outside the main page's text (a sliver of the
        //    facing page caught in the margin) are dropped; the first pass already read those.
        let s = CGFloat(outputScale)
        let keepX = ((textBounds.minX - bounds.minX - warp.textHeight) * s)...((textBounds.maxX - bounds.minX + warp.textHeight) * s)
        let mapped = second.map { $0.line }
            .filter { keepX.contains($0.rect.midX) }
            .map { mapToPhoto($0, map) }

        // If the second pass read noticeably less text than the first, something went wrong
        // (a bad fit, or a page that wasn't text at all): keep what we had.
        let before = mainLines.reduce(0) { $0 + $1.line.text.count }
        let after = mapped.reduce(0) { $0 + $1.text.count }
        guard Double(after) >= 0.8 * Double(before) else {
            return PageRecognition(lines: firstLines, flattenedImage: nil, timing: timing)
        }

        let combined = firstLines.filter { !mainIDs.contains($0.id) } + mapped
        let renumbered = combined.enumerated().map { index, line -> OCRLine in
            OCRLine(id: index, text: line.text, rect: line.rect, confidence: line.confidence, quad: line.quad, words: line.words)
        }
        return PageRecognition(lines: renumbered, flattenedImage: flat, timing: timing)
    }

    /// Largest straightened image drawn, in pixels on the long side. Bigger costs Vision time for little gain.
    static let maxFlattenedSide = 4096.0

    /// Points along the middle of a line, for fitting the page shape. Word centres follow the curve of
    /// the line; the line's own end points are added so that one- and two-word lines still count.
    private static func warpSamples(for item: (line: OCRLine, observation: VNRecognizedTextObservation, text: VNRecognizedText),
                                    imageSize: CGSize) -> PageWarp.Line {
        func px(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * imageSize.width, y: (1 - p.y) * imageSize.height) }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

        let line = item.line
        let q = line.quad ?? OCRLine.Quad(topLeft: CGPoint(x: line.rect.minX, y: line.rect.minY),
                                          topRight: CGPoint(x: line.rect.maxX, y: line.rect.minY),
                                          bottomRight: CGPoint(x: line.rect.maxX, y: line.rect.maxY),
                                          bottomLeft: CGPoint(x: line.rect.minX, y: line.rect.maxY))
        let left = mid(q.topLeft, q.bottomLeft), right = mid(q.topRight, q.bottomRight)
        let lineLength = hypot(right.x - left.x, right.y - left.y)
        let height = (hypot(q.topLeft.x - q.bottomLeft.x, q.topLeft.y - q.bottomLeft.y)
                      + hypot(q.topRight.x - q.bottomRight.x, q.topRight.y - q.bottomRight.y)) / 2

        var words: [CGPoint] = []
        let string = item.text.string
        var ranges: [Range<String.Index>] = []
        string.enumerateSubstrings(in: string.startIndex..<string.endIndex, options: .byWords) { _, range, _, _ in
            ranges.append(range)
        }
        if ranges.count >= 2 {
            for range in ranges {
                guard let box = try? item.text.boundingBox(for: range) else { continue }
                let tl = px(box.topLeft), tr = px(box.topRight), br = px(box.bottomRight), bl = px(box.bottomLeft)
                // Some Vision versions return the whole line's box for every word. Those say nothing
                // about the curve, so skip them.
                if hypot(tr.x - tl.x, tr.y - tl.y) > 0.8 * lineLength { continue }
                words.append(CGPoint(x: (tl.x + tr.x + br.x + bl.x) / 4, y: (tl.y + tr.y + br.y + bl.y) / 4))
            }
        }
        // Order along the line, then put the ends on.
        let dir = CGPoint(x: (right.x - left.x) / max(lineLength, 1), y: (right.y - left.y) / max(lineLength, 1))
        words.sort { ($0.x - left.x) * dir.x + ($0.y - left.y) * dir.y < ($1.x - left.x) * dir.x + ($1.y - left.y) * dir.y }
        let points = words.isEmpty ? [left, mid(left, right), right] : [left] + words + [right]
        return PageWarp.Line(points: points, height: max(height, 1))
    }

    /// A line read from the flattened image, moved back onto the photo. The corners give the quad;
    /// the upright box is measured along both edges, because a curved line bulges between its corners.
    private static func mapToPhoto(_ line: OCRLine, _ map: DewarpMap) -> OCRLine {
        let r = line.rect
        let q = line.quad ?? OCRLine.Quad(topLeft: CGPoint(x: r.minX, y: r.minY), topRight: CGPoint(x: r.maxX, y: r.minY),
                                          bottomRight: CGPoint(x: r.maxX, y: r.maxY), bottomLeft: CGPoint(x: r.minX, y: r.maxY))
        var edge: [CGPoint] = []
        for i in 0...8 {
            let t = CGFloat(i) / 8
            edge.append(map.photoPoint(CGPoint(x: q.topLeft.x + (q.topRight.x - q.topLeft.x) * t,
                                               y: q.topLeft.y + (q.topRight.y - q.topLeft.y) * t)))
            edge.append(map.photoPoint(CGPoint(x: q.bottomLeft.x + (q.bottomRight.x - q.bottomLeft.x) * t,
                                               y: q.bottomLeft.y + (q.bottomRight.y - q.bottomLeft.y) * t)))
        }
        let photoQuad = OCRLine.Quad(topLeft: map.photoPoint(q.topLeft), topRight: map.photoPoint(q.topRight),
                                     bottomRight: map.photoPoint(q.bottomRight), bottomLeft: map.photoPoint(q.bottomLeft))
        // Word positions are fractions along the line, which straightening doesn't change.
        return OCRLine(id: line.id, text: line.text, rect: boundingBox(edge), confidence: line.confidence, quad: photoQuad,
                       words: line.words)
    }

    private static func boundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points { minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Draws the flattened page with Accelerate: the photo is converted to 8-bit grey (all Vision needs),
/// resampled through the `DewarpMap`, and wrapped back up as a CGImage.
enum DewarpRenderer {
    /// `sourceScale` is `image`'s size relative to the photo the map was built on.
    static func render(_ image: CGImage, sourceScale: Double = 1, with map: DewarpMap) -> CGImage? {
        guard let format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 8,
                                                colorSpace: CGColorSpaceCreateDeviceGray(),
                                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)),
              var source = try? vImage_Buffer(cgImage: image, format: format) else { return nil }
        defer { source.free() }
        guard var output = try? vImage_Buffer(width: map.width, height: map.height, bitsPerPixel: 8) else { return nil }
        defer { output.free() }

        let src = UnsafeBufferPointer(start: source.data.assumingMemoryBound(to: UInt8.self),
                                      count: source.rowBytes * Int(source.height))
        let dst = UnsafeMutableBufferPointer(start: output.data.assumingMemoryBound(to: UInt8.self),
                                             count: output.rowBytes * Int(output.height))
        map.remap(gray: src, width: Int(source.width), height: Int(source.height), rowBytes: source.rowBytes,
                  sourceScale: Float(sourceScale), into: dst, outRowBytes: output.rowBytes)
        return try? output.createCGImage(format: format)
    }
}
