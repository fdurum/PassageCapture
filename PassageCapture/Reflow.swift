import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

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
        var line: LineGeometry
    }

    /// A text line measured along its own slant: the centre of its left and right ends, and the
    /// height of the text itself. On a tilted or curved page this is far more reliable than the
    /// upright `rect`, which grows taller the more the line slopes.
    struct LineGeometry {
        var left: CGPoint
        var right: CGPoint
        var height: CGFloat

        init(left: CGPoint, right: CGPoint, height: CGFloat) {
            self.left = left; self.right = right; self.height = max(1, height)
        }

        init(_ line: OCRLine) {
            if let q = line.quad {
                func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
                func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
                self.init(left: mid(q.topLeft, q.bottomLeft), right: mid(q.topRight, q.bottomRight),
                          height: (dist(q.topLeft, q.bottomLeft) + dist(q.topRight, q.bottomRight)) / 2)
            } else {
                self.init(left: CGPoint(x: line.rect.minX, y: line.rect.midY),
                          right: CGPoint(x: line.rect.maxX, y: line.rect.midY), height: line.rect.height)
            }
        }

        var width: CGFloat { right.x - left.x }
        var center: CGPoint { CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2) }
        var slope: CGFloat { width > 1 ? (right.y - left.y) / width : 0 }

        /// Where this line's centre line is at `x`, extended straight beyond its ends if needed.
        func y(at x: CGFloat) -> CGFloat { left.y + slope * (x - left.x) }

        /// How far `other` sits below this line (negative: above), measured across the text rather
        /// than straight down the photo. The longer line is used as the ruler, because its slope is
        /// the more reliable, and it is evaluated where the shorter line is, so that a tilt or a
        /// gentle curve elsewhere on the page doesn't matter.
        func offset(to other: LineGeometry) -> CGFloat {
            if width >= other.width {
                return (other.center.y - y(at: other.center.x)) * cos(atan(slope))
            } else {
                return -(center.y - other.y(at: center.x)) * cos(atan(other.slope))
            }
        }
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
        var rows: [Row] = []
        let pieces = lines.map { (line: $0, geo: LineGeometry($0)) }.sorted { $0.geo.center.y < $1.geo.center.y }
        for (line, geo) in pieces {
            // Another piece of a row we already have: level with it, and beside it rather than over it.
            if let i = rows.lastIndex(where: { row in
                abs(row.line.offset(to: geo)) < 0.5 * min(row.line.height, geo.height)
                    && (geo.left.x >= row.line.right.x - 5 || row.line.left.x >= geo.right.x - 5)
            }) {
                var row = rows[i]
                let leftFirst = row.line.left.x <= geo.left.x
                row.text = leftFirst ? row.text + " " + line.text : line.text + " " + row.text
                row.ids = leftFirst ? row.ids + [line.id] : [line.id] + row.ids
                row.rect = row.rect.union(line.rect)
                row.confidence = min(row.confidence, line.confidence)
                row.line = LineGeometry(left: leftFirst ? row.line.left : geo.left,
                                        right: leftFirst ? geo.right : row.line.right,
                                        height: max(row.line.height, geo.height))
                rows[i] = row
                continue
            }
            // Otherwise insert it in reading order. Sorting by the upright box's centre alone goes wrong on a
            // tilted page, where a short line can sit higher in the photo than the long line above it.
            var at = rows.count
            while at > 0 && rows[at - 1].line.offset(to: geo) < 0 { at -= 1 }
            rows.insert(Row(ids: [line.id], text: line.text, rect: line.rect, confidence: line.confidence, line: geo), at: at)
        }
        return rows
    }

    // MARK: - Paragraphs

    static func reflow(_ column: Column) -> ReflowResult {
        let rows = makeRows(from: column.lines)
        guard !rows.isEmpty else { return .empty }

        // All distances are in units of the local text height, so they work at any photo resolution and
        // cope with perspective (text near the camera looks bigger). Heights come from each line's own
        // slant, not from its upright box.
        func unit(_ i: Int, _ j: Int) -> CGFloat { (rows[i].line.height + rows[j].line.height) / 2 }

        // Distance from each row to the next, along the page. Its median is the normal line spacing.
        let pitches = rows.indices.dropFirst().map { rows[$0 - 1].line.offset(to: rows[$0].line) / unit($0 - 1, $0) }
        let typicalPitch = pitches.sorted().dropFirst(pitches.count / 2).first ?? 1.3

        // The page's margins near row i. They drift on a tilted or curved page, so only nearby rows count.
        func nearby(_ i: Int) -> [Row] {
            let lo = max(0, i - 3), hi = min(rows.count - 1, i + 3)
            return (lo...hi).filter { $0 != i }.map { rows[$0] }
        }
        func localLeft(_ i: Int) -> CGFloat { nearby(i).map(\.line.left.x).min() ?? rows[i].line.left.x }
        func localRight(_ i: Int) -> CGFloat { nearby(i).map(\.line.right.x).max() ?? rows[i].line.right.x }

        /// Centered headings like "Chapter 8": well clear of both margins.
        func isIsolated(_ i: Int) -> Bool {
            let r = rows[i].line, h = r.height
            return r.left.x - localLeft(i) > 2 * h && localRight(i) - r.right.x > 2 * h
        }

        /// The right-hand end of a line whose start is outside the photo (a partial page).
        func isFragment(_ i: Int) -> Bool {
            let r = rows[i].line
            return r.left.x - localLeft(i) > 4 * r.height && !isIsolated(i)
        }

        func startsNewParagraph(_ i: Int) -> Bool {
            let row = rows[i].line, prev = rows[i - 1].line, h = unit(i - 1, i)
            if pitches[i - 1] > 1.5 * typicalPitch { return true }                      // extra vertical space
            // Font size change. Only between full-width lines: a short line (the last line of a paragraph, a
            // single word) often comes back from Vision with a looser box, which would look like a size change.
            if max(row.height, prev.height) / min(row.height, prev.height) > 1.4,
               min(row.right.x - row.left.x, prev.right.x - prev.left.x) > 8 * h { return true }
            if isIsolated(i - 1) || isIsolated(i) { return true }                       // heading
            if isFragment(i) || isFragment(i - 1) { return true }                       // cut off by the photo edge
            // First-line indent, compared with the neighbouring lines so that a drifting left edge doesn't matter.
            var neighbours = [prev.left.x]
            if i + 1 < rows.count { neighbours.append(rows[i + 1].line.left.x) }
            if row.left.x - (neighbours.min() ?? row.left.x) > 0.7 * h { return true }
            // A sentence that ends well short of the right margin closes its paragraph.
            let endsSentence = rows[i - 1].text.trimmingCharacters(in: .whitespaces).last.map { ".!?…’”'\")»".contains($0) } ?? false
            if endsSentence && prev.right.x < localRight(i - 1) - 3 * h { return true }
            // Dialogue in Spanish (and many other) books: each speech opens with a dash on a new line.
            if endsSentence && opensWithDialogueDash(rows[i].text) { return true }
            return false
        }

        // Hyphenated words printed mid-line on this page ("cross-roads"), used to keep a real hyphen
        // when the same word is split at a line end.
        let hyphenatedWords: Set<String> = Set(rows.flatMap { row in
            row.text.split(whereSeparator: \.isWhitespace).dropLast().map(normalizedWord).filter { $0.dropFirst().dropLast().contains("-") }
        })

        var result = ReflowResult()
        var text = ""

        for (i, row) in rows.enumerated() {
            let piece = row.text.trimmingCharacters(in: .whitespaces)
            var joinStart: Int? = nil

            if i > 0 {
                if startsNewParagraph(i) {
                    text += "\n\n"
                } else if text.hasSuffix("-"), let first = piece.first, first.isLowercase,
                          !hyphenatedWords.contains(normalizedWord(lastWord(of: text) + firstWord(of: piece))) {
                    // "impa-" + "tience" -> "impatience". Not always right ("Cross-roads"), so it gets flagged.
                    text.removeLast()
                    for id in rows[i - 1].ids {
                        if var r = result.lineRanges[id], r.length > 0 { r.length -= 1; result.lineRanges[id] = r }
                    }
                    let ns = text as NSString
                    let ws = ns.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards)
                    joinStart = ws.location == NSNotFound ? 0 : ws.location + 1
                } else if text.hasSuffix("-") && piece.first?.isLowercase == true {
                    // The page prints this word with a hyphen elsewhere: keep it and join without a space.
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
            if row.confidence < lowConfidenceThreshold {
                result.lowConfidenceRanges.append(range)
            } else {
                result.lowConfidenceRanges += suspectCharacters(in: piece).map { NSRange(location: start + $0.location, length: $0.length) }
            }

            if let joinStart {
                let word = firstWord(of: piece)
                let letters = String(word.reversed().drop { !$0.isLetter }.reversed())   // "ous," -> "ous"
                let end = start + (letters as NSString).length
                result.hyphenJoinRanges.append(NSRange(location: joinStart, length: end - joinStart))
            }
        }

        result.text = text
        return result
    }

    // MARK: - Helpers

    /// "—¿A la matrona?", "– Yes," or "-Sí" (a dash Vision read as a hyphen): a line that opens a speech.
    /// A hyphen only counts before a capital letter or an opening ¿ or ¡, so a word split across lines
    /// doesn't match.
    static func opensWithDialogueDash(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let first = t.first else { return false }
        if first == "\u{2014}" || first == "\u{2015}" { return true }   // em dash, horizontal bar
        guard first == "-" || first == "\u{2013}" else { return false }
        let next = t.dropFirst().first { !$0.isWhitespace }
        return next.map { $0.isUppercase || $0 == "¿" || $0 == "¡" || $0 == "«" } ?? false
    }

    private static func firstWord(of s: String) -> String { String(s.prefix { !$0.isWhitespace }) }

    private static func lastWord(of s: String) -> String {
        String(s.reversed().prefix { !$0.isWhitespace }.reversed())
    }

    /// Lowercased, without surrounding quotes or punctuation: "'Cross-roads," -> "cross-roads".
    private static func normalizedWord<S: StringProtocol>(_ s: S) -> String {
        let isWordChar: (Character) -> Bool = { $0.isLetter || $0 == "-" }
        return String(s.drop { !isWordChar($0) }.reversed().drop { !isWordChar($0) }.reversed()).lowercased()
    }

    /// Characters that are probably misreadings. A word that starts with an accented or other
    /// non-ASCII letter directly followed by a capital ("ạThe") is nearly always an opening quote
    /// read as a letter. Reflow doesn't guess what it should be; it flags it for the user.
    static func suspectCharacters(in s: String) -> [NSRange] {
        var found: [NSRange] = []
        var previous: Character? = nil
        var index = s.startIndex
        while index < s.endIndex {
            let c = s[index]
            let next = s.index(after: index)
            if previous.map({ $0.isWhitespace || "'\"‘“(".contains($0) }) ?? true,
               c.isLetter, !c.isASCII, next < s.endIndex, s[next].isUppercase {
                found.append(NSRange(index..<next, in: s))
            }
            previous = c
            index = next
        }
        return found
    }
}
