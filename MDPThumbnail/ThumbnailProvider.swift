import QuickLookThumbnailing
import os

/// Finder thumbnails: embedded thumbnail for small sizes, full composite for large ones.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        do {
            let doc = try MDPDocument(url: request.fileURL)
            let maxSide = max(request.maximumSize.width, request.maximumSize.height)
            guard let image = doc.bestImage(maxPixelSize: Int((maxSide * request.scale).rounded(.up))) else {
                throw MDPError("no renderable image")
            }

            // Fit the canvas aspect ratio inside maximumSize (points).
            let k = min(request.maximumSize.width / CGFloat(doc.width), request.maximumSize.height / CGFloat(doc.height))
            let size = CGSize(width: max(1, (CGFloat(doc.width) * k).rounded()), height: max(1, (CGFloat(doc.height) * k).rounded()))

            handler(QLThumbnailReply(contextSize: size) { ctx in
                // The backing store is size × scale pixels; the clip bounds cover it whether or not
                // the CTM is pre-scaled (drawing in points here was the "quarter-size" bug).
                ctx.interpolationQuality = .high
                ctx.draw(image, in: ctx.boundingBoxOfClipPath)
                return true
            }, nil)
        } catch {
            Logger(subsystem: "io.github.areeeeeeeb.MDPQuickLook", category: "thumbnail")
                .error("\(request.fileURL.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            handler(nil, error)
        }
    }
}
