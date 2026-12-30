import UIKit
import UniformTypeIdentifiers

extension UTType {
    static let breadboard = UTType(exportedAs: "com.breadboardstudio.document")
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private weak var documentViewController: BreadboardDocumentViewController?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let rootDocumentVC = BreadboardDocumentViewController()
        let navigationController = UINavigationController(rootViewController: rootDocumentVC)

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = navigationController
        window.makeKeyAndVisible()

        self.window = window
        self.documentViewController = rootDocumentVC

        if let url = connectionOptions.urlContexts.first?.url {
            rootDocumentVC.openExternalDocument(at: url)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        documentViewController?.openExternalDocument(at: url)
    }
}
