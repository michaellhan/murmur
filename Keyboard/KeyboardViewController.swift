import MurmurCore
import SwiftUI
import UIKit

final class KeyboardViewController: UIInputViewController {
    private var model: KeyboardModel!
    private var host: UIHostingController<KeyboardView>!
    private var heightConstraint: NSLayoutConstraint?

    /// Suggestion bar plus four rows of keys, like the system keyboard; shorter in landscape.
    static func height(for traits: UITraitCollection) -> CGFloat {
        traits.verticalSizeClass == .compact ? 200 : KeyMetrics.total
    }

    override func loadView() {
        // An input view that opts into the system's key clicks (Settings › Sounds › Keyboard Clicks).
        let view = ClickingInputView(frame: .zero, inputViewStyle: .keyboard)
        view.allowsSelfSizing = true
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model = KeyboardModel(controller: self)
        host = UIHostingController(rootView: KeyboardView(model: model, typist: model.typist))
        host.view.backgroundColor = .clear
        host.view.clipsToBounds = false
        view.clipsToBounds = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        let height = host.view.heightAnchor.constraint(equalToConstant: Self.height(for: traitCollection))
        height.priority = .defaultHigh + 1
        heightConstraint = height
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.appear()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        deliverEdgeTouchesAtOnce()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        deliverEdgeTouchesAtOnce()
    }

    /// The system's edge-swipe recognizers (on the keyboard's window and the views above ours)
    /// hold back touches near the screen's edges until they've ruled a swipe out, so buttons
    /// there respond late. Tell them not to: a keyboard needs every touch the moment it lands.
    private func deliverEdgeTouchesAtOnce() {
        var above: UIView? = view
        while let current = above {
            if current !== view {
                current.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
            }
            above = current.superview
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        model.refreshGlobe()
        heightConstraint?.constant = Self.height(for: traitCollection)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.disappear()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.refreshReturnKey()
        model.typist.textDidChange()
    }

    /// Keyboards can't call UIApplication.open directly. The extension's own application
    /// object is reachable through the responder chain, so call openURL on it by selector.
    func openApp(_ url: URL) {
        let selector = sel_registerName("openURL:options:completionHandler:")
        guard let appClass = NSClassFromString("UIApplication") else { return }
        var responder: UIResponder? = self
        while let current = responder {
            if current.isKind(of: appClass), current.responds(to: selector) {
                typealias OpenFn = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let imp = current.method(for: selector)
                unsafeBitCast(imp, to: OpenFn.self)(current, selector, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
        extensionContext?.open(url, completionHandler: nil)
    }
}

final class ClickingInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
