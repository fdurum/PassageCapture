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
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = languageCorrection
                // Naming the language is faster than automatic detection. Add others here if you read in them.
                request.recognitionLanguages = ["en-US"]
                request.automaticallyDetectsLanguage = false
                request.progressHandler = { _, fraction, _ in progress?(fraction) }

                let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
                do {
                    try handler.perform([request])
                    let width = CGFloat(image.width), height = CGFloat(image.height)
                    var lines: [OCRLine] = []
                    for (index, observation) in (request.results ?? []).enumerated() {
                        guard let best = observation.topCandidates(1).first else { continue }
                        let box = observation.boundingBox   // normalised, origin bottom-left
                        let rect = CGRect(x: box.minX * width,
                                          y: (1 - box.maxY) * height,
                                          width: box.width * width,
                                          height: box.height * height)
                        let quad = lineQuad(observation, best, rect: rect, imageSize: CGSize(width: width, height: height))
                        lines.append(OCRLine(id: index, text: best.string, rect: rect, confidence: best.confidence, quad: quad))
                    }
                    continuation.resume(returning: lines)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The line's tilted outline in pixels (origin top-left), so Reflow can measure along the page
    /// rather than the photo. Uses Vision's own corners when they are tilted. If they come back as an
    /// upright box, the slant is worked out from the first and last words instead: each word's box is
    /// short, so its centre sits on the line even when the whole line's box is much taller than the text.
    private static func lineQuad(_ observation: VNRecognizedTextObservation, _ text: VNRecognizedText,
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
