import AppKit
import Luminare
import SwiftUI

/// The settings window: resizable, with the same corners as the rest of the app.
final class SettingsWindow: NSWindow, ConcentricCornerWindow {}

/// The `⌘,` window: a Luminare sidebar beside one preference pane per tab.
@MainActor
final class SettingsWindowController: NSWindowController {
    static let defaultSize = NSSize(width: 1000, height: 720)
    static let minimumSize = NSSize(width: 880, height: 560)

    init(settings: StudioSettings) {
        WindowCorners.install()
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Settings"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenAuxiliary
        let host = NSHostingView(rootView: LuminareView { LuminareSettingsView(settings: settings) }
            .luminareBackground()
            .ignoresSafeArea())
        // The window decides the size; the panes scroll.
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = Self.minimumSize
        super.init(window: window)
        if !window.setFrameUsingName("Settings") {
            window.setContentSize(Self.defaultSize)
            window.center()
        }
        window.setFrameAutosaveName("Settings")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
