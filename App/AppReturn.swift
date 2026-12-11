import UIKit

/// Sends you back to the app you were typing in, once the keyboard has opened Murmur to turn
/// the mic on. iOS has no public call for this (the "◀ App" corner is the system's), so it uses
/// the system's private app launcher, the same one the home screen uses. Returns false if
/// this iOS doesn't allow it; then the corner (and the banner) are still there.
enum AppReturn {
    @discardableResult
    static func open(_ bundleID: String) -> Bool {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else { return false }
        let defaultSel = NSSelectorFromString("defaultWorkspace")
        guard workspaceClass.responds(to: defaultSel),
              let workspace = workspaceClass.perform(defaultSel)?.takeUnretainedValue() as? NSObject else { return false }
        let openSel = NSSelectorFromString("openApplicationWithBundleID:")
        guard workspace.responds(to: openSel) else { return false }
        typealias Open = @convention(c) (NSObject, Selector, NSString) -> Bool
        let open = unsafeBitCast(workspace.method(for: openSel), to: Open.self)
        return open(workspace, openSel, bundleID as NSString)
    }

    /// The "◀ App" corner itself. When another app (or a keyboard in it) opens Murmur, iOS
    /// gives the app a navigation action naming where the corner leads; tapping the corner
    /// answers it. Answering it here goes back exactly as that tap would. Returns the app it
    /// leads to (nil if there's no corner) and whether it was answered.
    /// Whether iOS has given the app a "◀ App" corner right now.
    static var hasCorner: Bool {
        let app = UIApplication.shared
        guard app.responds(to: NSSelectorFromString("_systemNavigationAction")) else { return false }
        return app.value(forKey: "_systemNavigationAction") is NSObject
    }

    /// How many times iOS has handed UIKit a corner action since launch (for the debug log).
    nonisolated(unsafe) static var cornerDeliveries = 0

    /// Counts UIKit's `_setSystemNavigationAction:` calls, to learn whether iOS sends the
    /// corner's action to the app at all. Call once at launch.
    static func watchCornerDeliveries() {
        let sel = NSSelectorFromString("_setSystemNavigationAction:")
        guard let method = class_getInstanceMethod(UIApplication.self, sel) else { return }
        typealias Setter = @convention(c) (NSObject, Selector, AnyObject?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Setter.self)
        let block: @convention(block) (NSObject, AnyObject?) -> Void = { app, action in
            if action != nil { AppReturn.cornerDeliveries += 1 }
            original(app, sel, action)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    static func viaCorner(go: Bool) -> (bundleID: String?, went: Bool) {
        let app = UIApplication.shared
        let getter = NSSelectorFromString("_systemNavigationAction")
        guard app.responds(to: getter), let action = app.value(forKey: "_systemNavigationAction") as? NSObject,
              action.responds(to: NSSelectorFromString("destinations")),
              let destinations = action.value(forKey: "destinations") as? [NSNumber],
              let destination = destinations.first?.intValue else { return (nil, false) }
        var bundleID: String?
        let idSel = NSSelectorFromString("bundleIdForDestination:")
        if action.responds(to: idSel) {
            typealias BundleFor = @convention(c) (NSObject, Selector, Int) -> Unmanaged<NSString>?
            bundleID = unsafeBitCast(action.method(for: idSel), to: BundleFor.self)(action, idSel, destination)?
                .takeUnretainedValue() as String?
        }
        let sendSel = NSSelectorFromString("sendResponseForDestination:")
        guard go, action.responds(to: sendSel) else { return (bundleID, false) }
        typealias Send = @convention(c) (NSObject, Selector, Int) -> Void
        unsafeBitCast(action.method(for: sendSel), to: Send.self)(action, sendSel, destination)
        return (bundleID, true)
    }

    /// Back to the app you were typing in: through the "◀ App" corner if iOS made one, else by
    /// opening the app by name (the corner's, or the keyboard's if it knew). Never to the home
    /// screen: if none of these works, Murmur stays open with its banner. The route taken is
    /// returned for the debug log.
    static func back(to bundleID: String?, pid: Int32?) -> String? {
        let corner = viaCorner(go: true)
        if corner.went { return "corner \(corner.bundleID ?? "?")" }
        var id = corner.bundleID ?? bundleID
        if id == nil, let pid { id = ProcessIdentity.bundleID(pid: pid).id }
        if let id, !id.hasPrefix("com.mhan.murmur"), open(id) { return "opened \(id)" }
        return nil
    }

    /// Back to whichever app iOS thinks was last (on iOS 27, from a keyboard, the home screen:
    /// kept only for the debug test).
    @discardableResult
    static func toLastApp() -> Bool {
        let sel = NSSelectorFromString("suspendReturningToLastApp:")
        let app = UIApplication.shared
        guard app.responds(to: sel) else { return false }
        typealias Suspend = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(app.method(for: sel), to: Suspend.self)(app, sel, true)
        return true
    }

    #if DEBUG
    /// Classes and methods about going back to the app that opened this one.
    static func classProbe() -> [String] {
        var lines: [String] = []
        let named = ["UISystemNavigationAction", "_UISystemNavigationAction", "UIStatusBarTapAction",
                     "_UIStatusBarSystemNavigationItem", "_UIStatusBarBackNavigationItem",
                     "UIStatusBarBreadcrumbItemView", "_UIStatusBarBreadcrumbItemView", "UIApplication",
                     "UIScene", "UIWindowScene", "UIStatusBarManager", "UIApplicationSceneSettings",
                     "UIApplicationSceneClientSettings", "UIWindowSceneActivationRequestOptions",
                     "UIStatusBarData", "_UIStatusBarData", "_UIStatusBarDataBackNavigationEntry",
                     "UIStatusBar_Modern", "_UIStatusBar"]
        for name in named {
            guard let cls = NSClassFromString(name) else { lines.append("\(name): none"); continue }
            let all = !["UIApplication", "UIScene", "UIWindowScene", "UIStatusBarManager",
                        "UIApplicationSceneSettings", "UIApplicationSceneClientSettings", "UIStatusBar_Modern", "_UIStatusBar", "UIStatusBarData", "_UIStatusBarData"].contains(name)
            for meta in [false, true] {
                guard let target: AnyClass = meta ? object_getClass(cls) : cls else { continue }
                var n: UInt32 = 0
                guard let methods = class_copyMethodList(target, &n) else { continue }
                for j in 0..<Int(n) {
                    let sel = NSStringFromSelector(method_getName(methods[j]))
                    let l = sel.lowercased()
                    if all || ["navigation", "breadcrumb", "backto", "sender", "origin"].contains(where: l.contains) {
                        lines.append("\(name) \(meta ? "+" : "-")\(sel)")
                    }
                }
                free(methods)
            }
        }
        return lines
    }

    /// `-returnTest <bundle id>`: after 2 s, try to open that app (`last`: the last app; a
    /// number: just name that process), and note what UIKit offers
    /// for going back, in Documents/returntest.txt.
    static func selfTest(_ bundleID: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            var lines: [String]
            if bundleID == "classes" {
                lines = classProbe()
            } else if bundleID == "last" {
                lines = ["last app: \(toLastApp())"]
            } else if let pid = Int32(bundleID) {
                let found = ProcessIdentity.bundleID(pid: pid)
                lines = ["pid \(pid): \(found.id ?? "nil")"] + found.notes
            } else {
                lines = ["open \(bundleID): \(open(bundleID))"]
            }
            for cls in [UIApplication.self, UIWindowScene.self, UIStatusBarManager.self] as [AnyClass] {
                var count: UInt32 = 0
                guard let methods = class_copyMethodList(cls, &count) else { continue }
                for i in 0..<Int(count) {
                    let name = NSStringFromSelector(method_getName(methods[i]))
                    let lower = name.lowercased()
                    if ["sender", "breadcrumb", "backto", "origin", "returnto", "suspend", "previous"].contains(where: lower.contains) {
                        lines.append("\(NSStringFromClass(cls)) \(name)")
                    }
                }
                free(methods)
            }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let state = UIApplication.shared.applicationState
                let line = "state 1.5 s later: \(state == .active ? "active" : state == .background ? "background" : "inactive")"
                try? (lines + [line]).joined(separator: "\n").write(to: docs.appendingPathComponent("returntest.txt"), atomically: true, encoding: .utf8)
            }
            try? lines.joined(separator: "\n").write(to: docs.appendingPathComponent("returntest.txt"), atomically: true, encoding: .utf8)
        }
    }
    #endif
}
