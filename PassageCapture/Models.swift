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
