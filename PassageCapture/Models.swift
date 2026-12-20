import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// One line of text found by Vision, in image pixel coordinates (origin top-left).
struct OCRLine: Identifiable, Hashable {
    let id: Int
    var text: String
    /// Axis-aligned box around the line. On a tilted or curved page this is much taller than the text.
    var rect: CGRect
    var confidence: Float
    /// The line's own (possibly tilted) outline, when known. Reflow uses it to measure the true text
    /// height and the line's slope; without it, Reflow falls back to `rect`.
    var quad: Quad? = nil
    /// Where each word sits along the line, from Vision's word boxes. Lets the photo highlight just the
    /// selected words of a line. Empty when unknown; positions are then estimated from character counts.
    var words: [Word] = []

    /// One word: its characters in `text` (UTF-16 offsets) and its extent along the line, as fractions
    /// from 0 (the line's left end) to 1 (its right end).
    struct Word: Hashable {
        var location: Int
        var length: Int
        var start: CGFloat
        var end: CGFloat
    }

    /// Four corners of a text line, in reading orientation.
    struct Quad: Hashable {
        var topLeft: CGPoint
        var topRight: CGPoint
        var bottomRight: CGPoint
        var bottomLeft: CGPoint
    }
}

// Written out by hand because CGRect and CGPoint aren't Hashable on every platform (Linux tests).
extension OCRLine.Quad {
    static func == (a: Self, b: Self) -> Bool {
        a.topLeft == b.topLeft && a.topRight == b.topRight && a.bottomRight == b.bottomRight && a.bottomLeft == b.bottomLeft
    }
    func hash(into h: inout Hasher) {
        for p in [topLeft, topRight, bottomRight, bottomLeft] { h.combine(p.x); h.combine(p.y) }
    }
}

extension OCRLine {
    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.text == b.text && a.rect == b.rect && a.confidence == b.confidence && a.quad == b.quad
            && a.words == b.words
    }
    func hash(into h: inout Hasher) {
        h.combine(id); h.combine(text); h.combine(confidence); h.combine(quad)
        for v in [rect.minX, rect.minY, rect.width, rect.height] { h.combine(v) }
    }
}

/// The reflowed text for one page, plus the bookkeeping needed to link it back to the photo.
struct ReflowResult {
    var text: String = ""
    /// Character range of each source line inside `text` (keyed by OCRLine.id).
    var lineRanges: [Int: NSRange] = [:]
    /// Lines Vision was unsure about, plus single characters that look misread (for example "ạThe").
    var lowConfidenceRanges: [NSRange] = []
    /// Places where a line-end hyphen was removed and two halves were joined.
    var hyphenJoinRanges: [NSRange] = []
    /// Lines that belong to the chosen page/column, in reading order.
    var lineIDsInOrder: [Int] = []

    static let empty = ReflowResult()
}

/// A saved passage.
struct Highlight: Identifiable, Codable, Hashable {
    var id = UUID()
    var text: String
    var book: String
    var page: String
    var created: Date
    var source: String
}

extension OCRLine {
    /// The part of the line (fractions from 0 to 1 along it) that holds characters `lo..<hi` of `text`.
    /// Uses word positions when known, so a selection starting mid-line highlights from its first word.
    func span(ofCharacters lo: Int, _ hi: Int) -> (start: CGFloat, end: CGFloat) {
        let length = max((text as NSString).length, 1)
        let lo = min(max(lo, 0), length), hi = min(max(hi, lo), length)
        let touched = words.filter { $0.location < hi && $0.location + $0.length > lo }
        if let first = touched.first, let last = touched.last {
            return (min(first.start, last.start), max(first.end, last.end))
        }
        return (CGFloat(lo) / CGFloat(length), CGFloat(hi) / CGFloat(length))
    }

    /// The character in `text` at `fraction` along the line: the start of the word there, or the
    /// nearest word when the point falls in a gap.
    func characterOffset(at fraction: CGFloat) -> Int {
        guard !words.isEmpty else { return Int((fraction * CGFloat((text as NSString).length)).rounded()) }
        if let w = words.first(where: { fraction >= $0.start && fraction <= $0.end }) {
            // Inside a word: interpolate, so the caller can still snap to either end of it.
            let t = fractionWithin(fraction, w)
            return w.location + Int((t * CGFloat(w.length)).rounded())
        }
        let nearest = words.min { distance(fraction, $0) < distance(fraction, $1) }!
        return fraction < nearest.start ? nearest.location : nearest.location + nearest.length
    }

    private func fractionWithin(_ f: CGFloat, _ w: Word) -> CGFloat {
        w.end > w.start ? (f - w.start) / (w.end - w.start) : 0
    }

    private func distance(_ f: CGFloat, _ w: Word) -> CGFloat {
        f < w.start ? w.start - f : (f > w.end ? f - w.end : 0)
    }
}
