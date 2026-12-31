import AppKit
import CircuitCanvas
import CircuitCore
import Testing
@testable import BreadboardStudioApp

@MainActor
@Suite struct SavedPartsAndSidebarTests {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "SavedParts-\(UUID().uuidString)/SavedParts.json")
    }

    private func resistor(_ ohms: Double) -> ComponentInstance {
        ComponentInstance(
            typeID: "resistor", label: "R7", position: GridPoint(x: 9, y: 4), rotation: .deg90,
            properties: ["resistance": .double(ohms), "blown": .bool(true)]
        )
    }

    private func makeViewModel(_ document: CircuitDocument = CircuitDocument()) -> StudioViewModel {
        let name = "BreadboardStudio.SavedPartsAndSidebarTests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = StudioSettings(defaults: defaults)
        settings.showToasts = false
        let viewModel = StudioViewModel(settings: settings, document: document)
        viewModel.savedParts = SavedPartsStore(url: temporaryFile())
        return viewModel
    }

    private func find<T: NSView>(_ view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { find($0) as [T] }
    }

    private func host(_ view: NSView, _ size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        view.frame = NSRect(origin: .zero, size: size)
        window.isReleasedWhenClosed = false
        window.contentView = view
        for _ in 0..<4 {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return window
    }

    @Test func savedPartKeepsSettingsAndDropsWhereItWas() {
        let part = SavedPart(name: "4.7k", component: resistor(4700), in: CircuitDocument())
        #expect(part.template.label.isEmpty)
        #expect(part.template.position == GridPoint(x: 0, y: 0))
        #expect(part.template.properties["blown"] == nil)
        #expect(part.template.rotation == .deg90)
        #expect(SavedPart(dragPayload: part.dragPayload) == part)
        #expect(SavedPart(dragPayload: "component:resistor") == nil)
    }

    @Test func storeSavesRenamesAndDeletesAcrossLaunches() {
        let url = temporaryFile()
        let store = SavedPartsStore(url: url)
        let first = store.add(SavedPart(name: "Pull-up", component: resistor(4700), in: CircuitDocument()))
        let second = store.add(SavedPart(name: "Pull-up", component: resistor(10_000), in: CircuitDocument()))
        #expect(second.name == "Pull-up 2")

        store.rename(id: second.id, to: "  Divider  ")
        store.rename(id: first.id, to: "   ")
        #expect(SavedPartsStore(url: url).parts.map(\.name) == ["Pull-up", "Divider"])

        store.delete(id: first.id)
        #expect(SavedPartsStore(url: url).parts.map(\.id) == [second.id])
    }

    @Test func unreadableFileIsSetAsideNotOverwritten() throws {
        let url = temporaryFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)

        let store = SavedPartsStore(url: url)
        store.add(SavedPart(name: "A", component: resistor(1), in: CircuitDocument()))

        let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(files.count == 2)
        #expect(files.contains { $0.contains("unreadable") })
    }

    @Test func savingThenPlacingInAnotherDocumentIsOneUndoStep() throws {
        let original = resistor(4700)
        let source = makeViewModel(CircuitDocument(components: [original]))
        source.savePart(componentID: original.id)
        let part = try #require(source.savedParts.parts.first)
        #expect(part.name.hasPrefix("Resistor 4.7"))

        let target = makeViewModel()
        target.addSavedPart(part, at: GridPoint(x: 2, y: 3))
        let placed = try #require(target.document.components.first)
        #expect(placed.properties["resistance"] == .double(4700))
        #expect(placed.position == GridPoint(x: 2, y: 3))
        #expect(placed.id != original.id)
        target.undo()
        #expect(target.document.components.isEmpty)
    }

    @Test func savedCustomICBringsItsDefinitionWithIt() throws {
        let inner = SubcircuitDefinition(name: "Inner", components: [resistor(100)], wires: [], pinMappings: [])
        let outer = SubcircuitDefinition(
            name: "Outer",
            components: [ComponentInstance(typeID: inner.typeID, label: "U1", position: GridPoint(x: 0, y: 0))],
            wires: [], pinMappings: []
        )
        let chip = ComponentInstance(typeID: outer.typeID, label: "U2", position: GridPoint(x: 0, y: 0))
        let part = SavedPart(name: "Chip", component: chip, in: CircuitDocument(components: [chip], subcircuits: [inner, outer]))

        let target = makeViewModel()
        target.addSavedPart(part, at: GridPoint(x: 0, y: 0))
        target.addSavedPart(part, at: GridPoint(x: 20, y: 0))
        #expect(Set(target.document.subcircuits.map(\.typeID)) == [inner.typeID, outer.typeID])
        #expect(target.document.subcircuits.count == 2)
        #expect(target.document.components.count == 2)
    }

    @Test func libraryGroupsStartClosed() throws {
        let library = ComponentLibraryPanelView(viewModel: makeViewModel())
        library.update()
        let window = host(library, NSSize(width: 260, height: 700))
        defer { window.close() }
        let table = try #require((find(library) as [NSTableView]).first)
        let labels = (0..<table.numberOfRows).compactMap {
            (table.view(atColumn: 0, row: $0, makeIfNecessary: true)?.subviews.first as? HoverRowView)?.accessibilityLabel()
        }
        #expect(!labels.isEmpty)
        #expect(labels.allSatisfy { $0.hasSuffix("collapsed") })
    }

    @Test(arguments: [220.0, 290.0, 460.0])
    func inspectorFieldsFillTheSidebar(width: Double) throws {
        let component = resistor(330)
        let viewModel = makeViewModel(CircuitDocument(components: [component]))
        viewModel.selection = CanvasSelection(componentIDs: [component.id])
        let inspector = InspectorPanelView(viewModel: viewModel)
        inspector.update()
        let window = host(SidebarContainerView([("slider.horizontal.3", "Properties", inspector)]), NSSize(width: width, height: 700))
        defer { window.close() }

        let label = try #require((find(inspector) as [CommitField]).first)
        // The sidebar, less section insets, the label column and its gap.
        #expect(abs(label.frame.width - (width - 24 - 86 - 8)) < 4, "label field is \(label.frame.width)")
    }

    @Test func sidebarKeepsPointerEventsFromTheCanvas() throws {
        final class Spy: FlippedView {
            var received = 0
            override func mouseDown(with event: NSEvent) { received += 1 }
            override func scrollWheel(with event: NSEvent) { received += 1 }
        }
        let root = Spy(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        let canvas = Spy(frame: root.bounds)
        let sidebar = SidebarContainerView([("cpu", "Empty", FlippedView())])
        sidebar.frame = NSRect(x: 6, y: 6, width: 260, height: 580)
        root.addSubview(canvas)
        root.addSubview(sidebar)

        for point in [NSPoint(x: 20, y: 540), NSPoint(x: 10, y: 40), NSPoint(x: 140, y: 300)] {
            let hit = try #require(root.hitTest(point))
            #expect(hit.isDescendant(of: sidebar), "\(point) reached \(type(of: hit))")
        }
        let outside = try #require(root.hitTest(NSPoint(x: 400, y: 300)))
        #expect(outside === canvas)

        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let scroll = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0
        ).flatMap { NSEvent(cgEvent: $0) })
        sidebar.mouseDown(with: click)
        sidebar.scrollWheel(with: scroll)
        #expect(root.received == 0)
    }
}
