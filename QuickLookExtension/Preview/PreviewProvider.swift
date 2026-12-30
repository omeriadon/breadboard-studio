import BreadboardQuickLook
import QuickLookUI
import UniformTypeIdentifiers

@objc(PreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let preview = try BreadboardPreview(contentsOf: request.fileURL)
        let pdf = preview.pdf
        return QLPreviewReply(dataOfContentType: .pdf, contentSize: preview.size) { _ in pdf }
    }
}
