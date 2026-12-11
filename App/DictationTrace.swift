import Foundation
import QuartzCore

/// Debug builds: times each dictation end to end, one JSON line per dictation in
/// Documents/dictation.jsonl, and keeps its audio (Documents/utterances/<id>.f32: 16 kHz mono
/// Float32) so the same speech can be replayed through other models and settings. Times are
/// milliseconds from the moment the app began starting the dictation.
@MainActor
final class DictationTrace {
    #if DEBUG
    static let enabled = true
    #else
    static let enabled = false
    #endif

    private var t0 = CACurrentMediaTime()
    private var fields: [String: Any] = [:]
    private var passes: [[String: Any]] = []
    private var lastPartial = ""
    private var active = false

    private var now: Double { ((CACurrentMediaTime() - t0) * 1000).rounded() }

    func begin(commandAgeMs: Double?) {
        guard Self.enabled else { return }
        t0 = CACurrentMediaTime()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        fields = ["id": f.string(from: Date())]
        if let commandAgeMs { fields["startCmdAgeMs"] = commandAgeMs.rounded() }
        passes = []
        lastPartial = ""
        active = true
    }

    /// Notes when something first happened.
    func mark(_ name: String) {
        guard active, fields[name] == nil else { return }
        fields[name] = now
    }

    func set(_ name: String, _ value: Any) {
        guard active else { return }
        fields[name] = value
    }

    /// One model call: language detection, a streaming pass or the final pass.
    func pass(_ kind: String, audioSeconds: Double, startedAt: CFTimeInterval, chars: Int, confirmedSeconds: Double) {
        guard active else { return }
        passes.append(["kind": kind, "at": now, "ms": ((CACurrentMediaTime() - startedAt) * 1000).rounded(),
                       "audioS": (audioSeconds * 100).rounded() / 100, "chars": chars,
                       "confirmedS": (confirmedSeconds * 100).rounded() / 100])
    }

    /// The text shown while speaking changed: when the first words appeared, and how many
    /// characters already on screen were taken back.
    func partial(_ text: String) {
        guard active, text != lastPartial else { return }
        if lastPartial.isEmpty, !text.isEmpty { mark("firstTextMs") }
        let kept = zip(lastPartial, text).prefix { $0 == $1 }.count
        fields["partials"] = (fields["partials"] as? Int ?? 0) + 1
        fields["rewrittenChars"] = (fields["rewrittenChars"] as? Int ?? 0) + lastPartial.count - kept
        lastPartial = text
    }

    func finish(text: String, raw: String, language: String?, audio: [Float]) {
        guard active else { return }
        active = false
        mark("doneMs")
        fields["text"] = text
        if raw != text { fields["raw"] = raw }
        fields["language"] = language ?? ""
        fields["audioS"] = (Double(audio.count) / 16_000 * 100).rounded() / 100
        fields["passes"] = passes
        let id = fields["id"] as? String ?? "x"
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let line = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
        Task.detached(priority: .utility) {
            let log = docs.appendingPathComponent("dictation.jsonl")
            if let h = try? FileHandle(forWritingTo: log) {
                h.seekToEndOfFile(); h.write(line + Data("\n".utf8)); try? h.close()
            } else {
                try? (line + Data("\n".utf8)).write(to: log)
            }
            let dir = docs.appendingPathComponent("utterances", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? audio.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: dir.appendingPathComponent("\(id).f32"))
            // Keep the newest 150 recordings.
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
            for name in files.dropLast(150) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        }
    }
}
