import CircuitCore
import SwiftUI
import UIKit

/// The system Files browser; circuits open full screen over it.
struct DocumentBrowser: UIViewControllerRepresentable {
    @Binding var openedURL: URL?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIDocumentBrowserViewController {
        let browser = UIDocumentBrowserViewController(forOpening: [.breadboard])
        browser.allowsDocumentCreation = true
        browser.allowsPickingMultipleItems = false
        browser.delegate = context.coordinator
        context.coordinator.browser = browser
        return browser
    }

    func updateUIViewController(_ browser: UIDocumentBrowserViewController, context: Context) {
        guard let url = openedURL else { return }
        DispatchQueue.main.async { openedURL = nil }
        browser.revealDocument(at: url, importIfNeeded: true) { revealed, _ in
            guard let revealed else { return }
            MainActor.assumeIsolated { context.coordinator.open(revealed) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, @MainActor UIDocumentBrowserViewControllerDelegate {
        weak var browser: UIDocumentBrowserViewController?
        private var isOpening = false

        func documentBrowser(
            _ controller: UIDocumentBrowserViewController,
            didRequestDocumentCreationWithHandler importHandler: @escaping (URL?, UIDocumentBrowserViewController.ImportMode) -> Void
        ) {
            var document = CircuitDocument(title: "Untitled Circuit")
            // A new circuit gets a random identity, so two blank files never sync with each other.
            document.id = UUID()
            let url = URL.temporaryDirectory.appending(path: "Untitled Circuit.breadboard")
            do {
                try document.encodeJSON().write(to: url, options: .atomic)
                importHandler(url, .move)
            } catch {
                importHandler(nil, .none)
            }
        }

        func documentBrowser(_ controller: UIDocumentBrowserViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { open(url) }
        }

        func documentBrowser(
            _ controller: UIDocumentBrowserViewController,
            didImportDocumentAt sourceURL: URL,
            toDestinationURL destinationURL: URL
        ) {
            open(destinationURL)
        }

        func documentBrowser(
            _ controller: UIDocumentBrowserViewController,
            failedToImportDocumentAt documentURL: URL,
            error: (any Error)?
        ) {
            showError(error?.localizedDescription ?? "The circuit couldn’t be imported.")
        }

        func open(_ url: URL) {
            guard let browser, !isOpening, browser.presentedViewController == nil else { return }
            isOpening = true
            // `UIDocument` isn't Sendable; its open completion comes back on this, the main, queue.
            nonisolated(unsafe) let file = BreadboardUIDocument(fileURL: url)
            file.open { [weak self] success in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isOpening = false
                    guard success else {
                        self.showError("“\(url.lastPathComponent)” couldn’t be opened.")
                        return
                    }
                    let model = EditorModel(file: file)
                    let workspace = AdaptiveWorkspaceView(model: model, settings: model.settings) { [weak self] in
                        model.close()
                        self?.browser?.dismiss(animated: true)
                    }
                    let host = UIHostingController(rootView: workspace)
                    host.modalPresentationStyle = .fullScreen
                    self.browser?.present(host, animated: true)
                }
            }
        }

        private func showError(_ message: String) {
            let alert = UIAlertController(title: "Couldn’t Open Circuit", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            browser?.present(alert, animated: true)
        }
    }
}
