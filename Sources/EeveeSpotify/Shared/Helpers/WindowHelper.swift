import UIKit

struct WindowHelper {
    static let shared = WindowHelper()

    private init() {}

    var currentWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let orderedScenes = scenes.sorted { lhs, rhs in
            let rank: (UIScene.ActivationState) -> Int = {
                switch $0 {
                case .foregroundActive: return 0
                case .foregroundInactive: return 1
                default: return 2
                }
            }
            return rank(lhs.activationState) < rank(rhs.activationState)
        }
        for scene in orderedScenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow && $0.rootViewController != nil }) {
                return key
            }
            if let any = scene.windows.first(where: { !$0.isHidden && $0.rootViewController != nil }) {
                return any
            }
        }
        return UIApplication.shared.windows.first(where: { $0.isKeyWindow && $0.rootViewController != nil })
            ?? UIApplication.shared.windows.first(where: { $0.rootViewController != nil })
            ?? UIApplication.shared.windows.first
    }

    var currentRootViewController: UIViewController? {
        currentWindow?.rootViewController
    }

    func present(_ viewController: UIViewController) {
        guard var host = currentRootViewController else { return }
        while let presented = host.presentedViewController, !presented.isBeingDismissed {
            host = presented
        }
        host.present(viewController, animated: true)
    }

    func findFirstSubview(_ regex: String, in view: UIView) -> UIView? {
        for subview in view.subviews {
            if NSStringFromClass(type(of: subview)) ~= regex {
                return subview
            }
            if let found = findFirstSubview(regex, in: subview) {
                return found
            }
        }

        return nil
    }

    func findFirstViewController(_ regex: String) -> UIViewController? {
        guard let rootView = currentRootViewController?.viewIfLoaded else { return nil }
        var result: UIViewController?

        func searchViews(_ view: UIView) {
            if result != nil { return }
            if let viewController = self.viewController(for: view) {
                if NSStringFromClass(type(of: viewController)) ~= regex {
                    result = viewController
                    return
                }
            }

            for subview in view.subviews {
                searchViews(subview)
                if result != nil { return }
            }
        }

        searchViews(rootView)
        return result
    }

    func dismissCurrentViewController() {
        currentRootViewController?.dismiss(animated: true)
    }

    func overrideUserInterfaceStyle(_ style: UIUserInterfaceStyle) {
        currentWindow?.overrideUserInterfaceStyle = style
    }

    func viewController(for view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let nextResponder = responder?.next {
            if let viewController = nextResponder as? UIViewController {
                return viewController
            }
            responder = nextResponder
        }
        return nil
    }
}
