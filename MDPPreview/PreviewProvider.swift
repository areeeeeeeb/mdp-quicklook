import QuickLookUI
import os

/// Spacebar preview (data-based).
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        do {
            let doc = try MDPDocument(url: request.fileURL)
            let maxSide = 4096 // stays well inside extension memory limits
            guard let image = doc.bestImage(maxPixelSize: maxSide) else { throw MDPError("no renderable image") }

            // Show at canvas size (points), even when the image is the small fallback thumbnail.
            let k = min(1, CGFloat(maxSide) / CGFloat(max(doc.width, doc.height)))
            let size = CGSize(width: (CGFloat(doc.width) * k).rounded(), height: (CGFloat(doc.height) * k).rounded())
            return QLPreviewReply(contextSize: size, isBitmap: true) { ctx, _ in
                ctx.interpolationQuality = .high
                ctx.draw(image, in: ctx.boundingBoxOfClipPath)
            }
        } catch {
            Logger(subsystem: "io.github.areeeeeeeb.MDPQuickLook", category: "preview")
                .error("\(request.fileURL.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }
}
