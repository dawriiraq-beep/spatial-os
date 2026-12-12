import Foundation
import NaturalLanguage
@preconcurrency import Vision

/// On-device image understanding (works offline, no API key): OCR (Arabic + English) and scene
/// classification through Apple Vision.
enum LocalVisionAnalyzer {
    struct Label: Sendable {
        let name: String
        let confidence: Float
    }

    static func recognizeText(in jpeg: Data) async -> [String] {
        await Task.detached(priority: .userInitiated) { () -> [String] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            if let supported = try? request.supportedRecognitionLanguages() {
                let wanted = ["ar-SA", "ar", "en-US"]
                let chosen = wanted.filter { supported.contains($0) }
                if !chosen.isEmpty { request.recognitionLanguages = chosen }
            }
            let handler = VNImageRequestHandler(data: jpeg, options: [:])
            guard (try? handler.perform([request])) != nil else { return [] }
            let observations = request.results ?? []
            // Reading order: top → bottom, then left → right.
            let ordered = observations.sorted {
                abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.02
                    ? $0.boundingBox.midY > $1.boundingBox.midY
                    : $0.boundingBox.minX < $1.boundingBox.minX
            }
            return ordered.compactMap { $0.topCandidates(1).first?.string }.filter { !$0.isEmpty }
        }.value
    }

    static func classify(_ jpeg: Data, limit: Int = 6) async -> [Label] {
        await Task.detached(priority: .userInitiated) { () -> [Label] in
            let request = VNClassifyImageRequest()
            let handler = VNImageRequestHandler(data: jpeg, options: [:])
            guard (try? handler.perform([request])) != nil else { return [] }
            let results = (request.results ?? [])
                .filter { $0.confidence > 0.22 && !$0.identifier.isEmpty }
                .sorted { $0.confidence > $1.confidence }
                .prefix(limit)
            return results.map { Label(name: $0.identifier.replacingOccurrences(of: "_", with: " "), confidence: $0.confidence) }
        }.value
    }

    /// Dominant language of `text` ("ar", "en", …).
    static func dominantLanguage(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue
    }
}
