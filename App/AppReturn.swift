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

    /// Back to whichever app was in front before Murmur (what the "◀ App" corner does), for
    /// when the keyboard couldn't tell which app it was in (iOS 27 hides it). False if this
    /// iOS lacks the call.
    @discardableResult
    static func toLastApp() -> Bool {
        let sel = NSSelectorFromString("suspendReturningToLastApp:")
        let app = UIApplication.shared
        guard app.responds(to: sel) else { return false }
        typealias Suspend = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(app.method(for: sel), to: Suspend.self)(app, sel, true)
        return true
    }

    /// Back to the app you were typing in: by name if the keyboard knew it, or if its process
    /// id can be named here; else the last app.
    @discardableResult
    static func back(to bundleID: String?, pid: Int32?) -> Bool {
        var id = bundleID
        if id == nil, let pid { id = ProcessIdentity.bundleID(pid: pid).id }
        if let id, !id.hasPrefix("com.mhan.murmur"), open(id) { return true }
        return toLastApp()
    }

    #if DEBUG
    /// `-returnTest <bundle id>`: after 2 s, try to open that app (`last`: the last app; a
    /// number: just name that process), and note what UIKit offers
    /// for going back, in Documents/returntest.txt.
    static func selfTest(_ bundleID: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            var lines: [String]
            if bundleID == "last" {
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
