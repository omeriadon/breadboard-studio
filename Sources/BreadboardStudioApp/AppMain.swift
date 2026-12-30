import AppKit

@main
enum BreadboardStudioMain {
    @MainActor
    static func main() {
        // Pin AppKit's accent and text highlight to Blue for this app, whatever the system uses.
        // Must happen before NSApplication creates any views.
        UserDefaults.standard.set(4, forKey: "AppleAccentColor")
        UserDefaults.standard.set("0.698039 0.843137 1.000000 Blue", forKey: "AppleHighlightColor")
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
