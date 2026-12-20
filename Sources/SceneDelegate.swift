import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private weak var workbenchVC: WorkbenchViewController?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let vc = WorkbenchViewController()
        self.workbenchVC = vc
        window.rootViewController = vc
        window.backgroundColor = UIColor(red: 11/255.0, green: 14/255.0, blue: 23/255.0, alpha: 1.0)
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        workbenchVC?.handleEnterForeground()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        workbenchVC?.handleEnterBackground()
    }
}
