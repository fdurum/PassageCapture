import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Highlighter-style selection on the photo: drag across the printed lines you want, and the matching
/// passage is selected in the reflowed text. Pure logic, so it is unit tested.
///
/// The drag's start and end points are found on the lines they touch, and their position along each
/// line picks the word, roughly the way a highlighter pen starts and stops mid-line. Every line in
/// between, in reading order, is included in full.
enum SwipeSelection {

    /// A point on a printed line: which line, and how far along it (0 = start, 1 = end).
    struct Spot: Equatable {
        var lineID: Int
        var fraction: CGFloat
    }

    /// The line under `point` (photo pixels), and how far along it the point is. A point a little above or
    /// below a line still counts, so the stroke doesn't have to be precise. Returns nil between paragraphs
    /// or off the text.
    static func spot(at point: CGPoint, in lines: [OCRLine]) -> Spot? {
        var best: (spot: Spot, distance: CGFloat)?
        for line in lines {
            let g = geometry(line)
            guard g.length > 0, g.height > 0 else { continue }
            let dx = point.x - g.left.x, dy = point.y - g.left.y
            let along = (dx * g.axis.x + dy * g.axis.y) / g.length          // 0...1 along the line
            let across = abs(-dx * g.axis.y + dy * g.axis.x) / g.height        // in text heights
            let overshoot = max(0, -along, along - 1) * g.length / g.height   // past either end, in heights
            guard across <= 0.9, overshoot <= 1 else { continue }
            let distance = across + overshoot
            if best == nil || distance < best!.distance {
                best = (Spot(lineID: line.id, fraction: min(max(along, 0), 1)), distance)
            }
        }
        return best?.spot
    }

    /// The text range a stroke from `start` to `end` covers in the reflowed page, from the start of the
    /// first word to the end of the last. The stroke can go either way. Pass the lines to place the ends
    /// by Vision's word positions; without them, by character count.
    static func range(from start: Spot, to end: Spot, in result: ReflowResult, lines: [OCRLine] = []) -> NSRange? {
        guard let i = result.lineIDsInOrder.firstIndex(of: start.lineID),
              let j = result.lineIDsInOrder.firstIndex(of: end.lineID),
              let first = result.lineRanges[start.lineID], let last = result.lineRanges[end.lineID] else { return nil }
        var (a, b, ra, rb) = (start, end, first, last)
        if j < i || (i == j && end.fraction < start.fraction) { (a, b, ra, rb) = (end, start, last, first) }

        func offset(_ spot: Spot, _ r: NSRange) -> Int {
            if let line = lines.first(where: { $0.id == spot.lineID }), !line.words.isEmpty,
               abs((line.text as NSString).length - r.length) <= 1 {
                return line.characterOffset(at: spot.fraction)
            }
            return Int((spot.fraction * CGFloat(r.length)).rounded())
        }
        let text = result.text as NSString
        let from = wordStart(in: text, at: ra.location + offset(a, ra), within: ra)
        let to = wordEnd(in: text, at: rb.location + offset(b, rb), within: rb)
        guard to > from else { return nil }
        return NSRange(location: from, length: to - from)
    }

    // MARK: Helpers

    private struct Geometry {
        var left: CGPoint
        var axis: CGPoint   // unit vector along the line
        var length: CGFloat
        var height: CGFloat
    }

    private static func geometry(_ line: OCRLine) -> Geometry {
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        let r = line.rect
        let q = line.quad ?? OCRLine.Quad(topLeft: CGPoint(x: r.minX, y: r.minY), topRight: CGPoint(x: r.maxX, y: r.minY),
                                          bottomRight: CGPoint(x: r.maxX, y: r.maxY), bottomLeft: CGPoint(x: r.minX, y: r.maxY))
        let left = mid(q.topLeft, q.bottomLeft), right = mid(q.topRight, q.bottomRight)
        let length = dist(left, right)
        let axis = length > 0 ? CGPoint(x: (right.x - left.x) / length, y: (right.y - left.y) / length) : CGPoint(x: 1, y: 0)
        let height = (dist(q.topLeft, q.bottomLeft) + dist(q.topRight, q.bottomRight)) / 2
        return Geometry(left: left, axis: axis, length: length, height: height)
    }

    private static func isSpace(_ c: unichar) -> Bool {
        c == 0x20 || c == 0x0A || c == 0x09 || c == 0x0D
    }

    /// Back up to the start of the word containing `index`, staying inside `range`.
    private static func wordStart(in text: NSString, at index: Int, within range: NSRange) -> Int {
        var i = min(max(index, range.location), NSMaxRange(range))
        // Starting on a space: move forward to the next word instead.
        while i < NSMaxRange(range), isSpace(text.character(at: i)) { i += 1 }
        while i > range.location, !isSpace(text.character(at: i - 1)) { i -= 1 }
        return i
    }

    /// Move on to the end of the word containing `index`, staying inside `range`.
    private static func wordEnd(in text: NSString, at index: Int, within range: NSRange) -> Int {
        var i = min(max(index, range.location), NSMaxRange(range))
        // Ending on a space: step back to the previous word instead.
        while i > range.location, isSpace(text.character(at: i - 1)) { i -= 1 }
        while i < NSMaxRange(range), !isSpace(text.character(at: i)) { i += 1 }
        return i
    }
}
