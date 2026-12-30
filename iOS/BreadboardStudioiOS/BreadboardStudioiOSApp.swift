import UIKit
import UniformTypeIdentifiers

extension UTType {
    static let breadboard = UTType(exportedAs: "com.breadboardstudio.document")
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    /// Holds adopted `SceneDelegate` instances for scenes whose persisted `UISceneSession`
    /// predates the UIKit migration (e.g. legacy `SwiftUI.AppSceneDelegate` sessions).
    private var adoptedSceneDelegates: [String: SceneDelegate] = [:]
    private var willConnectObserver: NSObjectProtocol?
    private var didDisconnectObserver: NSObjectProtocol?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        willConnectObserver = NotificationCenter.default.addObserver(
            forName: UIScene.willConnectNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let windowScene = notification.object as? UIWindowScene else { return }
            MainActor.assumeIsolated {
                self?.adoptSceneIfNeeded(windowScene)
            }
        }

        didDisconnectObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didDisconnectNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let scene = notification.object as? UIScene else { return }
            MainActor.assumeIsolated {
                _ = self?.adoptedSceneDelegates.removeValue(forKey: scene.session.persistentIdentifier)
            }
        }

        for scene in application.connectedScenes {
            if let windowScene = scene as? UIWindowScene {
                adoptSceneIfNeeded(windowScene)
            }
        }

        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    @MainActor
    private func adoptSceneIfNeeded(_ windowScene: UIWindowScene) {
        guard !(windowScene.delegate is SceneDelegate) else { return }
        let delegate = SceneDelegate()
        adoptedSceneDelegates[windowScene.session.persistentIdentifier] = delegate
        windowScene.delegate = delegate
        delegate.configureWindow(for: windowScene, externalURL: nil)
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
        configureWindow(for: windowScene, externalURL: connectionOptions.urlContexts.first?.url)
    }

    func configureWindow(for windowScene: UIWindowScene, externalURL: URL?) {
        guard window == nil else { return }

        let rootDocumentVC = BreadboardDocumentViewController(document: nil)
        let navigationController = UINavigationController(rootViewController: rootDocumentVC)

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = navigationController
        window.makeKeyAndVisible()

        self.window = window
        self.documentViewController = rootDocumentVC

        if let url = externalURL {
            rootDocumentVC.openExternalDocument(at: url)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        documentViewController?.openExternalDocument(at: url)
    }
}
