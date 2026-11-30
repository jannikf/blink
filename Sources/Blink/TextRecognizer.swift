import Cocoa
@preconcurrency import Vision

/// On-device OCR via Vision. Prefers Danish and English, plus other common European languages.
enum TextRecognizer {
    static func recognize(_ image: CGImage) async throws -> String {
        // Synchronous request on a background task: there is exactly one exit path, so we can
        // never resume a continuation twice (a completion handler *and* a thrown error would crash).
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let preferred = ["da-DK", "en-US", "de-DE", "sv-SE", "nb-NO"]
            if let supported = try? request.supportedRecognitionLanguages() {
                let langs = preferred.filter { supported.contains($0) }
                if !langs.isEmpty { request.recognitionLanguages = langs }
            }
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        }.value
    }
}
