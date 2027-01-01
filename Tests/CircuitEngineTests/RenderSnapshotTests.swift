import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import Foundation
import Testing
@testable import BreadboardStudioApp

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

    /// Parts whose labels have crowded one another before.
    @Test(arguments: ["ic_74hc595", "ic_74hc161", "dip_switch_4", "led_bar_graph", "rgb_led", "regulator_lm7805", "regulator_lm317", "n_mosfet"])
    func parts(typeID: String) throws {
        let descriptor = try #require(ComponentCatalog.shared.descriptor(for: typeID))
        let document = CircuitDocument(components: [ComponentInstance(
            typeID: typeID,
            label: "\(descriptor.shortPrefix)1",
            position: GridPoint(x: 4, y: 4),
            properties: descriptor.defaultPropertyMap
        )])
        for style in [ComponentRenderStyle.physical, .schematic] {
            let data = try #require(CircuitExporter.exportPNG(
                document: document,
                scale: 4,
                showGrid: false,
                renderStyle: style
            ))
            try write(data, to: "parts/\(typeID)-\(style == .schematic ? "schematic" : "board").png")
        }
    }

    /// The window's own views, as laid out. Glass does not composite offscreen.
    @MainActor
    @Test func window() async throws {
        let viewModel = StudioViewModel()
        let defaults = try #require(UserDefaults(suiteName: "render.\(UUID().uuidString)"))
        let controller = StudioWindowController(
            viewModel: viewModel, liveSync: LiveSyncManager(isEnabled: false), paneDefaults: defaults
        ) {}
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1380, height: 860))
        let root = try #require(window.contentView)
        func capture(_ view: NSView, to name: String) async throws {
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(100))
                root.layoutSubtreeIfNeeded()
            }
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try write(data, to: "window/\(name).png")
        }

        viewModel.setSimulating(true)
        try await capture(root, to: "simulating")
        viewModel.showCircuitAnalyzerPane = true
        try await capture(controller.analyzerPane.body, to: "analyzer")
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
