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
        // The app's practice page may have taught the keys this person's aim since last time.
        keys()?.reloadAim()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        deliverEdgeTouchesAtOnce()
        listenAtTheWindow()
        #if DEBUG
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.writeTouchDiagnostics()
            self?.writeHostDiagnostics()
        }
        #endif
    }

    /// Near the screen's edges the system can give a touch to a view above the key grid, where
    /// the grid's own recognizer never hears of it (taps left of a, on the outer half of q, p,
    /// shift and delete typed nothing). A second listener on the keyboard's window hears every
    /// touch and passes those over the grid along.
    private weak var listeningWindow: UIWindow?
    private weak var keysCache: KeysView?
    private func listenAtTheWindow() {
        guard let window = view.window, window !== listeningWindow else { return }
        let listener = TouchForwarder(target: nil, action: nil)
        listener.findKeys = { [weak self] in self?.keys() }
        listener.keyboardRoot = view
        window.addGestureRecognizer(listener)
        listeningWindow = window
    }

    private func keys() -> KeysView? {
        if let cached = keysCache, cached.window != nil { return cached }
        func find(_ v: UIView) -> KeysView? {
            if let k = v as? KeysView { return k }
            for sub in v.subviews { if let k = find(sub) { return k } }
            return nil
        }
        keysCache = find(view)
        return keysCache
    }

    #if DEBUG
    /// Where UIKit keeps the host app's id on this iOS (for the jump back after the mic starts).
    private func writeHostDiagnostics() {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: MurmurIDs.appGroup) else { return }
        let lines = HostApp.inspect(self).lines
        try? lines.joined(separator: "\n").write(to: group.appendingPathComponent("Library/kbhost.txt"), atomically: true, encoding: .utf8)
    }

    /// What the phone does with touches near the edges, written where it can be copied off
    /// (the group's Library folder): which view each point goes to, and the gesture recognizers
    /// above the keys. No text, nothing about what was typed.
    private func writeTouchDiagnostics() {
        guard let window = view.window, let keys = keys(),
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: MurmurIDs.appGroup) else { return }
        var lines = ["window \(type(of: window)) \(window.bounds.size) safe \(window.safeAreaInsets)",
                     "keys frame in window \(keys.convert(keys.bounds, to: window)) root \(view.convert(view.bounds, to: window))"]
        var chain: UIView? = keys
        while let v = chain {
            let recognizers = (v.gestureRecognizers ?? []).map {
                "\(type(of: $0))(delays \($0.delaysTouchesBegan), on \($0.isEnabled))" }.joined(separator: ", ")
            lines.append("  \(type(of: v)) \(v.frame) clips \(v.clipsToBounds) [\(recognizers)]")
            chain = v.superview
        }
        let rowY = keys.bounds.height * 0.45
        for y in [keys.bounds.height * 0.2, rowY, keys.bounds.height * 0.9] {
            for x in [1, 5, 10, 15, 20, 26, 40, keys.bounds.width - 20, keys.bounds.width - 10, keys.bounds.width - 5, keys.bounds.width - 1] {
                let p = keys.convert(CGPoint(x: x, y: y), to: window)
                let hit = window.hitTest(p, with: nil)
                let kind = hit.map { h in h === keys || h.isDescendant(of: keys) ? "keys" : (keys.isDescendant(of: h) ? "above keys" : (h.isDescendant(of: view) ? "other keyboard view" : "system")) } ?? "none"
                lines.append("hit x \(Int(x)) y \(Int(y)): \(hit.map { String(describing: type(of: $0)) } ?? "nil") (\(kind))")
            }
        }
        try? lines.joined(separator: "\n").write(to: group.appendingPathComponent("Library/kbdiag.txt"), atomically: true, encoding: .utf8)
    }
    #endif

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
        model.typist.syncField()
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
        model.textChanged()
    }

    /// Opens the app to start dictating, telling it which app to send you back to.
    func openAppToDictate() {
        let host = HostApp.find(for: self)
        openApp(MurmurIDs.dictateURL(returningTo: host.id, pid: host.pid))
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
