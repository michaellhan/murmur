import Foundation

/// JSON files in the App Group container. Plain files with atomic writes, rather than
/// a shared UserDefaults suite, because the suite caches values per process and can
/// hand the keyboard a stale copy.
public struct SharedStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The App Group store, or nil when the container isn't reachable
    /// (for the keyboard, that means Full Access is off).
    public static func appGroup() -> SharedStore? {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: MurmurIDs.appGroup) else {
            return nil
        }
        let dir = url.appendingPathComponent("Murmur", isDirectory: true)
        let store = SharedStore(directory: dir)
        // Without Full Access the URL can exist but not be writable.
        guard FileManager.default.isWritableFile(atPath: dir.path) else { return nil }
        return store
    }

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    public func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? Self.decoder.decode(T.self, from: data)
    }

    @discardableResult
    public func write<T: Encodable>(_ value: T, to name: String) -> Bool {
        guard let data = try? Self.encoder.encode(value) else { return false }
        do {
            try data.write(to: url(name), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: Typed accessors

    public var state: SharedState { read(SharedState.self, from: "state.json") ?? SharedState() }
    public func writeState(_ s: SharedState) { write(s, to: "state.json") }

    public var command: CommandMessage? { read(CommandMessage.self, from: "command.json") }
    public func writeCommand(_ c: CommandMessage) { write(c, to: "command.json") }

    public var settings: MurmurSettings { read(MurmurSettings.self, from: "settings.json") ?? MurmurSettings() }
    public func writeSettings(_ s: MurmurSettings) { write(s, to: "settings.json") }

    public var history: [HistoryEntry] { read([HistoryEntry].self, from: "history.json") ?? [] }
    public func writeHistory(_ h: [HistoryEntry]) { write(h, to: "history.json") }

    public var keyboardPing: KeyboardPing? { read(KeyboardPing.self, from: "keyboard.json") }
    public func writeKeyboardPing(_ p: KeyboardPing) { write(p, to: "keyboard.json") }
}
