import AVFoundation

/// Hands out 16 kHz mono mic samples, and keeps the app running in the background
/// (UIBackgroundModes: audio) so the keyboard can start dictations without jumping to the app.
///
/// Two engines share one playAndRecord session: `standby` only plays silence, which keeps the
/// app alive with the mic off (no orange dot, haptics as usual); `engine` is the mic, started
/// for each dictation, or for the whole session when the mic is kept on.
final class AudioCapture {
    enum CaptureError: LocalizedError {
        case noInput
        var errorDescription: String? { "No microphone input available." }
    }

    private var engine = AVAudioEngine()
    private var standby = AVAudioEngine()
    private var silence: AVAudioSourceNode?
    private var standbyObserver: NSObjectProtocol?
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private var configObserver: NSObjectProtocol?
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    /// Called on the audio thread.
    var onSamples: (([Float]) -> Void)?
    /// Called on the main queue when iOS stops the mic (phone call, Siri, another app taking it).
    var onInterrupted: (() -> Void)?

    /// The mic is capturing.
    private(set) var isRunning = false
    /// The silent keep-alive is playing.
    private(set) var isStandby = false
    /// The app can take dictations from the keyboard: standing by or capturing.
    var isReady: Bool { isRunning || isStandby }
    private var observers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.isReady,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            self.stop()
            self.onInterrupted?()
        })
        observeEngineConfiguration()
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            // The old engine is dead after a media-services reset; build a new one.
            guard let self else { return }
            let wasRunning = self.isReady
            self.isRunning = false
            self.isStandby = false
            self.engine = AVAudioEngine()
            self.standby = AVAudioEngine()
            self.silence = nil
            self.converter = nil
            self.converterInput = nil
            self.observeEngineConfiguration()
            if wasRunning { self.onInterrupted?() }
        })
    }

    private func observeEngineConfiguration() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // Route changed (headphones, Bluetooth): restart so the tap picks up the new format.
            guard let self, self.isRunning else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            self.isRunning = false
            do { try self.start() } catch { self.onInterrupted?() }
        }
        if let standbyObserver { NotificationCenter.default.removeObserver(standbyObserver) }
        standbyObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: standby, queue: .main) { [weak self] _ in
            // A route change stops the engine; without the silence playing iOS suspends the app.
            guard let self, self.isStandby else { return }
            self.isStandby = false
            do { try self.startStandby() } catch { if !self.isRunning { self.onInterrupted?() } }
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        if let standbyObserver { NotificationCenter.default.removeObserver(standbyObserver) }
    }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        // mixWithOthers: don't stop the user's music or podcast just because Murmur is ready.
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        // iOS mutes haptics and system sounds while an app records unless it opts out; with the
        // mic kept on through a session that silenced the keyboard's taps the whole time.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        // iOS mutes haptics (keyboard taps included) and system sounds while an app records.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
    }

    /// Keep the app alive with the mic off by playing silence.
    func startStandby() throws {
        guard !isStandby else { return }
        try activateSession()
        if silence == nil {
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            let silence = AVAudioSourceNode(format: format) { isSilence, _, _, buffers in
                for buf in UnsafeMutableAudioBufferListPointer(buffers) {
                    if let data = buf.mData { memset(data, 0, Int(buf.mDataByteSize)) }
                }
                isSilence.pointee = true
                return noErr
            }
            standby.attach(silence)
            standby.connect(silence, to: standby.mainMixerNode, format: format)
            self.silence = silence
        }
        standby.prepare()
        try standby.start()
        isStandby = true
    }

    /// Start the mic. Throws if iOS won't allow it (e.g. from the background without standby).
    func start() throws {
        guard !isRunning else { return }
        try activateSession()

        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw CaptureError.noInput }

        input.removeTap(onBus: 0)
        // format nil: use whatever the hardware delivers. Passing a format read a moment
        // earlier crashes if the route changes in between. The converter follows the buffers.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            self?.convert(buffer)
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    /// Turn the mic off; standby (if any) keeps the app alive.
    func stopMic() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        isRunning = false
    }

    /// Mic and standby off; the app may now be suspended.
    func stop() {
        stopMic()
        if standby.isRunning { standby.stop() }
        isStandby = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Runs on the audio thread only.
    private func convert(_ buffer: AVAudioPCMBuffer) {
        if converter == nil || converterInput != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: outFormat)
            converterInput = buffer.format
        }
        guard let converter else { return }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = out.floatChannelData, out.frameLength > 0 else { return }
        onSamples?(Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength))))
    }
}

/// Thread-safe utterance buffer. While not collecting it keeps a short pre-roll so the
/// first syllable isn't lost when you start talking the instant you tap.
final class SampleBuffer {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var preroll: [Float] = []
    private var collecting = false
    private let prerollSamples = 16_000 * 3 / 10 // 0.3 s

    /// Forget the pre-roll: call before the mic starts again, so audio from a previous
    /// mic period isn't stitched onto the front of the next utterance.
    func clearPreroll() {
        lock.lock(); defer { lock.unlock() }
        preroll.removeAll(keepingCapacity: true)
    }

    func begin() {
        lock.lock(); defer { lock.unlock() }
        samples = preroll
        samples.reserveCapacity(16_000 * 60)
        collecting = true
    }

    func end() {
        lock.lock(); defer { lock.unlock() }
        collecting = false
    }

    func append(_ new: [Float]) {
        lock.lock(); defer { lock.unlock() }
        if collecting {
            samples.append(contentsOf: new)
        } else {
            preroll.append(contentsOf: new)
            if preroll.count > prerollSamples { preroll.removeFirst(preroll.count - prerollSamples) }
        }
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return samples.count
    }

    func slice(from start: Int, limit: Int? = nil) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        guard start < samples.count else { return [] }
        let end = limit.map { min(samples.count, start + $0) } ?? samples.count
        return Array(samples[start..<end])
    }

    func all() -> [Float] { slice(from: 0) }
}
