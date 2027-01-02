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
    /// A file that came with a connection request, in case the scene has to be adopted.
    private var pendingFile: UIOpenURLContext?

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
        // A TV or monitor shows what the device shows, not an editor of its own.
        guard connectingSceneSession.role == .windowApplication else {
            return UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        }
        pendingFile = options.urlContexts.first
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        let root = (window?.rootViewController as? UINavigationController)?.viewControllers.first
        return (root as? BreadboardDocumentViewController)?.allowedOrientations ?? .all
    }

    @MainActor
    private func adoptSceneIfNeeded(_ windowScene: UIWindowScene) {
        guard windowScene.session.role == .windowApplication, !(windowScene.delegate is SceneDelegate) else { return }
        // UIKit may still be about to make the delegate itself and hand it the file the app was
        // opened with. Taking its place at once would lose that file, so wait a turn.
        DispatchQueue.main.async { [weak self, weak windowScene] in
            guard let self, let windowScene, !(windowScene.delegate is SceneDelegate) else { return }
            let delegate = SceneDelegate()
            adoptedSceneDelegates[windowScene.session.persistentIdentifier] = delegate
            windowScene.delegate = delegate
            delegate.configureWindow(for: windowScene, opening: pendingFile)
            pendingFile = nil
        }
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
        configureWindow(for: windowScene, opening: connectionOptions.urlContexts.first)
    }

    func configureWindow(for windowScene: UIWindowScene, opening file: UIOpenURLContext?) {
        // The window may already be up; the file still has to be opened.
        guard window == nil else {
            if let file { open(file) }
            return
        }

        let rootDocumentVC = BreadboardDocumentViewController(document: nil)
        let navigationController = UINavigationController(rootViewController: rootDocumentVC)

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
        #if DEBUG
        narrowForTests(window)
        #endif

        self.window = window
        self.documentViewController = rootDocumentVC

        if let file { open(file) }
    }

    #if DEBUG
    /// UI tests cannot drag the divider of an iPad's Split View, so they launch with
    /// `-studio.windowWidth` to get a window of that width.
    private func narrowForTests(_ window: UIWindow) {
        let width = CGFloat(UserDefaults.standard.double(forKey: "studio.windowWidth"))
        guard width > 0, UIDevice.current.userInterfaceIdiom == .pad else { return }
        let screen = window.screen.bounds
        guard width < screen.width else { return }
        // At the left edge, as the first of two apps side by side.
        window.frame = CGRect(x: 0, y: 0, width: width, height: screen.height)
        // A narrow window of an iPad is compact, as it is beside another app.
        if width < 640 { window.traitOverrides.horizontalSizeClass = .compact }
    }
    #endif

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let file = URLContexts.first { open(file) }
    }

    private func open(_ file: UIOpenURLContext) {
        documentViewController?.openExternalDocument(at: file.url, inPlace: file.options.openInPlace)
    }
}
