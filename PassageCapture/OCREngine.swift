import Foundation
import CoreGraphics
import ImageIO
import Vision

/// Image loading and text recognition. Everything runs on this Mac — nothing is uploaded.
enum OCREngine {

    /// Decodes JPEG/HEIC/PNG data into an upright CGImage (applies the camera's EXIF rotation).
    static func loadImage(from data: Data, maxPixelSize: Int = 2560) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Runs Vision's accurate text recogniser and returns lines in pixel coordinates (origin top-left).
    /// `progress` is called (on a background queue) with values from 0 to 1.
    static func recognize(_ image: CGImage,
                          languageCorrection: Bool,
                          progress: (@Sendable (Double) -> Void)? = nil) async throws -> [OCRLine] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let observations = try observe(image, languageCorrection: languageCorrection, progress: progress)
                    continuation.resume(returning: lines(from: observations, imageSize: size(of: image)).map { $0.line })
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Runs Vision once, synchronously. Call from a background queue.
    static func observe(_ image: CGImage, languageCorrection: Bool,
                        progress: (@Sendable (Double) -> Void)?) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = languageCorrection
        // Let Vision work out the language, so that Spanish dialogue dashes (—), ¿, ¡ and accents are read
        // with the right character set. The list is a hint, most likely first; add others you read in.
        request.recognitionLanguages = ["en-US", "es-ES"]
        request.automaticallyDetectsLanguage = true
        request.progressHandler = { _, fraction, _ in progress?(fraction) }
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        return request.results ?? []
    }

    /// Converts Vision's observations into `OCRLine`s in pixel coordinates (origin top-left).
    /// Each line comes with the observation and candidate it was read from, for further measuring.
    static func lines(from observations: [VNRecognizedTextObservation], imageSize: CGSize)
        -> [(line: OCRLine, observation: VNRecognizedTextObservation, text: VNRecognizedText)] {
        let width = imageSize.width, height = imageSize.height
        var lines: [(line: OCRLine, observation: VNRecognizedTextObservation, text: VNRecognizedText)] = []
        for (index, observation) in observations.enumerated() {
            guard let best = observation.topCandidates(1).first else { continue }
            let box = observation.boundingBox   // normalised, origin bottom-left
            let rect = CGRect(x: box.minX * width,
                              y: (1 - box.maxY) * height,
                              width: box.width * width,
                              height: box.height * height)
            let quad = lineQuad(observation, best, rect: rect, imageSize: CGSize(width: width, height: height))
            let words = wordPositions(best, quad: quad, rect: rect, imageSize: imageSize)
            lines.append((OCRLine(id: index, text: best.string, rect: rect, confidence: best.confidence, quad: quad,
                                  words: words),
                          observation, best))
        }
        return lines
    }

    /// Where each word of the line sits along it, as fractions of the line's length, from Vision's word
    /// boxes. Empty if Vision only gives whole-line boxes (positions are then estimated from characters).
    static func wordPositions(_ text: VNRecognizedText, quad: OCRLine.Quad?, rect: CGRect,
                              imageSize: CGSize) -> [OCRLine.Word] {
        func px(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * imageSize.width, y: (1 - p.y) * imageSize.height) }
        let q = quad ?? OCRLine.Quad(topLeft: CGPoint(x: rect.minX, y: rect.minY), topRight: CGPoint(x: rect.maxX, y: rect.minY),
                                     bottomRight: CGPoint(x: rect.maxX, y: rect.maxY), bottomLeft: CGPoint(x: rect.minX, y: rect.maxY))
        let left = CGPoint(x: (q.topLeft.x + q.bottomLeft.x) / 2, y: (q.topLeft.y + q.bottomLeft.y) / 2)
        let right = CGPoint(x: (q.topRight.x + q.bottomRight.x) / 2, y: (q.topRight.y + q.bottomRight.y) / 2)
        let dx = right.x - left.x, dy = right.y - left.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 1 else { return [] }

        let string = text.string
        var ranges: [Range<String.Index>] = []
        string.enumerateSubstrings(in: string.startIndex..<string.endIndex, options: .byWords) { _, range, _, _ in
            ranges.append(range)
        }
        var words: [OCRLine.Word] = []
        for range in ranges {
            guard let box = try? text.boundingBox(for: range) else { continue }
            let ts = [box.topLeft, box.topRight, box.bottomRight, box.bottomLeft].map { corner -> CGFloat in
                let p = px(corner)
                return ((p.x - left.x) * dx + (p.y - left.y) * dy) / lengthSquared
            }
            let start = max(0, ts.min()!), end = min(1, ts.max()!)
            // Some Vision versions return the whole line's box for every word; that says nothing.
            if ranges.count > 1 && end - start > 0.8 { return [] }
            let ns = NSRange(range, in: string)
            words.append(OCRLine.Word(location: ns.location, length: ns.length, start: start, end: end))
        }
        return words
    }

    static func size(of image: CGImage) -> CGSize { CGSize(width: image.width, height: image.height) }

    /// The line's tilted outline in pixels (origin top-left), so Reflow can measure along the page
    /// rather than the photo. Uses Vision's own corners when they are tilted. If they come back as an
    /// upright box, the slant is worked out from the first and last words instead: each word's box is
    /// short, so its centre sits on the line even when the whole line's box is much taller than the text.
    static func lineQuad(_ observation: VNRecognizedTextObservation, _ text: VNRecognizedText,
                                 rect: CGRect, imageSize: CGSize) -> OCRLine.Quad? {
        func px(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * imageSize.width, y: (1 - p.y) * imageSize.height) }

        let tl = px(observation.topLeft), tr = px(observation.topRight)
        let br = px(observation.bottomRight), bl = px(observation.bottomLeft)
        if abs(tr.y - tl.y) > 0.5 || abs(br.y - bl.y) > 0.5 {
            return OCRLine.Quad(topLeft: tl, topRight: tr, bottomRight: br, bottomLeft: bl)
        }

        let string = text.string
        var words: [Range<String.Index>] = []
        string.enumerateSubstrings(in: string.startIndex..<string.endIndex, options: .byWords) { _, range, _, _ in
            words.append(range)
        }
        guard let firstRange = words.first, let lastRange = words.last, words.count >= 2,
              let first = try? text.boundingBox(for: firstRange)?.boundingBox,
              let last = try? text.boundingBox(for: lastRange)?.boundingBox else { return nil }

        func pixelRect(_ b: CGRect) -> CGRect {
            CGRect(x: b.minX * imageSize.width, y: (1 - b.maxY) * imageSize.height,
                   width: b.width * imageSize.width, height: b.height * imageSize.height)
        }
        let a = pixelRect(first), b = pixelRect(last)
        guard b.midX - a.midX > 1 else { return nil }
        let slope = (b.midY - a.midY) / (b.midX - a.midX)
        // A word's upright box is taller than its text by about width × slope.
        let textHeight = max(0.3 * min(a.height, b.height),
                             min(a.height - a.width * abs(slope), b.height - b.width * abs(slope)))
        func centre(_ x: CGFloat) -> CGFloat { a.midY + slope * (x - a.midX) }
        let half = textHeight / 2
        return OCRLine.Quad(topLeft: CGPoint(x: rect.minX, y: centre(rect.minX) - half),
                            topRight: CGPoint(x: rect.maxX, y: centre(rect.maxX) - half),
                            bottomRight: CGPoint(x: rect.maxX, y: centre(rect.maxX) + half),
                            bottomLeft: CGPoint(x: rect.minX, y: centre(rect.minX) + half))
    }
}
