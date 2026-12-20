import Foundation
import CoreGraphics

/// One line of text found by Vision, in image pixel coordinates (origin top-left).
struct OCRLine: Identifiable, Hashable {
    let id: Int
    var text: String
    var rect: CGRect
    var confidence: Float
}

/// The reflowed text for one page, plus the bookkeeping needed to link it back to the photo.
struct ReflowResult {
    var text: String = ""
    /// Character range of each source line inside `text` (keyed by OCRLine.id).
    var lineRanges: [Int: NSRange] = [:]
    /// Lines Vision was unsure about.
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
