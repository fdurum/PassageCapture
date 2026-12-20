import XCTest
@testable import PassageCaptureCore

/// Swipe to highlight, on the recorded Saruman page (a tilted, curved photo).
final class SwipeSelectionTests: XCTestCase {

    private var lines: [OCRLine] = []
    private var result = ReflowResult.empty

    override func setUpWithError() throws {
        lines = try Fixture.load("voice-of-saruman-p577")
        let cols = Reflow.columns(from: lines)
        result = Reflow.reflow(cols[try XCTUnwrap(Reflow.mainColumnIndex(cols))])
    }

    /// A point `fraction` of the way along line `id`, `offset` text heights below its middle.
    private func point(on id: Int, at fraction: CGFloat, offset: CGFloat = 0) -> CGPoint {
        let q = try! XCTUnwrap(lines.first { $0.id == id }?.quad)
        let left = CGPoint(x: (q.topLeft.x + q.bottomLeft.x) / 2, y: (q.topLeft.y + q.bottomLeft.y) / 2)
        let right = CGPoint(x: (q.topRight.x + q.bottomRight.x) / 2, y: (q.topRight.y + q.bottomRight.y) / 2)
        let height = q.bottomLeft.y - q.topLeft.y
        return CGPoint(x: left.x + (right.x - left.x) * fraction,
                       y: left.y + (right.y - left.y) * fraction + offset * height)
    }

    private func selected(from a: CGPoint, to b: CGPoint) -> String? {
        guard let s = SwipeSelection.spot(at: a, in: lines), let e = SwipeSelection.spot(at: b, in: lines),
              let range = SwipeSelection.range(from: s, to: e, in: result) else { return nil }
        return (result.text as NSString).substring(with: range)
    }

    func testFindsTheLineUnderTheStrokeOnATiltedPage() {
        // The page slopes down to the right, so upright boxes overlap; the tilted outlines don't.
        XCTAssertEqual(SwipeSelection.spot(at: point(on: 6, at: 0.9), in: lines)?.lineID, 6)
        XCTAssertEqual(SwipeSelection.spot(at: point(on: 9, at: 0.1), in: lines)?.lineID, 9)
        // A sloppy stroke a third of a line height off still lands on the right line.
        XCTAssertEqual(SwipeSelection.spot(at: point(on: 6, at: 0.5, offset: 0.35), in: lines)?.lineID, 6)
        XCTAssertNil(SwipeSelection.spot(at: CGPoint(x: 50, y: 50), in: lines))
    }

    func testWholeLines() {
        XCTAssertEqual(selected(from: point(on: 6, at: 0), to: point(on: 7, at: 1)),
                       "'I will come,' said Gimli. 'I wish to see him and learn if he really looks like you.'")
    }

    func testStartsAndStopsOnWholeWords() {
        // Starting mid-word and stopping mid-word still selects whole words.
        let text = selected(from: point(on: 6, at: 0.24), to: point(on: 6, at: 0.42))
        XCTAssertEqual(text?.first, "s")      // "said ..."
        XCTAssertFalse(text?.hasPrefix(" ") ?? true)
        XCTAssertFalse(text?.hasSuffix(" ") ?? true)
        XCTAssertTrue(text?.contains("Gimli") ?? false, text ?? "nil")
    }

    func testBackwardsStrokeSelectsTheSame() {
        let forward = selected(from: point(on: 8, at: 0.3), to: point(on: 10, at: 0.6))
        let backward = selected(from: point(on: 10, at: 0.6), to: point(on: 8, at: 0.3))
        XCTAssertNotNil(forward)
        XCTAssertEqual(forward, backward)
    }

    func testAcrossAParagraphBreak() throws {
        let text = try XCTUnwrap(selected(from: point(on: 5, at: 0), to: point(on: 6, at: 0.2)))
        XCTAssertTrue(text.hasPrefix("time for it.'"), text)
        XCTAssertTrue(text.contains("\n"), "should span the paragraph break: \(text)")
        XCTAssertTrue(text.hasSuffix("come,'"), text)
    }
}

/// Highlighting part of a line on the photo.
final class LineSpanTests: XCTestCase {

    /// "said Gimli and left" with word positions as Vision would give them.
    private let line = OCRLine(id: 0, text: "said Gimli and left", rect: .zero, confidence: 1, quad: nil, words: [
        .init(location: 0, length: 4, start: 0.00, end: 0.22),
        .init(location: 5, length: 5, start: 0.27, end: 0.55),
        .init(location: 11, length: 3, start: 0.60, end: 0.75),
        .init(location: 15, length: 4, start: 0.80, end: 1.00),
    ])

    func testSpanCoversOnlyTheSelectedWords() {
        let span = line.span(ofCharacters: 5, 14)   // "Gimli and"
        XCTAssertEqual(span.start, 0.27, accuracy: 0.001)
        XCTAssertEqual(span.end, 0.75, accuracy: 0.001)
    }

    func testPartOfAWordHighlightsThatWord() {
        let span = line.span(ofCharacters: 7, 8)    // the "m" of "Gimli"
        XCTAssertEqual(span.start, 0.27, accuracy: 0.001)
        XCTAssertEqual(span.end, 0.55, accuracy: 0.001)
    }

    func testWithoutWordPositionsUsesCharacterCounts() {
        let plain = OCRLine(id: 1, text: "0123456789", rect: .zero, confidence: 1)
        let span = plain.span(ofCharacters: 2, 6)
        XCTAssertEqual(span.start, 0.2, accuracy: 0.001)
        XCTAssertEqual(span.end, 0.6, accuracy: 0.001)
    }

    func testCharacterOffsetFollowsWordPositions() {
        XCTAssertEqual(line.characterOffset(at: 0.28), 5)    // start of "Gimli"
        XCTAssertEqual(line.characterOffset(at: 0.25), 5)    // the gap before "Gimli" snaps to it
        XCTAssertEqual(line.characterOffset(at: 0.56), 10)   // just past "Gimli" snaps to its end
        XCTAssertEqual(line.characterOffset(at: 0.59), 11)   // nearer "and" snaps to its start
    }
}
