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
                        lines.append(OCRLine(id: index, text: best.string, rect: rect, confidence: best.confidence))
                    }
                    continuation.resume(returning: lines)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
