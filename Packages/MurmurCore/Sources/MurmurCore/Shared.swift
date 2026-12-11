import Foundation

/// Identifiers shared by the app and the keyboard extension.
public enum MurmurIDs {
    public static let appGroup = "group.com.mhan.murmur"
    public static let urlScheme = "murmur"
    /// Opening this URL launches the app and starts dictating right away.
    public static let dictateURL = URL(string: "murmur://dictate")!

    /// The dictate URL, naming the app to go straight back to once the mic is on.
    /// `pid` is the app's process id, for when the keyboard couldn't name the app (iOS 27).
    public static func dictateURL(returningTo bundleID: String?, pid: Int32? = nil) -> URL {
        var items: [URLQueryItem] = []
        if let bundleID, !bundleID.isEmpty { items.append(URLQueryItem(name: "return", value: bundleID)) }
        if let pid, pid > 0 { items.append(URLQueryItem(name: "pid", value: String(pid))) }
        guard !items.isEmpty, var parts = URLComponents(url: dictateURL, resolvingAgainstBaseURL: false) else { return dictateURL }
        parts.queryItems = items
        return parts.url ?? dictateURL
    }

    /// The process id of the app to go back to, from a dictate URL.
    public static func returnPID(in url: URL) -> Int32? {
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "pid" }?.value
        return value.flatMap { Int32($0) }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The app to go back to, from a dictate URL (nil if it names none, or names Murmur).
    public static func returnBundleID(in url: URL) -> String? {
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "return" }?.value
        guard let id, !id.isEmpty, !id.hasPrefix("com.mhan.murmur") else { return nil }
        return id
    }

    /// Darwin notification posted by the keyboard after it writes command.json.
    public static let commandNotification = "com.mhan.murmur.command"
    /// Darwin notification posted by the app after it writes state.json.
    public static let stateNotification = "com.mhan.murmur.state"
    /// Darwin notification posted by either side after it writes settings.json.
    public static let settingsNotification = "com.mhan.murmur.settings"
}

/// What the app is doing right now, as seen by the keyboard.
public enum Phase: String, Codable, Sendable {
    /// No mic session; the keyboard must open the app to start one.
    case idle
    /// Mic session is live and waiting; the keyboard can start dictation without opening the app.
    case live
    /// Capturing an utterance; `partialText` updates as you talk.
    case recording
    /// Mic stopped; producing the final text.
    case finishing
}

public struct FinalText: Codable, Equatable, Sendable {
    public var id: UUID
    public var text: String
    public var createdAt: Date

    public init(id: UUID = UUID(), text: String, createdAt: Date = Date()) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
    }
}

/// Written by the app to state.json; read by the keyboard.
public struct SharedState: Codable, Equatable, Sendable {
    public var phase: Phase
    /// Refreshed about once a second while the app is running a mic session.
    public var heartbeat: Date
    public var partialText: String
    /// Leading characters of `partialText` that Whisper has settled on (lyric fill).
    public var partialStable: Int?
    public var final: FinalText?
    /// Short status line for the keyboard, e.g. "Loading model…".
    public var message: String?
    public var language: String?
    public var sessionExpires: Date?

    public init(
        phase: Phase = .idle,
        heartbeat: Date = .distantPast,
        partialText: String = "",
        partialStable: Int? = nil,
        final: FinalText? = nil,
        message: String? = nil,
        language: String? = nil,
        sessionExpires: Date? = nil
    ) {
        self.phase = phase
        self.heartbeat = heartbeat
        self.partialText = partialText
        self.partialStable = partialStable
        self.final = final
        self.message = message
        self.language = language
        self.sessionExpires = sessionExpires
    }

    /// The app counts as alive if its heartbeat is fresh. A stale heartbeat means
    /// iOS suspended or killed it, whatever `phase` says.
    public func appIsAlive(now: Date = Date(), tolerance: TimeInterval = 3) -> Bool {
        now.timeIntervalSince(heartbeat) < tolerance
    }

    /// The phase the keyboard should act on, after accounting for a dead app.
    public func effectivePhase(now: Date = Date()) -> Phase {
        appIsAlive(now: now) ? phase : .idle
    }
}

public enum Command: String, Codable, Sendable {
    case start, stop, cancel
    /// The message was sent: turn the mic off and end the session (if nothing is being said).
    case end
}

/// Written by the keyboard to command.json; read by the app.
public struct CommandMessage: Codable, Equatable, Sendable {
    public var id: UUID
    public var command: Command
    public var sentAt: Date

    public init(id: UUID = UUID(), command: Command, sentAt: Date = Date()) {
        self.id = id
        self.command = command
        self.sentAt = sentAt
    }
}

/// Written by the keyboard so the app can show whether setup is done.
public struct KeyboardPing: Codable, Equatable, Sendable {
    public var lastSeen: Date
    public var hasFullAccess: Bool

    public init(lastSeen: Date = Date(), hasFullAccess: Bool) {
        self.lastSeen = lastSeen
        self.hasFullAccess = hasFullAccess
    }
}
