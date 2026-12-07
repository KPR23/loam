import UIKit
import Vision

/// Reads the text on a receipt photo, on the device: the picture never leaves the phone.
enum ReceiptTextRecognizer {
    static func lines(in image: UIImage) async throws -> [ReceiptTextLine] {
        guard let cgImage = image.cgImage else { return [] }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // Prices and product codes are not words, so the dictionary only gets in the way.
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["pl-PL", "en-US"]
            try VNImageRequestHandler(cgImage: cgImage, orientation: orientation).perform([request])
            let observations = request.results ?? []
            let slope = tilt(of: observations)
            return observations.compactMap { observation in
                observation.topCandidates(1).first.map { candidate in
                    // Level a photo taken at an angle, so a name and its price stay on one row.
                    let box = observation.boundingBox
                    return ReceiptTextLine(text: candidate.string, frame: box.offsetBy(dx: 0, dy: -slope * (box.midX - 0.5)))
                }
            }
        }.value
    }

    /// How much the text climbs from left to right: the middle one of the longer lines.
    private static func tilt(of observations: [VNRecognizedTextObservation]) -> CGFloat {
        let slopes = observations
            .filter { $0.topRight.x - $0.topLeft.x > 0.15 }
            .map { ($0.topRight.y - $0.topLeft.y) / ($0.topRight.x - $0.topLeft.x) }
            .sorted()
        return slopes.isEmpty ? 0 : slopes[slopes.count / 2]
    }
}

private extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
