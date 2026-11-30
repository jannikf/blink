import Cocoa
@preconcurrency import Vision

/// On-device OCR via Vision. Prefers Danish and English, plus other common European languages.
enum TextRecognizer {
    /// macOS prepares the text-recognition models the first time an app uses them: ~25 s for
    /// the base model and another ~12 s for the language models, once per app build (cached
    /// afterwards). Warm both up at launch with real Danish and English text — a blank image
    /// only loads the base model, which left the first real text capture taking 13 s.
    static func prewarm() {
        Task.detached(priority: .utility) {
            guard let image = sampleText() else { return }
            let start = Date()
            let text = (try? await recognize(image)) ?? ""
            Logger.shared.log(String(format: "Text recognition ready (warm-up %.1f s, read \"%@\")",
                                     Date().timeIntervalSince(start), String(text.prefix(30))))
        }
    }

    private static func sampleText() -> CGImage? {
        let width = 1100, height = 140
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let text = NSAttributedString(string: "Kære kollega — the quick brown fox, mødet er på torsdag kl. 14.30.",
                                      attributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
        let line = CTLineCreateWithAttributedString(text)
        ctx.textPosition = CGPoint(x: 20, y: 55)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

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
