import MurmurCore
import UIKit

/// Which app the keyboard is typing into, so the Murmur app can send you straight back to it
/// once the mic is on (instead of you tapping the "◀ App" corner). iOS has no public way to
/// ask; UIKit keeps it in private fields, which differ between iOS versions, so several are
/// tried. nil when none of them says.
enum HostApp {
    /// The host's bundle id if it can be found, and its process id (which the app can try to
    /// name itself).
    static func find(for controller: UIInputViewController) -> (id: String?, pid: Int32?) {
        let found = inspect(controller)
        return (found.id, found.pid)
    }

    /// The id found, plus what each place held (written to Library/kbhost.txt in debug builds).
    static func inspect(_ controller: UIInputViewController) -> (id: String?, pid: Int32?, lines: [String]) {
        var lines: [String] = []
        var found: String?
        var pid: Int32?

        var objects: [(String, NSObject)] = [("self", controller)]
        var parent = controller.parent
        var depth = 0
        while let p = parent, depth < 4 {
            objects.append(("parent\(depth)", p))
            parent = p.parent
            depth += 1
        }
        if let proxy = controller.textDocumentProxy as? NSObject { objects.append(("proxy", proxy)) }
        if let context = controller.extensionContext { objects.append(("context", context)) }

        let names = ["_hostBundleID", "_hostBundleIdentifier", "_hostApplicationBundleIdentifier",
                     "hostBundleID", "hostBundleIdentifier", "_hostPID", "_hostProcessIdentifier"]
        for (label, object) in objects {
            lines.append("\(label): \(type(of: object))")
            for name in names where object.responds(to: NSSelectorFromString(name)) {
                let value = object.value(forKey: name)
                lines.append("  \(name) = \(value.map { String(describing: $0) } ?? "nil")")
                note(value, &found, &pid)
            }
            // Instance variables about the host, read only when they hold an object or an int
            // (anything else can't be read safely by key).
            var cls: AnyClass? = type(of: object)
            while let c = cls, c != NSObject.self, c != UIResponder.self, c != UIViewController.self {
                var count: UInt32 = 0
                if let ivars = class_copyIvarList(c, &count) {
                    for i in 0..<Int(count) {
                        guard let cName = ivar_getName(ivars[i]), let ivarName = String(validatingUTF8: cName),
                              ivarName.lowercased().contains("host") else { continue }
                        let encoding = ivar_getTypeEncoding(ivars[i]).flatMap { String(validatingUTF8: $0) } ?? "?"
                        var shown = "(not read)"
                        if encoding.hasPrefix("@") {
                            let value = object_getIvar(object, ivars[i])
                            shown = value.map { String(describing: $0) } ?? "nil"
                            note(value, &found, &pid)
                        } else if ivarName == "_hostAuditToken", encoding.hasPrefix("{"), found == nil {
                            // Read the token's raw bytes (it's a plain struct of 8 integers).
                            let base = Unmanaged.passUnretained(object).toOpaque()
                            let token = base.advanced(by: ivar_getOffset(ivars[i])).load(as: audit_token_t.self)
                            var notes: [String] = []
                            if let id = ProcessIdentity.bundleID(auditToken: token, notes: &notes) { found = id }
                            shown = notes.joined(separator: "; ")
                        } else if encoding == "i" {
                            let value = object.value(forKey: ivarName) as? NSNumber
                            shown = value.map { "\($0)" } ?? "nil"
                            note(value, &found, &pid)
                        }
                        lines.append("  ivar \(NSStringFromClass(c)).\(ivarName) \(encoding) = \(shown)")
                    }
                    free(ivars)
                }
                cls = class_getSuperclass(c)
            }
        }

        if found == nil, let pid, pid > 0 {
            let resolved = ProcessIdentity.bundleID(pid: pid)
            lines.append("pid \(pid)")
            lines += resolved.notes.map { "  " + $0 }
            found = resolved.id
        }
        if let id = found, id.hasPrefix("com.mhan.murmur") { found = nil }
        lines.append("found \(found ?? "nil")")
        return (found, pid, lines)
    }

    private static func note(_ value: Any?, _ found: inout String?, _ pid: inout Int32?) {
        if found == nil, let s = value as? String, s.contains("."), !s.contains(" ") { found = s }
        if pid == nil, let n = value as? NSNumber, n.int32Value > 0 { pid = n.int32Value }
    }
}
