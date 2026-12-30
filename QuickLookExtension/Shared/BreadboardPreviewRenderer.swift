import CircuitCanvas
import CircuitCore
import CoreGraphics
import Foundation

/// A `.breadboard` file rendered to a one-page vector PDF, shared by both Quick Look extensions.
public struct BreadboardPreview: Sendable {
    public let pdf: Data
    public let size: CGSize

    private static let lock = NSLock()

    public init(contentsOf url: URL) throws {
        let document = try CircuitDocument.decodeJSON(Data(contentsOf: url))

        // The renderer shares font caches, and Quick Look may run requests concurrently.
        let data = Self.lock.withLock { CircuitExporter.exportPDF(document: document) }
        guard let data, let page = Self.page(in: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        pdf = data
        size = page.getBoxRect(.mediaBox).size
    }

    /// Draws the circuit aspect-fitted and centred in `rect`.
    public func draw(in context: CGContext, rect: CGRect) {
        guard let page = Self.page(in: pdf), size.width > 0, size.height > 0 else { return }
        let scale = min(rect.width / size.width, rect.height / size.height)
        context.saveGState()
        context.translateBy(
            x: rect.midX - size.width * scale / 2,
            y: rect.midY - size.height * scale / 2
        )
        context.scaleBy(x: scale, y: scale)
        context.drawPDFPage(page)
        context.restoreGState()
    }

    private static func page(in data: Data) -> CGPDFPage? {
        CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)?.page(at: 1)
    }
}
