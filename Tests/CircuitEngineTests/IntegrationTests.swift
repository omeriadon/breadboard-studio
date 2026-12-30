import AppKit
import Testing
@testable import BreadboardStudioApp
@testable import CircuitCanvas
import CircuitCore
import CircuitEngine

@MainActor
struct IntegrationTests {
    private func circuit() -> CircuitDocument {
        let battery = ComponentInstance(typeID: "battery_9v", label: "V1", position: GridPoint(x: 0, y: 0))
        let resistor = ComponentInstance(typeID: "resistor", label: "R1", position: GridPoint(x: 20, y: 0))
        var document = CircuitDocument()
        document.components = [battery, resistor]
        let pins = document.descriptor(for: "battery_9v")!.pins
        let load = document.descriptor(for: "resistor")!.pins
        document.wires = [Wire(
            start: .componentPin(componentID: battery.id, pinID: pins[0].id),
            end: .componentPin(componentID: resistor.id, pinID: load[0].id)
        )]
        return document
    }

    @Test func electricalNetsListWiredPinsAndVoltages() throws {
        let document = circuit()
        let nets = CircuitSimulator.electricalNets(document: document)
        let wired = try #require(nets.first { !$0.wireIDs.isEmpty })
        #expect(wired.pinCount == 2)
        #expect(wired.voltage == nil)
        let solved = CircuitSimulator().solveDC(document: document)
        let live = CircuitSimulator.applyingVoltages(to: nets, snapshot: solved)
        #expect(live.allSatisfy { $0.voltage != nil })
    }

    @Test func escapeInWireModeReturnsToSelect() throws {
        let canvas = CircuitCanvasNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        var requested: CanvasTool?
        canvas.callbacks.onToolChange = { requested = $0 }
        canvas.tool = .wire
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53
        ))
        canvas.keyDown(with: escape)
        #expect(requested == .select)
    }

    /// Drives the tab strip's model without ever putting the window on screen.
    @Test func tabsOpenSwitchAndClose() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).breadboard")
        try circuit().encodeJSON().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let first = StudioViewModel()
        // Nothing from a test run goes on the local network.
        let controller = StudioWindowController(viewModel: first, liveSync: LiveSyncManager(isEnabled: false)) {}
        let root = try #require(controller.window?.contentView)

        // A lone blank tab is replaced rather than joined.
        #expect(controller.open(file))
        #expect(controller.activeViewModel === first)
        #expect(first.document.components.count == 2)

        controller.newTab()
        let second = controller.activeViewModel
        #expect(second !== first)
        root.layoutSubtreeIfNeeded()

        // A file that is already open brings its tab forward.
        #expect(controller.open(file))
        #expect(controller.activeViewModel === first)
        root.layoutSubtreeIfNeeded()

        controller.closeActiveTab()
        #expect(controller.activeViewModel === second)
        controller.closeActiveTab()
        #expect(controller.activeViewModel !== second)
        #expect(controller.activeViewModel.isUntouched)
    }
}

@Test func syncCreatesAFirstPCBBoardThatHoldsEveryFootprint() {
    var document = CircuitDocument()
    for index in 0..<14 {
        document.components.append(ComponentInstance(
            typeID: index % 5 == 0 ? "raspberry_pi_pico" : "resistor",
            label: "X\(index)",
            position: GridPoint(x: index * 4, y: 0)
        ))
    }
    // Footprints already synced without a board, so the ECO has nothing left to apply.
    PCBSyncEngine.smartSync(document: &document)

    #expect(PCBSyncEngine.createBoard(document: &document))
    let board = document.pcbBoards[0]
    #expect(document.pcbFootprints.count == 14)
    #expect(document.pcbFootprints.allSatisfy { $0.boardID == board.id })
    #expect(PCBDRCEngine.check(document: document).allSatisfy { $0.severity != .error })
    #expect(!PCBSyncEngine.createBoard(document: &document))
}
