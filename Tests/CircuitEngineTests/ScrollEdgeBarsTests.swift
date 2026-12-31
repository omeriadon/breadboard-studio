import AppKit
import XCTest
@testable import BreadboardStudioApp

@MainActor
final class ScrollEdgeBarsTests: XCTestCase {
    private func pumpLayout(in window: NSWindow) {
        for _ in 0..<5 {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
    }

    func testSafeAreaBarsInsetScrollViewAndKeepTopRowBelowTopBar() {
        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.heightAnchor.constraint(equalToConstant: 64).isActive = true

        let bottomBar = NSView()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let document = FlippedView(frame: NSRect(x: 0, y: 0, width: 260, height: 1200))
        let scroll = EdgeScrollView()
        scroll.documentView = document
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true

        let page = TestScrollEdgePage(scroll: scroll, top: topBar, bottom: bottomBar)
        let sidebar = SidebarContainerView([
            (symbol: "cpu", title: "Components", view: page),
            (symbol: "list.bullet", title: "Outline", view: nil),
        ])

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 500),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        sidebar.frame = NSRect(x: 0, y: 0, width: 260, height: 500)
        window.contentView = sidebar
        pumpLayout(in: window)

        // Scroll view must fill the entire sidebar height so content scrolls behind the bars.
        XCTAssertEqual(scroll.bounds.height, 500, accuracy: 2)

        // Top bar and bottom bar must keep their exact intrinsic heights (no stretching or clipping).
        XCTAssertEqual(topBar.bounds.height, 64, accuracy: 1)
        XCTAssertEqual(bottomBar.bounds.height, 44, accuracy: 1)

        // Scroll view contentInsets must account for the top bar (+ tab strip on macOS 26+) and bottom bar.
        if #available(macOS 26.0, *) {
            XCTAssertGreaterThan(scroll.contentInsets.top, 64 + 16,
                                 "Top content inset should include both tab strip and top bar, got \(scroll.contentInsets.top)")
            XCTAssertLessThan(scroll.contentInsets.top, 64 + 80,
                              "Top content inset should not be doubled, got \(scroll.contentInsets.top)")
        } else {
            XCTAssertEqual(scroll.contentInsets.top, 64, accuracy: 2)
        }
        XCTAssertEqual(scroll.contentInsets.bottom, 44, accuracy: 2)

        // At rest, scroll position must sit at -contentInsets.top so the first row starts below the top bar.
        XCTAssertEqual(scroll.contentView.bounds.minY, -scroll.contentInsets.top, accuracy: 1)

        // The fade starts at the sidebar's top edge and is over at the pinned controls' lower edge.
        guard let fade = scroll.layer?.mask as? CAGradientLayer, let stops = fade.locations else {
            return XCTFail("no fade")
        }
        XCTAssertEqual(stops.first?.doubleValue, 0)
        let topBarEdge = topBar.convert(topBar.bounds, to: sidebar)
        let fromTop = sidebar.bounds.maxY - topBarEdge.minY
        XCTAssertEqual(stops[2].doubleValue * 500, Double(sidebar.isFlipped ? topBarEdge.maxY : fromTop), accuracy: 1)
    }

    func testDynamicBarVisibilityUpdatesSafeAreaInsets() {
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let banner = NSView()
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.heightAnchor.constraint(equalToConstant: 30).isActive = true
        banner.isHidden = true

        let topStack = UI.column([header, banner], spacing: 0)

        let document = FlippedView(frame: NSRect(x: 0, y: 0, width: 260, height: 1200))
        let scroll = EdgeScrollView()
        scroll.documentView = document
        scroll.drawsBackground = false

        let barsView = ScrollEdgeBarsView(scroll: scroll, top: topStack)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 500),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        barsView.frame = NSRect(x: 0, y: 0, width: 260, height: 500)
        window.contentView = barsView
        pumpLayout(in: window)

        XCTAssertEqual(scroll.contentInsets.top, 40, accuracy: 2)

        banner.isHidden = false
        topStack.needsUpdateConstraints = true
        pumpLayout(in: window)

        XCTAssertEqual(scroll.contentInsets.top, 70, accuracy: 2)
    }
}

private final class TestScrollEdgePage: FlippedView, ScrollEdgeExtending {
    init(scroll: NSScrollView, top: NSView, bottom: NSView?) {
        super.init(frame: .zero)
        UI.pin(ScrollEdgeBarsView(scroll: scroll, top: top, bottom: bottom), to: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
