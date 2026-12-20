import Foundation
import CoreGraphics

/// Turns raw OCR lines into readable paragraphs. Pure logic, no UI — easy to unit test.
enum Reflow {

    /// Lines below this confidence are flagged in the text view.
    static let lowConfidenceThreshold: Float = 0.6

    struct Column {
        var lines: [OCRLine]
        var minX: CGFloat
        var maxX: CGFloat
        var characterCount: Int { lines.reduce(0) { $0 + $1.text.count } }
        func contains(lineID: Int) -> Bool { lines.contains { $0.id == lineID } }
    }

    /// A visual row of text. Vision sometimes splits one printed line into several pieces.
    struct Row {
        var ids: [Int]
        var text: String
        var rect: CGRect
        var confidence: Float
    }

    // MARK: - Columns (pages)

    /// Groups lines into columns by horizontal overlap. In a photo of an open book,
    /// the two pages come out as separate columns.
    static func columns(from lines: [OCRLine]) -> [Column] {
        var cols: [Column] = []
        for line in lines.sorted(by: { $0.rect.minX < $1.rect.minX }) where line.rect.width > 1 {
            if let i = cols.firstIndex(where: { overlapFraction(line.rect, $0.minX, $0.maxX) > 0.5 }) {
                cols[i].lines.append(line)
                cols[i].minX = min(cols[i].minX, line.rect.minX)
                cols[i].maxX = max(cols[i].maxX, line.rect.maxX)
            } else {
                cols.append(Column(lines: [line], minX: line.rect.minX, maxX: line.rect.maxX))
            }
        }
        return cols
    }

    /// The column with the most text — usually the page you meant to photograph.
    static func mainColumnIndex(_ cols: [Column]) -> Int? {
        cols.indices.max { cols[$0].characterCount < cols[$1].characterCount }
    }

    private static func overlapFraction(_ r: CGRect, _ minX: CGFloat, _ maxX: CGFloat) -> CGFloat {
        let overlap = min(r.maxX, maxX) - max(r.minX, minX)
        let smaller = min(r.width, maxX - minX)
        guard smaller > 0 else { return 0 }
        return overlap / smaller
    }

    // MARK: - Rows

    static func makeRows(from lines: [OCRLine]) -> [Row] {
        let sorted = lines.sorted { $0.rect.midY < $1.rect.midY }
        var rows: [Row] = []
        for line in sorted {
            let piece = Row(ids: [line.id], text: line.text, rect: line.rect, confidence: line.confidence)
            if var last = rows.last {
                let vOverlap = min(last.rect.maxY, line.rect.maxY) - max(last.rect.minY, line.rect.minY)
                let sameRow = vOverlap > 0.5 * min(last.rect.height, line.rect.height)
                let sideBySide = line.rect.minX >= last.rect.maxX - 5 || last.rect.minX >= line.rect.maxX - 5
                if sameRow && sideBySide {
                    let leftFirst = last.rect.minX <= line.rect.minX
                    last.text = leftFirst ? last.text + " " + line.text : line.text + " " + last.text
                    last.ids = leftFirst ? last.ids + [line.id] : [line.id] + last.ids
                    last.rect = last.rect.union(line.rect)
                    last.confidence = min(last.confidence, line.confidence)
                    rows[rows.count - 1] = last
                    continue
                }
            }
            rows.append(piece)
        }
        return rows
    }

    // MARK: - Paragraphs

    static func reflow(_ column: Column) -> ReflowResult {
        let rows = makeRows(from: column.lines)
        guard !rows.isEmpty else { return .empty }

        let heights = rows.map(\.rect.height).sorted()
        let h = heights[heights.count / 2]          // typical line height, used as the unit for all thresholds
        let left = column.minX, right = column.maxX

        func isIsolated(_ r: Row) -> Bool {          // centered headings like "Chapter 8"
            r.rect.minX - left > 2 * h && right - r.rect.maxX > 2 * h
        }

        func startsNewParagraph(_ i: Int) -> Bool {
            let row = rows[i], prev = rows[i - 1]
            if row.rect.minY - prev.rect.maxY > 1.2 * h { return true }                 // extra vertical space
            let tall = max(row.rect.height, prev.rect.height), short = max(1, min(row.rect.height, prev.rect.height))
            if tall / short > 1.4 { return true }                                       // font size change
            var neighbours = [prev.rect.minX]
            if i + 1 < rows.count { neighbours.append(rows[i + 1].rect.minX) }
            if row.rect.minX - (neighbours.min() ?? row.rect.minX) > 0.7 * h { return true } // first-line indent
            let endsSentence = prev.text.trimmingCharacters(in: .whitespaces).last.map { ".!?’”'\")".contains($0) } ?? false
            if endsSentence && prev.rect.maxX < right - 3 * h { return true }           // short last line
            if isIsolated(prev) || isIsolated(row) { return true }
            return false
        }

        var result = ReflowResult()
        var text = ""

        for (i, row) in rows.enumerated() {
            let piece = row.text.trimmingCharacters(in: .whitespaces)
            var joinStart: Int? = nil

            if i > 0 {
                if startsNewParagraph(i) {
                    text += "\n\n"
                } else if text.hasSuffix("-"), let first = piece.first, first.isLowercase {
                    // "impa-" + "tience" -> "impatience". Not always right ("Cross-roads"), so it gets flagged.
                    text.removeLast()
                    for id in rows[i - 1].ids {
                        if var r = result.lineRanges[id], r.length > 0 { r.length -= 1; result.lineRanges[id] = r }
                    }
                    let ns = text as NSString
                    let ws = ns.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards)
                    joinStart = ws.location == NSNotFound ? 0 : ws.location + 1
                } else if text.hasSuffix("—") || text.hasSuffix("–") {
                    // dash at line end: join without a space
                } else {
                    text += " "
                }
            }

            let start = (text as NSString).length
            text += piece
            let range = NSRange(location: start, length: (piece as NSString).length)
            for id in row.ids { result.lineRanges[id] = range }
            result.lineIDsInOrder.append(contentsOf: row.ids)
            if row.confidence < lowConfidenceThreshold { result.lowConfidenceRanges.append(range) }

            if let joinStart {
                let firstWord = String(piece.prefix { !$0.isWhitespace })
                let end = start + (firstWord as NSString).length
                result.hyphenJoinRanges.append(NSRange(location: joinStart, length: end - joinStart))
            }
        }

        result.text = text
        return result
    }
}
