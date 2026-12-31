import AppKit
import CircuitCore
import CircuitEngine
import Testing
@testable import BreadboardStudioApp

@MainActor
private func allViews<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
    var found: [T] = []
    if let match = root as? T {
        found.append(match)
    }
    for child in root.subviews {
        found.append(contentsOf: allViews(type, in: child))
    }
    return found
}

@MainActor
private func studio(_ document: CircuitDocument? = nil, settings: StudioSettings? = nil) async throws -> (StudioWindowController, NSView, StudioViewModel) {
    let model = StudioViewModel(settings: settings ?? qaSettings(), document: document)
    let controller = StudioWindowController(viewModel: model, liveSync: LiveSyncManager(isEnabled: false)) {}
    let window = try #require(controller.window)
    window.setContentSize(NSSize(width: 1_200, height: 800))
    let root = try #require(window.contentView)
    for _ in 0..<3 {
        try await Task.sleep(for: .milliseconds(60))
        root.layoutSubtreeIfNeeded()
    }
    return (controller, root, model)
}

/// Every `.swift` file under one source folder, with its text.
private func sources(_ folder: String) throws -> [(String, String)] {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<4 {
        root.deleteLastPathComponent()
    }
    let directory = root.appendingPathComponent("Sources/\(folder)")
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".swift") }
    return try names.map { ($0, try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8)) }
}

@MainActor
@Suite("QA: Mac windows and panels", .serialized)
struct QAMacWindowTests {
    @Test(arguments: TemplateLibrary.all.map(\.id))
    func openingATemplateNeverStartsTheSimulation(id: String) throws {
        let template = try #require(TemplateLibrary.all.first { $0.id == id })
        let model = StudioViewModel(settings: qaSettings(), document: template.build())
        #expect(!model.isSimulating)
        model.replaceDocument(template.build(), url: nil)
        #expect(!model.isSimulating)
    }

    @Test func aNewCircuitIsNotSimulating() {
        #expect(!StudioViewModel(settings: qaSettings()).isSimulating)
    }

    @Test(arguments: [118.0, 200, 250, 290, 380])
    func inspectorNeverCollapsesBelow200Points(stored: Double) async throws {
        let settings = qaSettings()
        settings.rightSidebarWidth = stored
        let (controller, root, _) = try await studio(settings: settings)
        let inspector = try #require(allViews(InspectorPanelView.self, in: root).first)
        func check() {
            #expect(inspector.frame.width >= 200, "inspector is \(inspector.frame.width) pt wide for a stored width of \(stored)")
        }
        if stored < 200 {
            withKnownIssue("BUG: a stored sidebar width below the minimum is not clamped, so the Inspector collapses", check)
        } else {
            check()
        }
        controller.close()
    }

    @Test func visibleSidebarListsStartBelowTheirTopBars() async throws {
        let (controller, root, _) = try await studio()
        let sidebars = allViews(SidebarContainerView.self, in: root)
        #expect(sidebars.count == 2)
        for sidebar in sidebars {
            for scroll in allViews(NSScrollView.self, in: sidebar) where !scroll.isHiddenOrHasHiddenAncestor && scroll.hasVerticalScroller {
                #expect(abs(scroll.documentVisibleRect.origin.y + scroll.contentInsets.top) <= 1, "content hides under the top bar: y=\(scroll.documentVisibleRect.origin.y), inset=\(scroll.contentInsets.top)")
            }
        }
        controller.close()
    }

    @Test(arguments: [true, false])
    func hidingASidebarGivesItNoVisibleArea(left: Bool) async throws {
        let (controller, root, model) = try await studio()
        if left {
            model.showLeftSidebar = false
        } else {
            model.showRightSidebar = false
        }
        try await Task.sleep(for: .milliseconds(150))
        root.layoutSubtreeIfNeeded()
        let hidden = allViews(SidebarContainerView.self, in: root).filter(\.isHidden)
        #expect(hidden.count == 1)
        controller.close()
    }

    @Test(arguments: CanvasViewMode.allCases)
    func everyViewModeLaysOutACanvas(mode: CanvasViewMode) async throws {
        let (controller, root, model) = try await studio(TemplateLibrary.makeVoltageDivider())
        model.setViewMode(mode)
        try await Task.sleep(for: .milliseconds(150))
        root.layoutSubtreeIfNeeded()
        #expect(root.bounds.width >= 1_100)
        #expect(!model.isSimulating)
        controller.close()
    }

    @Test func everyPanelCanBeBuiltHeadlessly() {
        let model = StudioViewModel(settings: qaSettings(), document: TemplateLibrary.makeBreadboardLED())
        let panels: [NSView] = [
            ComponentLibraryPanelView(viewModel: model),
            InspectorPanelView(viewModel: model),
            OutlineNetsPanelView(frame: NSRect(x: 0, y: 0, width: 260, height: 500)),
            AIPanelView()
        ]
        for panel in panels {
            panel.frame = NSRect(x: 0, y: 0, width: 260, height: 500)
            panel.layoutSubtreeIfNeeded()
            #expect(!panel.subviews.isEmpty, "\(type(of: panel)) is empty")
        }
    }

    @Test func everyDialogCanBeBuiltHeadlessly() {
        let model = StudioViewModel(settings: qaSettings())
        #expect(WelcomeWindowController { _ in }.window != nil)
        #expect(CustomBreadboardSheetController(viewModel: model).window != nil)
        #expect(!DocumentPopoverController(viewModel: model).view.subviews.isEmpty)
        _ = DiagnosticsPopoverController()
        _ = HotkeyCheatSheetController {}
    }

    @Test(arguments: [DiagnosticSeverity.error, .warning, .info])
    func issuePillShowsOnlyForErrorsAndWarnings(severity: DiagnosticSeverity) {
        let pill = IssuePillView(frame: .zero)
        #expect(pill.isHidden)
        pill.update([SimulationDiagnostic(severity: severity, message: "m")])
        #expect(pill.isHidden == (severity == .info))
        pill.update([])
        #expect(pill.isHidden)
    }

    @Test(arguments: [BreadboardKind.full830, .half400, .mini170, .powerRail])
    func breadboardThumbnailsAreNotBlank(kind: BreadboardKind) throws {
        for isDark in [false, true] {
            let image = SchematicThumbnailRenderer.image(for: .breadboard(kind), isDark: isDark)
            #expect(try #require(distinctColours(image)) > 1)
        }
    }

    @Test(arguments: qaAllTypeIDs)
    func everyPartHasADrawnThumbnailInLightAndDark(typeID: String) throws {
        let descriptor = try #require(ComponentCatalog.shared.descriptor(for: typeID))
        for isDark in [false, true] {
            let image = SchematicThumbnailRenderer.image(for: .component(typeID: typeID, kind: descriptor.symbolKind), isDark: isDark)
            #expect(try #require(distinctColours(image)) > 1, "\(typeID) thumbnail is blank in \(isDark ? "dark" : "light") mode")
        }
    }

    private func distinctColours(_ image: NSImage) -> Int? {
        guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else {
            return nil
        }
        var seen: Set<String> = []
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                if let colour = bitmap.colorAt(x: x, y: y) {
                    seen.insert(colour.description)
                }
            }
            if seen.count > 1 {
                break
            }
        }
        return seen.count
    }
}

@Suite("QA: architecture guardrails")
struct QAGuardrailTests {
    @Test(arguments: ["CircuitCore", "CircuitEngine", "CircuitCanvas", "CircuitSync"])
    func libraryNeverImportsSwiftUI(folder: String) throws {
        let files = try sources(folder)
        #expect(!files.isEmpty)
        let offenders = files.filter { $0.1.contains("\nimport SwiftUI") || $0.1.hasPrefix("import SwiftUI") }.map(\.0)
        #expect(offenders.isEmpty, "\(offenders)")
    }

    @Test(arguments: ["CircuitCore", "CircuitEngine", "CircuitSync"])
    func modelLibraryNeverImportsAppKit(folder: String) throws {
        let offenders = try sources(folder).filter { $0.1.contains("\nimport AppKit") || $0.1.hasPrefix("import AppKit") }.map(\.0)
        #expect(offenders.isEmpty, "\(offenders)")
    }

    @Test func appIconsAllGoThroughSFGiant() throws {
        let offenders = try sources("BreadboardStudioApp")
            .filter { $0.0 != "SFGiantIconBridge.swift" }
            .filter { $0.1.contains("NSImage(systemSymbolName:") || $0.1.contains("Image(systemName:") }
            .map(\.0)
        #expect(offenders.isEmpty, "\(offenders)")
    }

    @Test func interfaceTextNeverSaysLAN() throws {
        let literal = /"[^"\n]*\bLAN\b[^"\n]*"/
        let offenders = try sources("BreadboardStudioApp").flatMap { name, text in
            text.matches(of: literal).map { "\(name): \($0.0)" }
        }
        func check() {
            #expect(offenders.isEmpty, "\(offenders)")
        }
        // The plain wording arrives together with the “Join a Circuit” button. From then on this is strict.
        let isReworded = try sources("BreadboardStudioApp").contains { $0.1.contains("Join a Circuit") }
        if isReworded {
            check()
        } else {
            withKnownIssue("BUG: the user-facing text still says “LAN”", check)
        }
    }
}
