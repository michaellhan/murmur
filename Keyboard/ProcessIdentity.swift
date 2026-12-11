import Darwin
import Foundation

/// The bundle id of another running app, from its process id. iOS 27 no longer tells a
/// keyboard which app it is typing into, only that app's process id; these are the system's
/// own (private) ways of naming a process. Shared by the keyboard and the app.
enum ProcessIdentity {
    /// The id, plus what each way returned (for the debug notes).
    static func bundleID(pid: Int32) -> (id: String?, notes: [String]) {
        var notes: [String] = []
        if let id = viaRunningBoard(pid, &notes) { return (id, notes) }
        if let id = viaPath(pid, &notes) { return (id, notes) }
        if let id = viaName(pid, &notes) { return (id, notes) }
        return (nil, notes)
    }

    /// The code-signing identity behind an audit token: for apps, its bundle id. The keyboard
    /// holds the host's token (UIKit uses it to check the host).
    static func bundleID(auditToken token: audit_token_t, notes: inout [String]) -> String? {
        typealias Create = @convention(c) (CFAllocator?, audit_token_t) -> Unmanaged<AnyObject>?
        typealias Identifier = @convention(c) (AnyObject, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFString>?
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let createSym = dlsym(rtldDefault, "SecTaskCreateWithAuditToken"),
              let identifierSym = dlsym(rtldDefault, "SecTaskCopySigningIdentifier") else {
            notes.append("sectask: no symbols")
            return nil
        }
        guard let task = unsafeBitCast(createSym, to: Create.self)(nil, token)?.takeRetainedValue() else {
            notes.append("sectask: no task")
            return nil
        }
        var error: Unmanaged<CFError>?
        let id = unsafeBitCast(identifierSym, to: Identifier.self)(task, &error)?.takeRetainedValue() as String?
        notes.append("sectask: \(id ?? "nil") \(error.map { "\($0.takeRetainedValue())" } ?? "")")
        // Third-party apps can be signed as TEAMID.bundle.id.
        if let id, let dot = id.firstIndex(of: "."), id[..<dot].count == 10, id[..<dot].allSatisfy({ $0.isUppercase || $0.isNumber }) {
            return String(id[id.index(after: dot)...])
        }
        return id
    }

    /// RunningBoard (which tracks every app process) describes a handle as
    /// `[app<com.apple.MobileSMS(…)>:24122]`.
    private static func viaRunningBoard(_ pid: Int32, _ notes: inout [String]) -> String? {
        guard let identifierClass = NSClassFromString("RBSProcessIdentifier"),
              let handleClass = NSClassFromString("RBSProcessHandle") else {
            notes.append("rbs: no classes")
            return nil
        }
        let withPid = NSSelectorFromString("identifierWithPid:")
        let forIdentifier = NSSelectorFromString("handleForIdentifier:error:")
        guard let idMeta = object_getClass(identifierClass), class_respondsToSelector(idMeta, withPid),
              let handleMeta = object_getClass(handleClass), class_respondsToSelector(handleMeta, forIdentifier) else {
            notes.append("rbs: no selectors")
            return nil
        }
        typealias WithPid = @convention(c) (AnyClass, Selector, Int32) -> Unmanaged<AnyObject>?
        typealias ForIdentifier = @convention(c) (AnyClass, Selector, AnyObject,
                                                  UnsafeMutablePointer<Unmanaged<NSError>?>?) -> Unmanaged<AnyObject>?
        let makeID = unsafeBitCast(method_getImplementation(class_getClassMethod(identifierClass, withPid)!), to: WithPid.self)
        guard let identifier = makeID(identifierClass, withPid, pid)?.takeUnretainedValue() else {
            notes.append("rbs: no identifier")
            return nil
        }
        var error: Unmanaged<NSError>?
        let makeHandle = unsafeBitCast(method_getImplementation(class_getClassMethod(handleClass, forIdentifier)!), to: ForIdentifier.self)
        guard let handle = makeHandle(handleClass, forIdentifier, identifier, &error)?.takeUnretainedValue() as? NSObject else {
            notes.append("rbs: no handle (\(error?.takeUnretainedValue().localizedDescription ?? "no error"))")
            return nil
        }
        // Prefer a direct property; fall back to reading the description.
        for path in ["bundle.identifier", "identity.embeddedApplicationIdentifier", "identity.xpcServiceIdentifier"] {
            var object: NSObject? = handle
            for key in path.split(separator: ".") {
                let sel = NSSelectorFromString(String(key))
                guard let o = object, o.responds(to: sel) else { object = nil; break }
                object = o.value(forKey: String(key)) as? NSObject
            }
            notes.append("rbs \(path): \(object.map { "\($0)" } ?? "nil")")
            if let id = object as? String, id.contains(".") { return id }
        }
        let description = handle.description
        notes.append("rbs description: \(description)")
        if let start = description.range(of: "app<") {
            let rest = description[start.upperBound...]
            let id = rest.prefix { $0 != "(" && $0 != ">" && $0 != ":" }
            if id.contains(".") { return String(id) }
        }
        return nil
    }

    /// The process's short name (sysctl), then the installed app whose executable has it.
    private static func viaName(_ pid: Int32, _ notes: inout [String]) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else {
            notes.append("name: refused (errno \(errno))")
            return nil
        }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        notes.append("name: \(name.isEmpty ? "(empty)" : name)")
        guard !name.isEmpty else { return nil }
        if let id = appWithExecutable(name, &notes) { return id }
        // Apple's own apps live at /Applications/<name>.app.
        if let id = Bundle(path: "/Applications/\(name).app")?.bundleIdentifier { return id }
        return nil
    }

    /// The installed app whose executable is `name` (p_comm keeps only 16 characters).
    private static func appWithExecutable(_ name: String, _ notes: inout [String]) -> String? {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else { return nil }
        let defaultSel = NSSelectorFromString("defaultWorkspace")
        let allSel = NSSelectorFromString("allInstalledApplications")
        guard workspaceClass.responds(to: defaultSel),
              let workspace = workspaceClass.perform(defaultSel)?.takeUnretainedValue() as? NSObject,
              workspace.responds(to: allSel),
              let apps = workspace.perform(allSel)?.takeUnretainedValue() as? [NSObject] else {
            notes.append("apps: none")
            return nil
        }
        notes.append("apps: \(apps.count)")
        for app in apps {
            guard app.responds(to: NSSelectorFromString("bundleExecutable")),
                  let executable = app.value(forKey: "bundleExecutable") as? String,
                  executable == name || (name.count >= 15 && executable.hasPrefix(name)),
                  let id = app.value(forKey: "bundleIdentifier") as? String else { continue }
            return id
        }
        return nil
    }

    /// The executable's path, then the bundle id from the app's Info.plist.
    private static func viaPath(_ pid: Int32, _ notes: inout [String]) -> String? {
        typealias PidPath = @convention(c) (Int32, UnsafeMutableRawPointer, UInt32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_pidpath") else {
            notes.append("path: no proc_pidpath")
            return nil
        }
        var buffer = [CChar](repeating: 0, count: 4096)
        let n = buffer.withUnsafeMutableBytes { unsafeBitCast(symbol, to: PidPath.self)(pid, $0.baseAddress!, UInt32($0.count)) }
        guard n > 0 else {
            notes.append("path: refused (errno \(errno))")
            return nil
        }
        let path = String(cString: buffer)
        notes.append("path: \(path)")
        guard let app = path.range(of: ".app/") else { return nil }
        return Bundle(path: String(path[..<app.lowerBound]) + ".app")?.bundleIdentifier
    }
}
