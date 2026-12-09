import Foundation

public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var rawText: String?
    public var language: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), text: String, rawText: String? = nil, language: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.text = text
        self.rawText = rawText
        self.language = language
        self.createdAt = createdAt
    }
}

public enum History {
    public static let limit = 50

    /// Newest first, capped at `limit`, empty text skipped.
    public static func adding(_ entry: HistoryEntry, to history: [HistoryEntry]) -> [HistoryEntry] {
        guard !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return history }
        return Array(([entry] + history).prefix(limit))
    }
}

/// Decides when to fall back to the small model. iOS kills a backgrounded app that holds
/// too much memory; if that keeps happening mid-session, the large model is too big.
public enum FallbackPolicy {
    public static let killsBeforeFallback = 3
    public static let window: TimeInterval = 24 * 3600

    public static func recent(_ kills: [Date], now: Date = Date()) -> [Date] {
        kills.filter { now.timeIntervalSince($0) < window }
    }

    public static func shouldFallBack(kills: [Date], now: Date = Date()) -> Bool {
        recent(kills, now: now).count >= killsBeforeFallback
    }
}

/// When the keyboard's mic button can talk to the app directly and when it has to open it.
public enum KeyboardAction: Equatable, Sendable {
    case openApp
    case send(Command)
}

public enum MicButtonPolicy {
    public static func action(for state: SharedState, now: Date = Date()) -> KeyboardAction {
        switch state.effectivePhase(now: now) {
        case .idle: return .openApp
        case .live: return .send(.start)
        case .recording: return .send(.stop)
        case .finishing: return .send(.stop) // harmless repeat; the app ignores it
        }
    }
}
