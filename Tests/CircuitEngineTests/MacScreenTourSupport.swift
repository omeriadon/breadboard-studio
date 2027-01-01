import AppKit
import CircuitCanvas
import CircuitCore
import Darwin
import Foundation
import SwiftUI
@testable import BreadboardStudioApp
#if canImport(Luminare)
import Luminare
#endif

/// Where the tour's pictures go. Nothing runs without it.
let screenTourDirectory = ProcessInfo.processInfo.environment["SCREEN_DIR"]

enum TourLook: String, CaseIterable, Sendable {
    case light
    case dark

    var theme: ThemeChoice {
        self == .light ? .light : .dark
    }
}

/// Why one screen has no picture.
struct TourMiss: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// Closing the tour's windows must not end the test process.
@MainActor
final class TourAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ScreenTour.log("INFO: something asked the app to quit\n\(Thread.callStackSymbols.joined(separator: "\n"))")
        return .terminateCancel
    }
}

// MARK: - The tour

/// Shows screens one at a time and writes a picture of each straight away, so a later crash
/// loses nothing. A screen that fails is reported and skipped.
@MainActor
final class ScreenTour {
    let look: TourLook
    private(set) var savedCount = 0
    private let folder: URL
    private var usedSuites: [String] = []
    private let keptDefaults: [String: Any]

    /// Keys of the app's own defaults that showing its windows writes to. Put back by `finish`.
    private static let keptKeys = [
        "NSWindow Frame StudioWindow", "NSWindow Frame Settings", "studio.meterMode", "recentCircuitPaths",
    ]
    private static var isPrepared = false
    private static let stayOpen = TourAppDelegate()

    init(_ look: TourLook) throws {
        guard let screenTourDirectory else { throw TourMiss("SCREEN_DIR is not set") }
        self.look = look
        folder = URL(fileURLWithPath: screenTourDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var kept: [String: Any] = [:]
        for key in Self.keptKeys {
            kept[key] = UserDefaults.standard.object(forKey: key)
        }
        keptDefaults = kept
        Self.prepareApp()
        NSApp.appearance = look.theme.appearance
    }

    /// Puts back what the tour changed.
    func finish() {
        for key in Self.keptKeys {
            if let value = keptDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        for suite in usedSuites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        NSApp.appearance = nil
    }

    /// The test process is no app bundle, so it asks to be treated as an ordinary app. Only one
    /// in front has a main window, which some sheets need.
    private static func prepareApp() {
        guard !isPrepared else { return }
        isPrepared = true
        let app = NSApplication.shared
        // The run has been seen to end part way with status 0, so say who asked for that.
        atexit {
            let stack = Thread.callStackSymbols.joined(separator: "\n")
            FileHandle.standardOutput.write(Data("SCREEN_TOUR EXIT:\n\(stack)\n".utf8))
        }
        ProcessInfo.processInfo.disableAutomaticTermination("screen tour")
        ProcessInfo.processInfo.disableSuddenTermination()
        app.delegate = stayOpen
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        app.activate()
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        let screen = NSScreen.screens.first?.frame ?? .zero
        let scale = NSScreen.screens.first?.backingScaleFactor ?? 0
        log("INFO: screen \(Int(screen.width))x\(Int(screen.height)) @\(scale)x, "
            + "screen recording allowed: \(CGPreflightScreenCaptureAccess())")
    }

    static func log(_ text: String) {
        // Unbuffered, so it survives a crash.
        FileHandle.standardOutput.write(Data("SCREEN_TOUR \(text)\n".utf8))
    }

    static func missed(_ name: String, _ reason: String) {
        log("MISSED: \(name) - \(reason.replacingOccurrences(of: "\n", with: " "))")
    }

    private func fileName(_ number: Int, _ name: String) -> String {
        "mac-\(look.rawValue)-\(String(format: "%02d", number))-\(name)"
    }

    // MARK: Settings and stores

    func makeDefaults() throws -> UserDefaults {
        let name = "BreadboardStudio.ScreenTour.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else { throw TourMiss("no defaults suite") }
        usedSuites.append(name)
        return defaults
    }

    /// Settings of the tour's own: never the user's, never iCloud's, never on the network.
    func makeSettings() throws -> StudioSettings {
        let settings = StudioSettings(defaults: try makeDefaults())
        settings.theme = look.theme
        settings.showToasts = false
        settings.liveLANSync = false
        return settings
    }

    static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenTour-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Waiting

    /// Lets the app draw, animate and run its deferred work.
    ///
    /// The main queue only drains while this is suspended, so it sleeps between event passes
    /// instead of spinning the run loop.
    func settle(_ seconds: Double = 0.7) async {
        let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        repeat {
            for _ in 0..<100 {
                guard let event = NSApp.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) else { break }
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
            drainStops()
            try? await Task.sleep(for: .milliseconds(40))
        } while ContinuousClock.now < end
    }

    /// AppKit ends its own waits for events by queueing a stop on the run loop. One left over
    /// would run while the test is suspended, stop the loop the whole test run waits in, and
    /// end the process. Running the loop here, nested, lets it stop only this pass.
    private func drainStops() {
        for _ in 0..<5 {
            if CFRunLoopRunInMode(.defaultMode, 0.01, false) != .stopped {
                return
            }
        }
    }

    /// Waits for `condition`, and returns whether it came true.
    @discardableResult
    func wait(upTo seconds: Double, for condition: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition() {
            guard ContinuousClock.now < end else { return false }
            await settle(0.1)
        }
        return true
    }

    // MARK: Windows

    /// Puts a window at the top left of the screen, in front.
    func show(_ window: NSWindow, size: NSSize? = nil) async {
        window.animationBehavior = .none
        let screen = NSScreen.screens.first?.visibleFrame ?? .zero
        let wanted = size ?? window.frame.size
        let frame = NSRect(x: screen.minX + 8, y: screen.maxY - 8 - wanted.height, width: wanted.width, height: wanted.height)
        window.setFrame(frame, display: true)
        if !NSApp.isActive {
            NSApp.activate()
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // Ordering a window in makes AppKit fit it to the screen; ask again for the size wanted.
        window.setFrame(frame, display: true)
        await settle()
        if abs(window.frame.width - wanted.width) > 1 || abs(window.frame.height - wanted.height) > 1 {
            Self.log("INFO: \(window.title) wanted \(Int(wanted.width))x\(Int(wanted.height)), "
                + "got \(Int(window.frame.width))x\(Int(window.frame.height))")
        }
    }

    /// The popover on screen.
    func popover() async throws -> NSWindow {
        func find() -> NSWindow? {
            NSApp.windows.last { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
        }
        await wait(upTo: 2) { find() != nil }
        await settle(0.5)
        guard let window = find() else { throw TourMiss("no popover appeared") }
        return window
    }

    func sheet(of window: NSWindow) async throws -> NSWindow {
        await wait(upTo: 2) { window.attachedSheet != nil }
        await settle()
        guard let sheet = window.attachedSheet else {
            let reason = NSApp.mainWindow == nil ? " (the test process could not come to the front)" : ""
            throw TourMiss("no sheet appeared\(reason)")
        }
        return sheet
    }

    // MARK: Pictures

    /// Prepares one screen and takes its picture. Several windows are pictured together.
    func screen(
        _ number: Int, _ name: String, _ prepare: @MainActor () async throws -> [NSWindow]
    ) async {
        let file = fileName(number, name)
        do {
            let windows = try await prepare()
            guard !windows.isEmpty else { throw TourMiss("no window") }
            await settle(0.4)
            guard let shot = await WindowCamera.picture(of: windows) else {
                throw TourMiss("no picture could be taken")
            }
            try save(shot, as: file)
        } catch {
            Self.missed(file, "\(error)")
        }
    }

    private func save(_ shot: WindowCamera.Shot, as file: String) throws {
        try shot.data.write(to: folder.appendingPathComponent("\(file).png"))
        savedCount += 1
        Self.log("SAVED: \(file) (\(shot.source))")
    }

    /// Pictures a window, then again further down for as long as its scrolling area has more.
    func pages(_ number: Int, _ name: String, of windows: [NSWindow], in area: NSView?, limit: Int = 6) async {
        await screen(number, name) { windows }
        guard let area, let scroll = Self.longestScroll(in: area), let content = scroll.documentView else { return }
        let clip = scroll.contentView
        let start = clip.bounds.origin
        let hidden = Self.overflow(of: scroll)
        let step = max(80, (clip.bounds.height - scroll.contentInsets.top - scroll.contentInsets.bottom) * 0.85)
        var moved: CGFloat = 0
        var page = 1
        while moved < hidden, page < limit {
            moved = min(moved + step, hidden)
            page += 1
            clip.scroll(to: NSPoint(x: start.x, y: content.isFlipped ? start.y + moved : start.y - moved))
            scroll.reflectScrolledClipView(clip)
            await screen(number, "\(name)-page\(page)") { windows }
        }
        clip.scroll(to: start)
        scroll.reflectScrolledClipView(clip)
    }

    private static func overflow(of scroll: NSScrollView) -> CGFloat {
        let insets = scroll.contentInsets
        return (scroll.documentView?.frame.height ?? 0) + insets.top + insets.bottom - scroll.contentView.bounds.height
    }

    private static func longestScroll(in area: NSView) -> NSScrollView? {
        area.tourViews(NSScrollView.self)
            .filter { !$0.isHiddenOrHasHiddenAncestor && overflow(of: $0) > 24 }
            .max { overflow(of: $0) < overflow(of: $1) }
    }

    /// Opens a menu, pictures it and closes it again. `open` blocks while the menu is up.
    func menu(_ number: Int, _ name: String, open: @MainActor () throws -> Void) async {
        let file = fileName(number, name)
        let camera = MenuCamera(name: file)
        do {
            try camera.run(open)
            guard let shot = camera.shot else { throw TourMiss("no menu window was found") }
            try save(shot, as: file)
        } catch {
            Self.missed(file, "\(error)")
        }
        await settle(0.3)
    }
}

// MARK: - Studio windows

/// A document window with settings, saved parts and panes of its own.
@MainActor
final class TourStudio {
    let viewModel: StudioViewModel
    let controller: StudioWindowController
    let window: NSWindow
    let settings: StudioSettings

    static let regularSize = NSSize(width: 1380, height: 860)

    init(_ tour: ScreenTour, _ document: CircuitDocument = CircuitDocument(id: UUID()), liveSync: LiveSyncManager? = nil) throws {
        settings = try tour.makeSettings()
        viewModel = StudioViewModel(settings: settings, document: document)
        viewModel.savedParts = SavedPartsStore(
            url: try ScreenTour.temporaryFolder().appendingPathComponent("SavedParts.json")
        )
        controller = StudioWindowController(
            viewModel: viewModel,
            liveSync: liveSync ?? LiveSyncManager(isEnabled: false),
            paneDefaults: try tour.makeDefaults()
        ) {}
        guard let window = controller.window else { throw TourMiss("the studio has no window") }
        self.window = window
    }

    var root: NSView {
        window.contentView ?? NSView()
    }

    /// Shows the window and fits the circuit in it.
    func open(_ tour: ScreenTour, size: NSSize = TourStudio.regularSize) async {
        await tour.show(window, size: size)
        viewModel.zoomToFit()
        await tour.settle(0.4)
    }

    func selectComponent(_ matches: (ComponentInstance) -> Bool) throws {
        guard let part = viewModel.document.components.first(where: matches) else {
            throw TourMiss("the circuit has no such part")
        }
        viewModel.selection = CanvasSelection(componentIDs: [part.id])
    }

    /// Enters Simulate and runs for a while.
    func simulate(_ tour: ScreenTour, seconds: Double = 1.2) async {
        viewModel.setSimulating(true, announce: false)
        for _ in 0..<30 {
            viewModel.stepOnce()
        }
        viewModel.togglePause()
        await tour.settle(seconds)
    }

    func close() {
        viewModel.setSimulating(false, announce: false)
        if let sheet = window.attachedSheet {
            if let owner = sheet.windowController as? StudioSheetController {
                owner.dismiss()
            } else {
                window.endSheet(sheet)
            }
        }
        window.close()
    }
}

// MARK: - Circuits

enum TourCircuits {
    static func template(_ id: String) throws -> CircuitDocument {
        guard let template = TemplateLibrary.all.first(where: { $0.id == id }) else {
            throw TourMiss("no template \(id)")
        }
        return template.build()
    }

    /// The Raspberry Pi circuit with a text label and a net label, so everything can be selected.
    static func labelled() throws -> CircuitDocument {
        var document = try template("raspberry_pi_breadboard")
        document.labels.append(CanvasLabel(text: "GPIO status lights", position: GridPoint(x: 22, y: 0), fontSize: 18))
        document.netLabels.append(NetLabel(name: "SENSOR_OUT", position: GridPoint(x: 30, y: 0)))
        return document
    }

    /// An LED straight across a 9 V battery, and a second battery shorted by a wire.
    static func faulty() -> CircuitDocument {
        func part(_ typeID: String, _ label: String, _ x: Int, _ y: Int) -> ComponentInstance {
            ComponentInstance(
                typeID: typeID,
                label: label,
                position: GridPoint(x: x, y: y),
                properties: ComponentCatalog.shared.descriptor(for: typeID)?.defaultPropertyMap ?? [:]
            )
        }
        func pin(_ component: ComponentInstance, _ role: PinRole) -> PinEndpoint {
            let pins = ComponentCatalog.shared.descriptor(for: component.typeID)?.pins ?? []
            return .componentPin(componentID: component.id, pinID: (pins.first { $0.role == role } ?? pins.first)?.id ?? "")
        }
        let battery = part("battery_9v", "BAT1", 2, 4)
        let led = part("led_red", "LED1", 12, 4)
        let ground = part("ground", "GND1", 2, 10)
        let shorted = part("battery_9v", "BAT2", 2, 16)
        return CircuitDocument(
            title: "Circuit with Problems",
            components: [battery, led, ground, shorted],
            wires: [
                Wire(start: pin(battery, .powerPositive), end: pin(led, .anode), color: .red),
                Wire(start: pin(led, .cathode), end: pin(battery, .ground), color: .black),
                Wire(start: pin(battery, .ground), end: pin(ground, .ground), color: .black),
                Wire(start: pin(shorted, .powerPositive), end: pin(shorted, .ground), color: .red),
            ],
            id: UUID()
        )
    }
}

// MARK: - Finding and pressing controls

extension NSView {
    /// This view and everything below it of one type.
    func tourViews<Match: NSView>(_ type: Match.Type) -> [Match] {
        var found: [Match] = []
        if let match = self as? Match {
            found.append(match)
        }
        for child in subviews {
            found += child.tourViews(type)
        }
        return found
    }

    /// Presses the visible button with this title, tooltip or accessibility label.
    @MainActor
    func tourPress(_ name: String) throws {
        let button = tourViews(ActionButton.self).first {
            !$0.isHiddenOrHasHiddenAncestor && ($0.title == name || $0.toolTip == name || $0.accessibilityLabel() == name)
        }
        guard let button else { throw TourMiss("no button “\(name)”") }
        button.handler?()
    }

    /// Picks the visible segment with this label.
    @MainActor
    func tourPick(_ label: String) throws {
        for control in tourViews(GlassSegmentedControl.self) where !control.isHiddenOrHasHiddenAncestor {
            for index in 0..<control.segmentCount where control.label(forSegment: index) == label {
                control.selectedSegment = index
                control.onSelect?(index)
                return
            }
        }
        throw TourMiss("no segment “\(label)”")
    }
}

/// The settings page as `SettingsWindowController` shows it, opened on a given tab.
@MainActor
func tourSettingsView(_ view: LuminareSettingsView) -> NSView {
    #if canImport(Luminare)
    let host = NSHostingView(rootView: LuminareView { view }
        .luminareBackground()
        .ignoresSafeArea())
    #else
    let host = NSHostingView(rootView: view.ignoresSafeArea())
    #endif
    host.sizingOptions = []
    return host
}

// MARK: - Taking pictures

/// Photographs windows through the window server, which alone draws glass and other materials.
/// Falls back to the views' own drawing.
@MainActor
enum WindowCamera {
    struct Shot {
        let data: Data
        /// How it was taken, for the log.
        let source: String
    }

    private static let tool = "/usr/sbin/screencapture"
    private static let timeLimit: Double = 8
    /// After this many failures in a row the window server is left alone.
    private static let failureLimit = 4
    private static var failures = 0

    static func picture(of windows: [NSWindow]) async -> Shot? {
        if windows.count > 1, let region = screenRegion(of: windows),
           let image = await capture(["-R\(region)"]), let data = png(image) {
            return Shot(data: data, source: "screen region")
        }

        // A window's picture already holds the sheets and popovers attached to it. Laying their
        // own pictures on top would squeeze a second copy of the whole window into each.
        if windows.count > 1, windows.dropFirst().allSatisfy({ isAttached($0, to: windows[0]) }),
           let image = await capture(["-o", "-l\(windows[0].windowNumber)"]), let data = png(image) {
            return Shot(data: data, source: "window with attached windows")
        }

        var pieces: [(image: CGImage, frame: NSRect)] = []
        var source = "window"
        for window in windows {
            if let image = await capture(["-o", "-l\(window.windowNumber)"]) {
                pieces.append((image, window.frame))
            } else if let image = drawn(window) {
                pieces.append((image, window.frame))
                source = "drawn by the views, no glass"
            }
        }
        guard pieces.count == windows.count else { return nil }
        let image = pieces.count == 1 ? pieces[0].image : compose(pieces)
        guard let image, let data = png(image) else { return nil }
        return Shot(data: data, source: pieces.count == 1 ? source : "\(source), composed")
    }

    private static func isAttached(_ window: NSWindow, to owner: NSWindow) -> Bool {
        var parent = window.sheetParent ?? window.parent
        while let current = parent {
            if current === owner {
                return true
            }
            parent = current.sheetParent ?? current.parent
        }
        return false
    }

    /// A window that belongs to no `NSWindow`, such as an open menu. Blocks the main thread.
    static func pictureNow(ofWindow number: Int) -> Shot? {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        guard let pid = start(["-o", "-l\(number)"], to: file) else { return nil }
        let end = Date().addingTimeInterval(timeLimit)
        while isRunning(pid), Date() < end {
            usleep(20_000)
        }
        stop(pid)
        guard let image = loadImage(at: file), let data = png(image) else { return nil }
        return Shot(data: data, source: "menu window")
    }

    // MARK: Window server

    private static func capture(_ arguments: [String]) async -> CGImage? {
        guard failures < failureLimit else { return nil }
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        guard let pid = start(arguments, to: file) else {
            failures += 1
            return nil
        }
        let end = Date().addingTimeInterval(timeLimit)
        while isRunning(pid), Date() < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        stop(pid)
        guard let image = loadImage(at: file) else {
            failures += 1
            if failures == failureLimit {
                ScreenTour.log("INFO: screencapture keeps failing; drawing the views instead")
            }
            return nil
        }
        failures = 0
        return image
    }

    // Spawned by hand: Foundation's `Process` stops the run loop it was started from when the
    // child ends, and here that is the loop the whole test run is waiting in.
    private static var reaped: Set<pid_t> = []

    private static func start(_ arguments: [String], to file: URL) -> pid_t? {
        let command = [tool, "-x", "-t", "png"] + arguments + [file.path]
        var pointers: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) }
        pointers.append(nil)
        defer {
            for pointer in pointers {
                free(pointer)
            }
        }
        var pid = pid_t()
        guard posix_spawn(&pid, tool, nil, nil, pointers, nil) == 0 else { return nil }
        reaped.remove(pid)
        return pid
    }

    private static func isRunning(_ pid: pid_t) -> Bool {
        guard !reaped.contains(pid) else { return false }
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == 0 {
            return true
        }
        reaped.insert(pid)
        return false
    }

    private static func stop(_ pid: pid_t) {
        guard isRunning(pid) else { return }
        kill(pid, SIGKILL)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        reaped.insert(pid)
    }

    private static func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("screen-tour-\(UUID().uuidString).png")
    }

    /// The picture in a file, unless it is missing or a single flat colour.
    private static func loadImage(at file: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: file), let bitmap = NSBitmapImageRep(data: data),
              bitmap.pixelsWide > 1, bitmap.pixelsHigh > 1, !isFlat(bitmap) else { return nil }
        return bitmap.cgImage
    }

    private static func isFlat(_ bitmap: NSBitmapImageRep) -> Bool {
        let first = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)
        for row in 0..<24 {
            for column in 0..<24 {
                let color = bitmap.colorAt(x: bitmap.pixelsWide * column / 24, y: bitmap.pixelsHigh * row / 24)
                // Corners outside the window are clear whatever is in it.
                guard let color, color.alphaComponent > 0.01 else { continue }
                if color != first { return false }
            }
        }
        return true
    }

    /// `x,y,width,height` from the top left of the main screen, if the windows are all on it.
    private static func screenRegion(of windows: [NSWindow]) -> String? {
        guard let screen = NSScreen.screens.first?.frame else { return nil }
        let frame = union(windows.map(\.frame)).integral
        guard screen.contains(frame) else { return nil }
        return "\(Int(frame.minX)),\(Int(screen.maxY - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))"
    }

    // MARK: Drawing

    /// The window's frame, toolbar and content as the views draw them.
    private static func drawn(_ window: NSWindow) -> CGImage? {
        guard let content = window.contentView else { return nil }
        let view = content.superview ?? content
        view.layoutSubtreeIfNeeded()
        guard view.bounds.width >= 1, view.bounds.height >= 1,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.cgImage
    }

    private static func union(_ frames: [NSRect]) -> NSRect {
        frames.dropFirst().reduce(frames.first ?? .zero) { $0.union($1) }
    }

    /// Windows laid over one another where they are on screen, the first at the back.
    private static func compose(_ pieces: [(image: CGImage, frame: NSRect)]) -> CGImage? {
        guard let back = pieces.first, back.frame.width > 0 else { return nil }
        let area = union(pieces.map { $0.frame })
        let scale = CGFloat(back.image.width) / back.frame.width
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil,
            width: Int((area.width * scale).rounded(.up)),
            height: Int((area.height * scale).rounded(.up)),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        for piece in pieces {
            context.draw(piece.image, in: CGRect(
                x: (piece.frame.minX - area.minX) * scale,
                y: (piece.frame.minY - area.minY) * scale,
                width: piece.frame.width * scale,
                height: piece.frame.height * scale
            ))
        }
        return context.makeImage()
    }

    private static func png(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

/// Photographs a menu from inside its own event tracking loop, then closes it.
@MainActor
private final class MenuCamera: NSObject {
    private(set) var shot: WindowCamera.Shot?
    private let name: String
    private var menu: NSMenu?
    private var windowsBefore: Set<Int> = []

    init(name: String) {
        self.name = name
        super.init()
    }

    func run(_ open: @MainActor () throws -> Void) throws {
        windowsBefore = Set(Self.windowsOnScreen().map { $0.number })
        NotificationCenter.default.addObserver(
            self, selector: #selector(began), name: NSMenu.didBeginTrackingNotification, object: nil
        )
        let timer = Timer(timeInterval: 0.8, target: self, selector: #selector(takePicture), userInfo: nil, repeats: false)
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        let watchdog = Self.watchdog(name)
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: watchdog)
        defer {
            watchdog.cancel()
            timer.invalidate()
            NotificationCenter.default.removeObserver(self)
        }
        try open()
    }

    @objc private func began(_ notification: Notification) {
        if menu == nil {
            menu = notification.object as? NSMenu
        }
    }

    @objc private func takePicture(_ timer: Timer) {
        let opened = Self.windowsOnScreen()
            .filter { !windowsBefore.contains($0.number) }
            .max { $0.area < $1.area }
        if let opened {
            shot = WindowCamera.pictureNow(ofWindow: opened.number)
        }
        menu?.cancelTrackingWithoutAnimation()
    }

    private static func windowsOnScreen() -> [(number: Int, area: Double)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let process = Int(ProcessInfo.processInfo.processIdentifier)
        return list.compactMap { info -> (number: Int, area: Double)? in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.intValue == process,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.intValue else { return nil }
            let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let width = (bounds["Width"] as? NSNumber)?.doubleValue ?? 0
            let height = (bounds["Height"] as? NSNumber)?.doubleValue ?? 0
            return (number: number, area: width * height)
        }
    }

    /// A menu that will not close would hang the run until its time limit. Menus come last in the
    /// tour and every other picture is already on disk, so this ends the process instead.
    private nonisolated static func watchdog(_ name: String) -> DispatchWorkItem {
        DispatchWorkItem {
            let text = "SCREEN_TOUR MISSED: \(name) and the menus after it - the menu would not close\n"
            FileHandle.standardOutput.write(Data(text.utf8))
            _exit(1)
        }
    }
}
