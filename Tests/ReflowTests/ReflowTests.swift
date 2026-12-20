import XCTest
@testable import PassageCaptureCore

final class ReflowTests: XCTestCase {

    // MARK: - Recorded page: "The Voice of Saruman", p. 577, photographed on a curved, tilted page

    func testSarumanPageParagraphs() throws {
        let result = try reflowMainColumn(of: Fixture.load("voice-of-saruman-p577"))
        XCTAssertEqual(paragraphs(result.text), [
            "THE VOICE OF SARUMAN",
            "\"Do you indeed?' said Gandalf. 'Well, I do not. I have now a last task to do before I go: I must pay Saruman a farewell visit. Dangerous, and probably useless; out it must be done. Those of you who wish may come with me - but beware. And do not jest! This is not the time for it.'",
            "'I will come,' said Gimli. 'I wish to see him and learn if he really looks like you.'",
            "'And how will you learn that, Master Dwarf?' said Gandalf. 'Saruman could look like me in your eyes, if it suited his purpose with you. And are you yet wise enough to detect all his counterfeits? Well, we shall see, perhaps. He may be shy of showing himself before many different eyes together. But I have ordered all the Ents to remove themselves from sight, so perhaps we shall persuade him to come out?",
            "'What's the danger?' asked Pippin. 'Will he shoot at us, and pour fire out of the windows; or can he put a spell on us from a distance?",
            "\u{1EA1}The last is most likely, if you ride to his door with a light heart, said Gandalf. 'But there is no knowing what he can do, or may choose to try. A wild beast cornered is not safe to approach. And Saruman has powers you do not guess. Beware of his voice!'",
            "They came now to the foot of Orthanc. It was black, and the rock gleamed as if it were wet. The many faces of the stone had sharp edges as though they had been newly chiselled. A few scorings, and small flake-like splinters near the base, were all the marks that it bore of the fury of the Ents.",
            "On the eastern side, in the angle of two piers, there was a great door, high above the ground; and over it was a shuttered window, opening upon a balcony hedged with iron bars. Up to the threshold of the door there mounted a flight of twenty-seven broad stairs, hewn by",
            // The photo cuts off the bottom of the page: these are the right-hand ends of the last three
            // lines. They are kept in reading order, each on its own, rather than glued onto "hewn by".
            "black stone. This was the only entrance",
            "ith deep embrasures in",
            "er faces",
        ])
    }

    func testSarumanPageDoesNotDependOnExactBoxHeights() throws {
        // The fixture's line heights are estimates. Vision's real boxes may be shorter or taller, and the
        // paragraphs should come out the same either way.
        let lines = try Fixture.load("voice-of-saruman-p577")
        let expected = paragraphs(try reflowMainColumn(of: lines).text)
        for scale in [0.75, 1.3] as [CGFloat] {
            let scaled = lines.map { line -> OCRLine in
                var line = line
                guard var q = line.quad else { return line }
                func stretch(_ top: inout CGPoint, _ bottom: inout CGPoint) {
                    let mid = CGPoint(x: (top.x + bottom.x) / 2, y: (top.y + bottom.y) / 2)
                    top = CGPoint(x: mid.x + (top.x - mid.x) * scale, y: mid.y + (top.y - mid.y) * scale)
                    bottom = CGPoint(x: mid.x + (bottom.x - mid.x) * scale, y: mid.y + (bottom.y - mid.y) * scale)
                }
                stretch(&q.topLeft, &q.bottomLeft)
                stretch(&q.topRight, &q.bottomRight)
                line.quad = q
                return line
            }
            XCTAssertEqual(paragraphs(try reflowMainColumn(of: scaled).text), expected, "heights × \(scale)")
        }
    }

    func testSarumanPageKeepsEveryLineInReadingOrder() throws {
        let lines = try Fixture.load("voice-of-saruman-p577")
        let result = try reflowMainColumn(of: lines)
        XCTAssertEqual(result.lineIDsInOrder, lines.map(\.id))
        let ns = result.text as NSString
        for line in lines where !line.text.hasSuffix("-") {
            let range = try XCTUnwrap(result.lineRanges[line.id], "no range for line \(line.id)")
            XCTAssertEqual(ns.substring(with: range), line.text, "line \(line.id)")
        }
    }

    func testSarumanPageHyphenJoins() throws {
        let result = try reflowMainColumn(of: Fixture.load("voice-of-saruman-p577"))
        let ns = result.text as NSString
        XCTAssertEqual(result.hyphenJoinRanges.map { ns.substring(with: $0) }, ["Dangerous", "'Saruman"])
    }

    func testSarumanPageFlagsStrayCharacterBeforeQuote() throws {
        // Vision read the opening quote of "'The last is most likely" as "ạ". Reflow can't know what it
        // should be, so it flags it for the user rather than guessing.
        let result = try reflowMainColumn(of: Fixture.load("voice-of-saruman-p577"))
        let ns = result.text as NSString
        XCTAssertEqual(result.lowConfidenceRanges.map { ns.substring(with: $0) }, ["\u{1EA1}"])
    }

    // MARK: - Hyphens and dashes

    func testHyphenatedCompoundAtLineEndIsJoinedAndFlagged() {
        // "Cross-roads" split at the hyphen looks exactly like "impa-tience", so the hyphen is removed
        // and the join is flagged for the user to check.
        let result = Reflow.reflow(column([
            line(0, "were plodding along. As soon as the great Cross-", y: 100),
            line(1, "roads had been passed, the weight of it", y: 150, width: 700),
        ]))
        XCTAssertEqual(result.text, "were plodding along. As soon as the great Crossroads had been passed, the weight of it")
        let ns = result.text as NSString
        XCTAssertEqual(result.hyphenJoinRanges.map { ns.substring(with: $0) }, ["Crossroads"])
    }

    func testHyphenatedCompoundKeepsHyphenWhenPageSpellsItThatWay() {
        // If the same page prints "cross-roads" in the middle of a line, the hyphen is real.
        let result = Reflow.reflow(column([
            line(0, "They came at last to the cross-roads and halted. The great Cross-", y: 100),
            line(1, "roads had been passed, the weight of it", y: 150, width: 700),
        ]))
        XCTAssertEqual(result.text, "They came at last to the cross-roads and halted. The great Cross-roads had been passed, the weight of it")
        XCTAssertEqual(result.hyphenJoinRanges, [])
    }

    func testWordSplitAtLineEndIsJoined() {
        let result = Reflow.reflow(column([
            line(0, "he said with growing impa-", y: 100),
            line(1, "tience in his voice, and walked on", y: 150, width: 700),
        ]))
        XCTAssertEqual(result.text, "he said with growing impatience in his voice, and walked on")
        XCTAssertEqual(result.hyphenJoinRanges.count, 1)
    }

    func testDashAtLineEndJoinsWithoutSpace() {
        let result = Reflow.reflow(column([
            line(0, "come with me if you will \u{2013}", y: 100),
            line(1, "but beware, and do not jest", y: 150, width: 700),
        ]))
        XCTAssertEqual(result.text, "come with me if you will \u{2013}but beware, and do not jest")
    }

    // MARK: - Paragraph rules on a flat page (boxes only, as before quads existed)

    func testFlatPageWithoutQuads() {
        let lines = [
            line(0, "CHAPTER EIGHT", x: 350, y: 40, width: 300, quad: false),
            line(1, "It was a bright cold day in April, and the", x: 140, y: 120, width: 860, quad: false),
            line(2, "clocks were striking thirteen.", x: 100, y: 170, width: 420, quad: false),
            line(3, "The hallway smelt of boiled cabbage and old", x: 140, y: 220, width: 860, quad: false),
            line(4, "rag mats. At one end of it a coloured poster", x: 100, y: 270, width: 900, quad: false),
            line(5, "had been tacked to the wall", x: 100, y: 320, width: 900, quad: false),
            line(6, "Outside, even through the shut window-pane,", x: 100, y: 430, width: 900, quad: false),
            line(7, "the world looked cold.", x: 100, y: 480, width: 400, quad: false),
        ]
        XCTAssertEqual(paragraphs(Reflow.reflow(column(lines)).text), [
            "CHAPTER EIGHT",
            "It was a bright cold day in April, and the clocks were striking thirteen.",
            "The hallway smelt of boiled cabbage and old rag mats. At one end of it a coloured poster had been tacked to the wall",
            "Outside, even through the shut window-pane, the world looked cold.",
        ])
    }

    func testPiecesOfOneLineAreMergedLeftToRight() {
        let result = Reflow.reflow(column([
            line(1, "the rest of the line.", x: 520, y: 100, width: 480),
            line(0, "Vision split this line into", x: 100, y: 102, width: 400),
            line(2, "And the next line.", x: 100, y: 150, width: 900),
        ]))
        XCTAssertEqual(result.text, "Vision split this line into the rest of the line. And the next line.")
        XCTAssertEqual(result.lineIDsInOrder, [0, 1, 2])
    }

    // MARK: - Spanish dialogue (from a photo of "Delito", p. 187)

    func testDialogueDashAfterASentenceStartsAParagraph() {
        let result = Reflow.reflow(column([
            line(0, "\u{2014}\u{00BF}Cree que su hermana acceder\u{00ED}a a denunciar a esa mujer?", x: 140, y: 100, width: 860),
            line(1, "\u{2014}\u{00BF}A la matrona?", x: 140, y: 150, width: 280),
            line(2, "\u{2014}S\u{00ED}. Ser\u{00ED}a maravilloso que interpusiera una denuncia contra", x: 140, y: 200, width: 860),
            line(3, "ella, nos ayudar\u{00ED}a mucho en el caso.", x: 100, y: 250, width: 600),
        ]))
        XCTAssertEqual(paragraphs(result.text), [
            "\u{2014}\u{00BF}Cree que su hermana acceder\u{00ED}a a denunciar a esa mujer?",
            "\u{2014}\u{00BF}A la matrona?",
            "\u{2014}S\u{00ED}. Ser\u{00ED}a maravilloso que interpusiera una denuncia contra ella, nos ayudar\u{00ED}a mucho en el caso.",
        ])
    }

    func testDashInsideASentenceDoesNotBreak() {
        // "—promete Santi—" continues the sentence on the line before, which doesn't end a sentence.
        let result = Reflow.reflow(column([
            line(0, "\u{2014}Lo intentar\u{00E9} y luego ya veremos lo que pasa con todo esto", x: 140, y: 100, width: 860),
            line(1, "\u{2014}promete Santi\u{2014}. Ha estado a punto de matarla.", x: 100, y: 150, width: 900),
        ]))
        XCTAssertEqual(paragraphs(result.text).count, 1)
    }

    func testHyphenReadForADialogueDash() {
        XCTAssertTrue(Reflow.opensWithDialogueDash("-S\u{00ED}. Ser\u{00ED}a maravilloso"))
        XCTAssertTrue(Reflow.opensWithDialogueDash("-\u{00BF}A la matrona?"))
        XCTAssertFalse(Reflow.opensWithDialogueDash("-tience in his voice"))
        XCTAssertFalse(Reflow.opensWithDialogueDash("Santi necesita pensar"))
    }

    func testShortLastLineWithLooseBoxIsNotANewParagraph() {
        // Vision often returns a single word with a taller box than the lines above it.
        let result = Reflow.reflow(column([
            line(0, "Santi necesita pensar r\u{00E1}pido. No puede dejar que se vayan, no,", x: 100, y: 100, width: 900),
            line(1, "todav\u{00ED}a.", x: 100, y: 142, width: 120, height: 62, quad: false),
            line(2, "\u{2014}Acomp\u{00E1}\u{00F1}enme cinco minutos a por un caf\u{00E9}, venga, les invi-", x: 140, y: 200, width: 860),
        ]))
        XCTAssertEqual(paragraphs(result.text).first, "Santi necesita pensar r\u{00E1}pido. No puede dejar que se vayan, no, todav\u{00ED}a.")
    }

    // MARK: - Helpers

    private func reflowMainColumn(of lines: [OCRLine]) throws -> ReflowResult {
        let cols = Reflow.columns(from: lines)
        let main = try XCTUnwrap(Reflow.mainColumnIndex(cols))
        return Reflow.reflow(cols[main])
    }

    private func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
    }

    private func column(_ lines: [OCRLine]) -> Reflow.Column {
        Reflow.Column(lines: lines,
                      minX: lines.map(\.rect.minX).min() ?? 0,
                      maxX: lines.map(\.rect.maxX).max() ?? 0)
    }

    /// A line whose left end is at (x, y), `height` tall, rising or falling by `slope` per pixel.
    private func line(_ id: Int, _ text: String, x: CGFloat = 100, y: CGFloat, width: CGFloat = 900,
                      height: CGFloat = 40, slope: CGFloat = 0, quad: Bool = true) -> OCRLine {
        let q = OCRLine.Quad(topLeft: CGPoint(x: x, y: y),
                             topRight: CGPoint(x: x + width, y: y + slope * width),
                             bottomRight: CGPoint(x: x + width, y: y + slope * width + height),
                             bottomLeft: CGPoint(x: x, y: y + height))
        let ys = [q.topLeft.y, q.topRight.y, q.bottomRight.y, q.bottomLeft.y]
        let rect = CGRect(x: x, y: ys.min()!, width: width, height: ys.max()! - ys.min()!)
        return OCRLine(id: id, text: text, rect: rect, confidence: 1, quad: quad ? q : nil)
    }
}

/// Loads recorded OCR lines from `Fixtures/<name>.json`.
enum Fixture {
    private struct File: Decodable {
        struct Line: Decodable {
            var id: Int
            var text: String
            var confidence: Float
            var rect: [CGFloat]
            var quad: [[CGFloat]]?
        }
        var lines: [Line]
    }

    static func load(_ name: String) throws -> [OCRLine] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        return file.lines.map { l in
            let p = l.quad?.map { CGPoint(x: $0[0], y: $0[1]) }
            return OCRLine(id: l.id, text: l.text,
                           rect: CGRect(x: l.rect[0], y: l.rect[1], width: l.rect[2], height: l.rect[3]),
                           confidence: l.confidence,
                           quad: p.map { OCRLine.Quad(topLeft: $0[0], topRight: $0[1], bottomRight: $0[2], bottomLeft: $0[3]) })
        }
    }
}
