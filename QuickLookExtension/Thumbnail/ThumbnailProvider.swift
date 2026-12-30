import BreadboardQuickLook
import QuickLookThumbnailing

@objc(ThumbnailProvider)
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void
    ) {
        do {
            let preview = try BreadboardPreview(contentsOf: request.fileURL)
            let maximum = request.maximumSize
            let scale = min(maximum.width / preview.size.width, maximum.height / preview.size.height)
            let size = CGSize(
                width: max(request.minimumSize.width, preview.size.width * scale),
                height: max(request.minimumSize.height, preview.size.height * scale)
            )
            handler(QLThumbnailReply(contextSize: size, drawing: { context in
                preview.draw(in: context, rect: context.boundingBoxOfClipPath)
                return true
            }), nil)
        } catch {
            handler(nil, error)
        }
    }
}
