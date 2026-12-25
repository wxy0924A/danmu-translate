import Foundation
import Vision
import CoreGraphics

struct OCRObservation: Sendable {
    let text: String
    /// Normalized to the image, UIKit top-left origin.
    let box: CGRect
    let confidence: Float
}

enum OCRServiceError: Error, LocalizedError {
    case requestFailed

    var errorDescription: String? {
        switch self {
        case .requestFailed:
            return "Vision 文字识别失败"
        }
    }
}

/// Vision `.accurate` OCR on a serial queue. The serial queue limits Vision to
/// one in-flight request and also serializes low-confidence crop rechecks.
final class OCRService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.example.danmu.ocr", qos: .userInitiated)

    func recognize(cgImage: CGImage) async throws -> [OCRObservation] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[OCRObservation], Error>) in
            queue.async {
                do {
                    let results = try self.runRecognition(on: cgImage)
                    continuation.resume(returning: results)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Crops and upscales a low-confidence line, then runs accurate OCR again.
    /// The returned box is relative to the crop, not the full frame.
    func recognizeTop(
        cgImage: CGImage,
        normalizedBox: CGRect,
        upscaleFactor: CGFloat = 2.0
    ) async throws -> OCRObservation? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<OCRObservation?, Error>) in
            queue.async {
                do {
                    let width = CGFloat(cgImage.width)
                    let height = CGFloat(cgImage.height)
                    let padX = normalizedBox.width * 0.015
                    let padY = normalizedBox.height * 0.08
                    let requested = CGRect(
                        x: (normalizedBox.minX - padX) * width,
                        y: (normalizedBox.minY - padY) * height,
                        width: (normalizedBox.width + padX * 2) * width,
                        height: (normalizedBox.height + padY * 2) * height
                    ).integral
                    let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
                    let cropRect = requested.intersection(imageBounds)
                    guard cropRect.width > 1, cropRect.height > 1,
                          let cropped = cgImage.cropping(to: cropRect)
                    else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let scaled = self.upscale(cropped, factor: upscaleFactor)
                    let results = try self.runRecognition(on: scaled)
                    let best = results.max { lhs, rhs in lhs.confidence < rhs.confidence }
                    continuation.resume(returning: best)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runRecognition(on image: CGImage) throws -> [OCRObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Correction can hallucinate words in very short danmaku; keep it off
        // and let multi-frame voting do the consistency work instead.
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        request.minimumTextHeight = 0.012

        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw OCRServiceError.requestFailed
        }

        let observations = request.results ?? []
        var output: [OCRObservation] = []
        output.reserveCapacity(observations.count)
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            guard !text.isEmpty else { continue }
            let box = observation.boundingBox
            // Vision uses bottom-left origin; convert to UIKit top-left.
            let topLeftBox = CGRect(
                x: box.minX,
                y: 1.0 - box.maxY,
                width: box.width,
                height: box.height
            )
            output.append(OCRObservation(text: text, box: topLeftBox, confidence: candidate.confidence))
        }
        return output
    }

    private func upscale(_ image: CGImage, factor: CGFloat) -> CGImage {
        let newWidth = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let newHeight = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = CGContext(
            data: nil,
            width: newWidth,
            height: newHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        return context.makeImage() ?? image
    }
}
