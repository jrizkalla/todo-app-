import AVFoundation
import Foundation
import OSLog
import Speech

/// Live, on-device speech-to-text for the Brain Dump overlay.
///
/// Built on `SpeechAnalyzer` rather than `SFSpeechRecognizer`: it runs
/// entirely on the device, has no one-minute cap on a request, and reports
/// *volatile* results — its running guess at the words still being spoken —
/// alongside the stretches it has settled on. The volatile tail is what lets
/// the overlay show words as they are said instead of a sentence or two late.
///
/// The transcriber only hears. What the words mean is `BrainDumpInterpreter`'s
/// business, and stitching the two together is `BrainDumpSession`'s; this type
/// hands its text out through `onFinal` and `onVolatile` and keeps none of it.
@MainActor
@Observable
final class BrainDumpTranscriber {
    enum Phase: Equatable {
        case idle
        /// Asking for the microphone, choosing a model, starting the engine.
        case preparing
        /// Fetching the speech model for the user's language, which happens
        /// once per language. The fraction done, 0...1.
        case downloading(Double)
        case listening
        /// Stopped hearing; settling the last words.
        case finishing
        /// Listening cannot happen. The message is for the user.
        case unavailable(String)
    }

    private(set) var phase: Phase = .idle

    /// How loud the microphone is, 0...1, smoothed for the mic button's pulse.
    private(set) var level: Double = 0

    /// A stretch of speech the recognizer has settled on. It will not change
    /// again, so the receiver can append it for good.
    var onFinal: ((String) -> Void)?

    /// The recognizer's current guess at the words after the last settled
    /// stretch. Replaces the previous guess; `""` once it settles.
    var onVolatile: ((String) -> Void)?

    var isListening: Bool { phase == .listening }

    private var analyzer: SpeechAnalyzer?
    private var inputs: AsyncStream<AnalyzerInput>.Continuation?
    private var levels: AsyncStream<Double>.Continuation?
    private var engine: AVAudioEngine?
    private var resultsTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var feedTask: Task<Void, Never>?
    /// Bumped by `cancel`, so a `start` still getting ready when the overlay
    /// closes knows to undo itself rather than open the microphone.
    private var generation = 0

    // MARK: Starting

    /// Start hearing. Returns once listening has begun or has failed; `phase`
    /// says which.
    func start() async {
        switch phase {
        case .idle, .unavailable: break
        default: return
        }
        phase = .preparing
        generation += 1
        let token = generation

        do {
            let source = Self.audioSource
            if source == .microphone {
                guard await Self.requestMicrophone() else { throw BrainDumpSpeechError.microphoneDenied }
            }

            let module = try await Self.makeModule()
            try await install(module.module)
            // Each wait is a chance for the overlay to have closed; check
            // before anything that would have to be undone.
            guard token == generation else { return }

            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [module.module]
            ) else { throw BrainDumpSpeechError.unsupportedLanguage }

            let (stream, inputs) = AsyncStream.makeStream(of: AnalyzerInput.self)
            let analyzer = SpeechAnalyzer(modules: [module.module])
            try await analyzer.prepareToAnalyze(in: format)
            guard token == generation else { return }
            self.analyzer = analyzer
            self.inputs = inputs

            switch module {
            case .speech(let transcriber):
                resultsTask = Task { await self.consume(transcriber.results) { $0.text } }
            case .dictation(let transcriber):
                resultsTask = Task { await self.consume(transcriber.results) { $0.text } }
            }
            try await analyzer.start(inputSequence: stream)
            guard token == generation else {
                cancel()
                return
            }

            let (levelStream, levels) = AsyncStream.makeStream(
                of: Double.self, bufferingPolicy: .bufferingNewest(1)
            )
            self.levels = levels
            levelTask = Task { await self.follow(levelStream) }

            switch source {
            case .microphone:
                try startMicrophone(feeding: inputs, levels: levels, format: format)
            #if DEBUG
            case .file(let url):
                feedTask = Task.detached(priority: .userInitiated) {
                    await Self.feed(file: url, format: format, inputs: inputs, levels: levels)
                }
            #endif
            }
            phase = .listening
        } catch {
            guard token == generation else { return }
            AppLog.data.error("Brain Dump could not start listening: \(String(describing: error), privacy: .public)")
            tearDown()
            phase = .unavailable(Self.message(for: error))
        }
    }

    /// Stop hearing and wait for the last words to settle, so the final
    /// `onFinal` has arrived by the time this returns.
    func stop() async {
        guard let analyzer, phase == .listening else {
            cancel()
            return
        }
        phase = .finishing
        stopAudio()
        inputs?.finish()
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            AppLog.data.error("Brain Dump could not finalize: \(String(describing: error), privacy: .public)")
        }
        await resultsTask?.value
        tearDown()
        phase = .idle
    }

    /// Stop at once and drop whatever had not settled. For the overlay going
    /// away, where nobody is waiting for the last words.
    func cancel() {
        generation += 1
        stopAudio()
        inputs?.finish()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        tearDown()
        if case .unavailable = phase { return }
        phase = .idle
    }

    // MARK: The model

    /// The two transcribers the system offers, kept apart because their
    /// results are different types.
    private enum Module {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let transcriber): transcriber
            case .dictation(let transcriber): transcriber
            }
        }
    }

    /// `SpeechTranscriber` where the device has it — the newer, more accurate
    /// model — and the dictation model everywhere else, which is what older
    /// hardware and the simulator offer.
    private static func makeModule() async throws -> Module {
        if SpeechTranscriber.isAvailable,
           let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) {
            return .speech(SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            ))
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: .current) {
            return .dictation(DictationTranscriber(locale: locale, preset: .progressiveLongDictation))
        }
        throw BrainDumpSpeechError.unsupportedLanguage
    }

    /// Download the model for the user's language if it is not on the device
    /// yet. A no-op every time after the first.
    private func install(_ module: any SpeechModule) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module])
        else { return }

        if phase == .preparing { phase = .downloading(0) }
        let progress = request.progress
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                if phase.isDownloading { phase = .downloading(progress.fractionCompleted) }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        defer { watcher.cancel() }
        try await request.downloadAndInstall()
    }

    private func consume<Results: AsyncSequence>(
        _ results: Results,
        text: (Results.Element) -> AttributedString
    ) async where Results.Element: SpeechModuleResult {
        do {
            for try await result in results {
                let words = String(text(result).characters)
                if result.isFinal {
                    onVolatile?("")
                    onFinal?(words)
                } else {
                    onVolatile?(words)
                }
            }
        } catch is CancellationError {
        } catch {
            AppLog.data.error("Brain Dump transcription failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Smooth the raw loudness: up quickly, down slowly, so the pulse tracks
    /// syllables without flickering between them.
    private func follow(_ levels: AsyncStream<Double>) async {
        for await raw in levels {
            let rate = raw > level ? 0.6 : 0.2
            level += (raw - level) * rate
        }
        level = 0
    }

    // MARK: Audio

    private enum AudioSource: Equatable {
        case microphone
        #if DEBUG
        /// A recording played in at the pace it was spoken, for exercising
        /// the whole pipeline in the simulator, which has no voice to hear.
        /// Set with the `-brainDumpAudioFile <path>` launch argument.
        case file(URL)
        #endif
    }

    private static var audioSource: AudioSource {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "brainDumpAudioFile") {
            return .file(URL(fileURLWithPath: path))
        }
        #endif
        return .microphone
    }

    private static func requestMicrophone() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    private func startMicrophone(
        feeding inputs: AsyncStream<AnalyzerInput>.Continuation,
        levels: AsyncStream<Double>.Continuation,
        format: AVAudioFormat
    ) throws {
        #if os(iOS) || os(visionOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.duckOthers, .defaultToSpeaker])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: format)
        else { throw BrainDumpSpeechError.noMicrophone }

        input.installTap(
            onBus: 0,
            bufferSize: 2048,
            format: inputFormat,
            block: Self.tap(converter: converter, format: format, inputs: inputs, levels: levels)
        )
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// The microphone tap. Built in a nonisolated function so the block is
    /// not main-actor isolated: it runs on the audio thread.
    nonisolated private static func tap(
        converter: AVAudioConverter,
        format: AVAudioFormat,
        inputs: AsyncStream<AnalyzerInput>.Continuation,
        levels: AsyncStream<Double>.Continuation
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            levels.yield(loudness(of: buffer))
            if let converted = convert(buffer, with: converter, to: format) {
                inputs.yield(AnalyzerInput(buffer: converted))
            }
        }
    }

    private func stopAudio() {
        feedTask?.cancel()
        feedTask = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
            #if os(iOS) || os(visionOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
        levels?.finish()
        levels = nil
    }

    private func tearDown() {
        stopAudio()
        resultsTask?.cancel()
        resultsTask = nil
        levelTask?.cancel()
        levelTask = nil
        inputs = nil
        analyzer = nil
        level = 0
    }

    /// Resample a microphone buffer into the format the analyzer asked for.
    nonisolated private static func convert(
        _ buffer: AVAudioPCMBuffer,
        with converter: AVAudioConverter,
        to format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    /// Loudness on a 0...1 scale: RMS in decibels, with -50 dB as silence.
    nonisolated private static func loudness(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        let rms = (sum / Float(count)).squareRoot()
        let decibels = 20 * log10(max(rms, 0.000_000_1))
        return Double(min(max((decibels + 50) / 50, 0), 1))
    }

    #if DEBUG
    /// Play a recording into the analyzer at the speed it was spoken, so the
    /// overlay sees the same trickle of words a live voice produces.
    nonisolated private static func feed(
        file url: URL,
        format: AVAudioFormat,
        inputs: AsyncStream<AnalyzerInput>.Continuation,
        levels: AsyncStream<Double>.Continuation
    ) async {
        guard let file = try? AVAudioFile(forReading: url),
              let converter = AVAudioConverter(from: file.processingFormat, to: format)
        else {
            AppLog.data.error("Brain Dump could not read \(url.path, privacy: .public)")
            return
        }
        let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        while !Task.isCancelled {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk),
                  (try? file.read(into: buffer, frameCount: chunk)) != nil,
                  buffer.frameLength > 0
            else { break }
            levels.yield(loudness(of: buffer))
            if let converted = convert(buffer, with: converter, to: format) {
                inputs.yield(AnalyzerInput(buffer: converted))
            }
            try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / file.processingFormat.sampleRate))
        }
        levels.yield(0)
    }
    #endif

    // MARK: Errors

    private static func message(for error: Error) -> String {
        switch error as? BrainDumpSpeechError {
        case .microphoneDenied:
            "Microphone access is off. Turn it on in Settings, or type instead."
        case .unsupportedLanguage:
            "Speech recognition isn't available for your language. You can type instead."
        case .noMicrophone:
            "No microphone is available. You can type instead."
        case nil:
            "Couldn't start listening. You can type instead."
        }
    }
}

enum BrainDumpSpeechError: Error {
    case microphoneDenied
    case unsupportedLanguage
    case noMicrophone
}

extension BrainDumpTranscriber.Phase {
    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}
