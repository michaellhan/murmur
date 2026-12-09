import Foundation
import MurmurCore
import WhisperKit

/// Owns the WhisperKit model: download, load, and per-pass transcription.
actor Transcriber {
    enum LoadState: Equatable, Sendable {
        case downloading(Double)
        case loading(firstTime: Bool)
        case ready
    }

    enum TranscriberError: LocalizedError {
        case notLoaded
        var errorDescription: String? { "Model isn't loaded yet." }
    }

    private var kit: WhisperKit?
    private(set) var variant: String?

    /// Application Support (not Documents) so a 600 MB model isn't sent to iCloud Backup.
    static let modelsBase: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var url = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return base
    }()

    var isLoaded: Bool { kit != nil }

    /// Tail of the load queue. Actor methods can interleave at awaits, so without this a
    /// second load could start while the first is mid-download and put two models in memory.
    private var loadChain: Task<Void, Never>?

    func ensureLoaded(variant wanted: String, onState: @escaping @Sendable (LoadState) -> Void) async throws {
        let previous = loadChain
        let task = Task<Void, Error> {
            await previous?.value
            try await self.load(variant: wanted, onState: onState)
        }
        loadChain = Task { _ = try? await task.value }
        try await task.value
    }

    private func load(variant wanted: String, onState: @escaping @Sendable (LoadState) -> Void) async throws {
        if variant == wanted, kit != nil {
            onState(.ready)
            return
        }
        if let kit {
            await kit.unloadModels()
            self.kit = nil
            self.variant = nil
        }

        let folder: URL
        if let local = Self.localFolder(for: wanted) {
            folder = local
        } else {
            onState(.downloading(0))
            folder = try await WhisperKit.download(
                variant: wanted,
                downloadBase: Self.modelsBase,
                progressCallback: { progress in onState(.downloading(progress.fractionCompleted)) }
            )
            Self.rememberFolder(folder, for: wanted)
        }

        // Core ML "specializes" a model for this chip the first time it loads (and after
        // iOS updates), which can take a few minutes for the large model. Prewarming loads
        // the parts one at a time so peak memory stays lower during that step.
        let firstTime = Self.needsPrewarm(wanted)
        onState(.loading(firstTime: firstTime))
        let config = WhisperKitConfig(
            model: wanted,
            downloadBase: Self.modelsBase,
            modelFolder: folder.path,
            // Mel on CPU and the models on the Neural Engine: GPU work isn't allowed while
            // the app is in the background, which is where it runs during dictation.
            computeOptions: ModelComputeOptions(
                melCompute: .cpuOnly,
                audioEncoderCompute: .cpuAndNeuralEngine,
                textDecoderCompute: .cpuAndNeuralEngine
            ),
            verbose: false,
            logLevel: .error,
            prewarm: firstTime,
            load: true,
            download: false
        )
        kit = try await WhisperKit(config)
        variant = wanted
        Self.markPrewarmed(wanted)
        onState(.ready)
    }

    func unload() async {
        await kit?.unloadModels()
        kit = nil
        variant = nil
    }

    /// Language probabilities from the first 30 s of audio.
    func detectLanguage(_ audio: [Float]) async throws -> [String: Float] {
        guard let kit else { throw TranscriberError.notLoaded }
        return try await kit.detectLangauge(audioArray: Array(audio.prefix(16_000 * 30))).langProbs
    }

    func transcribe(_ audio: [Float], language: String, prompt: String?) async throws -> [TranscriptSegment] {
        guard let kit else { throw TranscriberError.notLoaded }
        var promptTokens: [Int]?
        if let prompt, let tokenizer = kit.tokenizer {
            let begin = tokenizer.specialTokens.specialTokenBegin
            promptTokens = tokenizer.encode(text: " " + prompt).filter { $0 < begin }
        }
        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: language,
            temperature: 0,
            temperatureFallbackCount: 2,
            usePrefillPrompt: true,
            detectLanguage: false,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false,
            promptTokens: promptTokens,
            suppressBlank: true,
            chunkingStrategy: .vad
        )
        let results = try await kit.transcribe(audioArray: audio, decodeOptions: options)
        return results.flatMap { result in
            result.segments.map {
                TranscriptSegment(start: $0.start, end: $0.end, text: Self.stripTokens($0.text), compressionRatio: $0.compressionRatio)
            }
        }
    }

    // MARK: Model bookkeeping

    private static func stripTokens(_ text: String) -> String {
        text.replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression)
    }

    private static func folderKey(_ variant: String) -> String { "modelFolder.\(variant)" }

    /// Stored relative to `modelsBase`: the app container path changes between installs.
    private static func localFolder(for variant: String) -> URL? {
        guard let rel = UserDefaults.standard.string(forKey: folderKey(variant)) else { return nil }
        let url = modelsBase.appendingPathComponent(rel, isDirectory: true)
        let encoder = url.appendingPathComponent("AudioEncoder.mlmodelc")
        let decoder = url.appendingPathComponent("TextDecoder.mlmodelc")
        guard FileManager.default.fileExists(atPath: encoder.path),
              FileManager.default.fileExists(atPath: decoder.path) else { return nil }
        return url
    }

    private static func rememberFolder(_ folder: URL, for variant: String) {
        let base = modelsBase.standardizedFileURL.path
        let path = folder.standardizedFileURL.path
        let rel = path.hasPrefix(base) ? String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : path
        UserDefaults.standard.set(rel, forKey: folderKey(variant))
    }

    private static func prewarmKey(_ variant: String) -> String { "prewarmed.\(variant)" }

    private static var osVersion: String { ProcessInfo.processInfo.operatingSystemVersionString }

    private static func needsPrewarm(_ variant: String) -> Bool {
        UserDefaults.standard.string(forKey: prewarmKey(variant)) != osVersion
    }

    private static func markPrewarmed(_ variant: String) {
        UserDefaults.standard.set(osVersion, forKey: prewarmKey(variant))
    }
}
