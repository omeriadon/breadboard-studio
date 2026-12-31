import CircuitCanvas
import CircuitCore
import CircuitEngine
import Foundation
import Testing

/// Draws pictures of the app for review. CI sets `RENDER_DIR` and uploads what lands there.
private let renderDirectory = ProcessInfo.processInfo.environment["RENDER_DIR"]

@Suite("Render snapshots", .enabled(if: renderDirectory != nil))
struct RenderSnapshotTests {
    @Test(arguments: TemplateLibrary.all.map(\.id))
    func schematics(id: String) throws {
        let template = try #require(TemplateLibrary.all.first { $0.id == id })
        let document = SchematicSheet(template.build()).document
        for dark in [false, true] {
            let data = try #require(CircuitExporter.exportPNG(
                document: document,
                scale: 2,
                isDarkMode: dark,
                showGrid: false,
                renderStyle: .schematic
            ))
            try write(data, to: "schematic/\(id)-\(dark ? "dark" : "light").png")
        }
    }

    private func write(_ data: Data, to name: String) throws {
        let url = URL(fileURLWithPath: try #require(renderDirectory)).appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
    }
}
