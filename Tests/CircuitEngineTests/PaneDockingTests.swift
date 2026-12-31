import AppKit
import CircuitCore
import Testing
@testable import BreadboardStudioApp

@Suite struct PaneGeometryTests {
    private let area = CGRect(x: 100, y: 50, width: 800, height: 600)
    private let size = CGSize(width: 200, height: 100)

    @Test func dropsSnapToNearbyEdges() {
        let position = PaneGeometry.position(of: CGPoint(x: 110, y: 540), size: size, in: area)
        #expect(position == PanePosition(x: 0, y: 1))
        #expect(PaneGeometry.frame(position, size: size, in: area) == CGRect(x: 100, y: 550, width: 200, height: 100))
    }

    @Test func staysOnScreenWhenTheWindowShrinks() {
        let position = PaneGeometry.position(of: CGPoint(x: 500, y: 300), size: size, in: area)
        let small = CGRect(x: 0, y: 0, width: 260, height: 160)
        #expect(small.contains(PaneGeometry.frame(position, size: size, in: small)))
        let tiny = CGRect(x: 0, y: 0, width: 120, height: 80)
        #expect(PaneGeometry.frame(position, size: size, in: tiny) == tiny)
    }

    @Test(arguments: [
        (CGPoint(x: 140, y: 300), PanePosition(x: 0, y: 0.5)),
        (CGPoint(x: 660, y: 300), PanePosition(x: 1, y: 0.5)),
        (CGPoint(x: 400, y: 80), PanePosition(x: 0.5, y: 0)),
        (CGPoint(x: 400, y: 500), PanePosition(x: 0.5, y: 1)),
    ])
    func minimisedBarGoesToTheClosestEdge(origin: CGPoint, expected: PanePosition) {
        let pane = CGRect(origin: origin, size: size)
        let position = PaneGeometry.minimisedPosition(of: pane, barSize: CGSize(width: 200, height: 36), in: area)
        if expected.x == 0.5 { #expect(position.y == expected.y) } else { #expect(position.x == expected.x) }
    }

    @Test func lostWindowsComeBackOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let kept = CGRect(x: 100, y: 100, width: 300, height: 200)
        #expect(PaneGeometry.onScreen(kept, screens: [screen]) == kept)
        let lost = CGRect(x: 3000, y: 100, width: 300, height: 200)
        #expect(screen.contains(PaneGeometry.onScreen(lost, screens: [screen])))
    }
}

@MainActor @Suite struct DockablePaneTests {
    private func makeDefaults() -> UserDefaults {
        let name = "PaneTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makePane(_ defaults: UserDefaults) -> DockablePane {
        DockablePane(id: "test", title: "Test", initialPosition: PanePosition(x: 0, y: 1),
                     metrics: .init(size: { CGSize(width: 290, height: 240) }),
                     defaults: defaults, onClose: {})
    }

    @Test func statePersistsAcrossLaunches() {
        let defaults = makeDefaults()
        let pane = makePane(defaults)
        pane.setMinimised(true)
        pane.setFloating(true)
        let reopened = makePane(defaults)
        #expect(reopened.isMinimised)
        #expect(reopened.isFloating)
    }

    @Test func movesBetweenTheWindowsAndLeavesNoOrphans() {
        let pane = makePane(makeDefaults())
        let content = NSView()
        pane.setContent(content)
        pane.isShown = true
        #expect(pane.surface.contentView === pane.body)

        pane.setFloating(true)
        #expect(pane.floatingWindow?.isVisible == true)
        #expect(content.window === pane.floatingWindow)
        #expect(pane.surface.isHidden)

        pane.isSuspended = true
        #expect(pane.floatingWindow?.isVisible == false)
        pane.isSuspended = false
        #expect(pane.floatingWindow?.isVisible == true)

        pane.setFloating(false)
        #expect(pane.floatingWindow == nil)
        #expect(content.isDescendant(of: pane.surface))
        #expect(!pane.surface.isHidden)
        pane.isShown = false
    }

    @Test func draggingOutTearsOffAndDraggingBackDocks() throws {
        let main = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
                            styleMask: [.titled], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        let root = FlippedView()
        main.contentView = root
        let pane = makePane(makeDefaults())
        pane.mainWindow = { main }
        pane.dockArea = { root.bounds }
        pane.onChange = { pane.surface.frame = pane.dockedFrame(in: root.bounds) }
        root.addSubview(pane.surface)
        pane.setContent(NSView())
        pane.isShown = true
        pane.surface.frame = pane.dockedFrame(in: root.bounds)
        main.orderFront(nil)
        defer {
            pane.isShown = false
            main.orderOut(nil)
        }

        func screen(_ x: CGFloat, _ y: CGFloat) -> NSPoint { main.convertPoint(toScreen: NSPoint(x: x, y: y)) }
        // Across the canvas: stays docked and snaps to the top right.
        pane.beginDrag(at: screen(20, 230))
        pane.drag(to: screen(525, 595))
        pane.endDrag(at: screen(525, 595))
        #expect(!pane.isFloating)
        #expect(pane.surface.frame.maxX == root.bounds.maxX)
        #expect(pane.surface.frame.minY == 0)

        pane.beginDrag(at: screen(530, 590))
        pane.drag(to: screen(1000, 300))
        pane.endDrag(at: screen(1000, 300))
        #expect(pane.isFloating)

        let window = try #require(pane.floatingWindow)
        let grip = NSPoint(x: window.frame.minX + 20, y: window.frame.maxY - 10)
        pane.beginDrag(at: grip)
        pane.drag(to: screen(100, 300))
        pane.endDrag(at: screen(100, 300))
        #expect(!pane.isFloating)
        #expect(pane.floatingWindow == nil)
    }

    @Test func minimisingAFloatingPaneShrinksItsWindowAndRestores() {
        let pane = makePane(makeDefaults())
        pane.setContent(NSView())
        pane.isShown = true
        pane.setFloating(true)
        let full = pane.floatingWindow?.frame
        pane.setMinimised(true)
        #expect(pane.floatingWindow?.frame.height == PaneHeaderView.height)
        #expect(pane.floatingWindow?.frame.maxY == full?.maxY)
        pane.setMinimised(false)
        #expect(pane.floatingWindow?.frame == full)
        pane.isShown = false
    }
}

@Suite struct BreadboardLinkTests {
    /// The schematic draws what the strips connect, so no part looks left unconnected.
    @Test func stripsBecomeSchematicConnections() throws {
        let document = try #require(TemplateLibrary.all.first { $0.id == "breadboard_led" }).build()
        let resistor = try #require(document.components.first { $0.label == "R1" })
        let led = try #require(document.components.first { $0.label == "LED1" })
        let joined = document.breadboardLinks().contains { link in
            let ids = [link.from, link.to].compactMap { end -> UUID? in
                if case .componentPin(let id, _) = end { return id }
                return nil
            }
            return Set(ids) == [resistor.id, led.id]
        }
        #expect(joined)
        #expect(CircuitDocument().breadboardLinks().isEmpty)
    }
}
