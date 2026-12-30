import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let breadboard = UTType(exportedAs: "com.breadboardstudio.document")
}

@main
struct BreadboardStudioiOSApp: App {
    @State private var openedURL: URL?

    var body: some Scene {
        WindowGroup {
            DocumentBrowser(openedURL: $openedURL)
                .ignoresSafeArea()
                .onOpenURL { openedURL = $0 }
        }
    }
}
