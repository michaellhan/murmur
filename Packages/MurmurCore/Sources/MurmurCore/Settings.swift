import Foundation

public enum LanguageMode: String, Codable, CaseIterable, Sendable {
    /// Detect per utterance, choosing only between English and Chinese.
    case auto
    case english
    case chinese

    public var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .english: return "EN"
        case .chinese: return "中"
        }
    }

    public var next: LanguageMode {
        switch self {
        case .auto: return .english
        case .english: return .chinese
        case .chinese: return .auto
        }
    }
}

public enum ChineseScript: String, Codable, CaseIterable, Sendable {
    case simplified
    case traditional
}

public enum ModelChoice: String, Codable, CaseIterable, Sendable {
    /// Large unless repeated background kills switched to the fallback.
    case auto
    case large
    case small
    case base

    public static let largeVariant = "openai_whisper-large-v3-v20240930_626MB"
    public static let smallVariant = "openai_whisper-small_216MB"
    public static let baseVariant = "openai_whisper-base"

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Large, Small if iOS keeps closing it)"
        case .large: return "Large v3 Turbo (best, 626 MB)"
        case .small: return "Small (faster, 216 MB)"
        case .base: return "Base (fastest, least accurate)"
        }
    }

    /// The WhisperKit variant to load.
    public func variant(fallbackActive: Bool) -> String {
        switch self {
        case .auto: return fallbackActive ? Self.smallVariant : Self.largeVariant
        case .large: return Self.largeVariant
        case .small: return Self.smallVariant
        case .base: return Self.baseVariant
        }
    }
}

public enum CleanupModel: String, Codable, CaseIterable, Sendable {
    case haiku = "claude-haiku-5-5"
    case sonnet = "claude-sonnet-5-5"
    case opus = "claude-opus-5-5"

    public var displayName: String {
        switch self {
        case .haiku: return "Haiku 5.5 (fastest)"
        case .sonnet: return "Sonnet 5.5"
        case .opus: return "Opus 5.5 (slowest)"
        }
    }
}

/// Settings shared through settings.json. The API key is not here: it stays in the app's Keychain.
public struct MurmurSettings: Codable, Equatable, Sendable {
    public var languageMode: LanguageMode
    public var chineseScript: ChineseScript
    public var modelChoice: ModelChoice
    public var sessionMinutes: Int
    /// Keep the mic capturing between dictations (instant start, 0.3 s pre-roll) instead of
    /// turning it on for each one. On by default: iOS won't turn the mic on for an app in the
    /// background (checked on iOS 27, error '!int'), so with it off every dictation after the
    /// first has to open Murmur again. The cost: the mic indicator stays on for the session.
    public var keepMicOn: Bool
    public var vocabulary: [String]
    public var cleanupEnabled: Bool
    public var cleanupModel: CleanupModel

    public init(
        languageMode: LanguageMode = .auto,
        chineseScript: ChineseScript = .simplified,
        modelChoice: ModelChoice = .auto,
        sessionMinutes: Int = 10,
        keepMicOn: Bool = true,
        vocabulary: [String] = [],
        cleanupEnabled: Bool = false,
        cleanupModel: CleanupModel = .haiku
    ) {
        self.languageMode = languageMode
        self.chineseScript = chineseScript
        self.modelChoice = modelChoice
        self.sessionMinutes = sessionMinutes
        self.keepMicOn = keepMicOn
        self.vocabulary = vocabulary
        self.cleanupEnabled = cleanupEnabled
        self.cleanupModel = cleanupModel
    }

    // Decode field by field so a settings file from an older build never resets everything.
    private enum CodingKeys: String, CodingKey {
        case languageMode, chineseScript, modelChoice, sessionMinutes, keepMicOn, vocabulary, cleanupEnabled, cleanupModel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MurmurSettings()
        languageMode = (try? c.decode(LanguageMode.self, forKey: .languageMode)) ?? d.languageMode
        chineseScript = (try? c.decode(ChineseScript.self, forKey: .chineseScript)) ?? d.chineseScript
        modelChoice = (try? c.decode(ModelChoice.self, forKey: .modelChoice)) ?? d.modelChoice
        sessionMinutes = (try? c.decode(Int.self, forKey: .sessionMinutes)) ?? d.sessionMinutes
        keepMicOn = (try? c.decode(Bool.self, forKey: .keepMicOn)) ?? d.keepMicOn
        vocabulary = (try? c.decode([String].self, forKey: .vocabulary)) ?? d.vocabulary
        cleanupEnabled = (try? c.decode(Bool.self, forKey: .cleanupEnabled)) ?? d.cleanupEnabled
        cleanupModel = (try? c.decode(CleanupModel.self, forKey: .cleanupModel)) ?? d.cleanupModel
    }
}
