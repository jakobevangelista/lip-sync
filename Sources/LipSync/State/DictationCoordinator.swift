import AppKit
import Foundation
import LipSyncCore
import Observation

public enum DictationState: Equatable {
    case idle
    case loadingModel(ModelLoadProgress)
    case listening(startedAt: Date)
    case transcribing
}

public struct HUDNotice: Equatable, Identifiable {
    public enum Kind: Equatable {
        case info
        case success
        case warning
        case error
    }

    public let id = UUID()
    public let kind: Kind
    public let message: String
}

/// Main `@Observable` state machine connecting global hotkeys, microphone capture,
/// live streaming (`Parakeet Unified`) and batch Core ML ANE models, CTC 110M
/// decoder-level vocabulary boosting, optional LocalVQE denoising, transcript cleanup,
/// keyboard injection, persistent history, and UI surfaces.
@MainActor
@Observable
public final class DictationCoordinator {
    public private(set) var state: DictationState = .idle
    public private(set) var activeModel: ModelOption?
    public private(set) var isHotKeyRegistered: Bool = false
    public private(set) var levelHistory: [Float] = Array(repeating: 0.08, count: 14)
    public private(set) var elapsedSeconds: TimeInterval = 0
    public private(set) var livePartialTranscript: String = ""
    public private(set) var hudNotice: HUDNotice?
    public private(set) var history: [TranscriptRecord] = []
    public private(set) var availableInputDevices: [AudioInputDevice] = []
    public private(set) var isPreparingDenoiser: Bool = false
    public private(set) var isDenoiserReady: Bool = false
    public private(set) var denoiserError: String?
    public private(set) var isPreparingVocabulary: Bool = false
    public private(set) var isVocabularyReady: Bool = false
    public private(set) var vocabularyStatusText: String?
    public private(set) var vocabularyError: String?
    public private(set) var cacheRefreshToken: Int = 0
    public private(set) var lastError: String?

    public var preferences: LipSyncPreferences {
        didSet {
            preferencesStore.save(preferences)
            if preferences.neuralDenoiseEnabled && !oldValue.neuralDenoiseEnabled {
                prepareDenoiserIfEnabled()
            }
            if preferences.vocabularyBoostingEnabled != oldValue.vocabularyBoostingEnabled
                || preferences.vocabularyTerms != oldValue.vocabularyTerms
            {
                syncVocabularyToEngine()
            }
        }
    }

    public let permissions = PermissionsManager()

    private let preferencesStore = PreferencesStore()
    private let historyStore = HistoryStore()
    private let recorder = AudioRecorder()
    private let engine = TranscriptionEngine()
    private let enhancer = AudioEnhancer()
    private let hotKeyManager = HotKeyManager()
    private var hudController: OverlayHUDController?
    private var mainWindowController: MainWindowController?

    private var modelLoadTask: Task<Void, Never>?
    private var denoiserLoadTask: Task<Void, Never>?
    private var vocabularySyncTask: Task<Void, Never>?
    private var elapsedTimerTask: Task<Void, Never>?
    private var noticeDismissTask: Task<Void, Never>?

    private var streamingContinuation: AsyncStream<([Float], Double)>.Continuation?
    private var streamingConsumerTask: Task<Bool, Never>?
    private var isCurrentUtteranceStreaming: Bool = false

    private var lastPressTimestamp: Date = .distantPast
    private var hasStarted = false

    public init() {
        self.preferences = preferencesStore.load()
        self.history = historyStore.load()
        self.availableInputDevices = AudioDeviceManager.availableInputDevices()
    }

    public var menuBarSymbolName: String {
        switch state {
        case .idle:
            return permissions.allGranted ? "waveform" : "waveform.badge.exclamationmark"
        case .loadingModel:
            return "arrow.down.circle"
        case .listening:
            return "waveform.circle.fill"
        case .transcribing:
            return "ellipsis.circle"
        }
    }

    public var statusSummary: String {
        switch state {
        case .idle:
            if let activeModel {
                let modeLabel = activeModel.isStreaming ? "Live" : "ANE"
                return "\(activeModel.displayName) (\(modeLabel)) · ⌘⇧S"
            }
            return "Model not loaded"
        case .loadingModel(let progress):
            return progress.statusText
        case .listening:
            return activeModel?.isStreaming == true
                ? "Streaming live… (⌘⇧S to stop)"
                : "Listening… (⌘⇧S to stop)"
        case .transcribing:
            if activeModel?.isStreaming == true {
                return "Finalizing stream…"
            }
            return preferences.neuralDenoiseEnabled
                ? "Denoising & transcribing…"
                : "Transcribing on Neural Engine…"
        }
    }

    public var shouldShowHUD: Bool {
        switch state {
        case .listening, .transcribing:
            return true
        case .loadingModel, .idle:
            return hudNotice != nil
        }
    }

    public var appleIntelligenceStatus: AppleIntelligenceStatus {
        TranscriptRefiner.appleIntelligenceStatus()
    }

    public func start() {
        guard !hasStarted else { return }
        hasStarted = true

        hudController = OverlayHUDController(coordinator: self)
        mainWindowController = MainWindowController(coordinator: self)

        hotKeyManager.onDictatePressed = { [weak self] in
            self?.handleHotKeyPressed()
        }
        hotKeyManager.onDictateReleased = { [weak self] in
            self?.handleHotKeyReleased()
        }
        hotKeyManager.onCancelPressed = { [weak self] in
            self?.cancelDictation()
        }
        hotKeyManager.onOpenSettingsPressed = { [weak self] in
            self?.toggleMainWindow()
        }

        isHotKeyRegistered = hotKeyManager.registerDictationHotKey()
        permissions.refresh()
        refreshInputDevices()

        Task {
            if permissions.microphone == .notDetermined {
                _ = await permissions.requestMicrophoneAccess()
            }
            if !permissions.accessibilityGranted {
                permissions.startPollingUntilGranted()
            }
        }

        loadModel(preferences.selectedModel)
        if preferences.neuralDenoiseEnabled {
            prepareDenoiserIfEnabled()
        }
        if preferences.vocabularyBoostingEnabled && !preferences.vocabularyTerms.isEmpty {
            syncVocabularyToEngine()
        }
    }

    public func shutdown() {
        modelLoadTask?.cancel()
        denoiserLoadTask?.cancel()
        vocabularySyncTask?.cancel()
        elapsedTimerTask?.cancel()
        noticeDismissTask?.cancel()
        teardownStreamingSession()
        recorder.cancel()
        hotKeyManager.unregisterAll()
        hudController?.hide()
        mainWindowController?.close()
    }

    public func openMainWindow(tab: MainWindowTab? = nil) {
        if mainWindowController == nil {
            mainWindowController = MainWindowController(coordinator: self)
        }
        mainWindowController?.show(tab: tab)
    }

    public func toggleMainWindow(tab: MainWindowTab? = nil) {
        if mainWindowController == nil {
            mainWindowController = MainWindowController(coordinator: self)
        }
        mainWindowController?.toggle(tab: tab)
    }

    public func refreshInputDevices() {
        availableInputDevices = AudioDeviceManager.availableInputDevices()
    }

    public func selectModel(_ model: ModelOption) {
        guard model != preferences.selectedModel || activeModel != model else { return }
        preferences.selectedModel = model
        loadModel(model)
    }

    public func reloadCurrentModel() {
        loadModel(preferences.selectedModel)
    }

    public func clearModelCache(_ model: ModelOption) {
        guard model != activeModel else { return }
        do {
            try model.removeCachedFiles()
            cacheRefreshToken += 1
        } catch {
            lastError = "Could not clear \(model.displayName) cache: \(error.localizedDescription)"
        }
    }

    public func prepareDenoiserIfEnabled() {
        guard preferences.neuralDenoiseEnabled else { return }
        denoiserLoadTask?.cancel()
        isPreparingDenoiser = true
        denoiserError = nil

        denoiserLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.enhancer.prepare()
                guard !Task.isCancelled else { return }
                self.isPreparingDenoiser = false
                self.isDenoiserReady = true
            } catch {
                guard !Task.isCancelled else { return }
                self.isPreparingDenoiser = false
                self.isDenoiserReady = false
                self.denoiserError = error.localizedDescription
            }
        }
    }

    public func syncVocabularyToEngine() {
        vocabularySyncTask?.cancel()
        let enabled = preferences.vocabularyBoostingEnabled
        let terms = preferences.vocabularyTerms

        guard enabled && !terms.isEmpty else {
            isPreparingVocabulary = false
            isVocabularyReady = false
            vocabularyStatusText = nil
            vocabularyError = nil
            vocabularySyncTask = Task { [weak self] in
                guard let self else { return }
                try? await self.engine.configureVocabulary(enabled: false, terms: [])
            }
            return
        }

        isPreparingVocabulary = true
        vocabularyError = nil
        vocabularyStatusText = CtcVocabularyCache.isCached
            ? "Loading CTC vocabulary booster…"
            : "Downloading CTC 110M vocabulary booster (~130 MB)…"

        vocabularySyncTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.engine.configureVocabulary(
                    enabled: enabled,
                    terms: terms,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.vocabularyStatusText = progress.statusText
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                self.isPreparingVocabulary = false
                self.isVocabularyReady = true
                self.vocabularyStatusText = nil
                self.vocabularyError = nil
                self.cacheRefreshToken += 1
            } catch {
                guard !Task.isCancelled else { return }
                self.isPreparingVocabulary = false
                self.isVocabularyReady = false
                self.vocabularyStatusText = nil
                self.vocabularyError = error.localizedDescription
            }
        }
    }

    public func loadModel(_ model: ModelOption) {
        modelLoadTask?.cancel()
        lastError = nil

        let initialText = model.isCachedLocally
            ? "Loading \(model.displayName) onto Neural Engine…"
            : "Downloading \(model.displayName) (\(model.sizeEstimate))…"
        state = .loadingModel(ModelLoadProgress(fraction: 0.05, statusText: initialText))

        modelLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.engine.load(model: model) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .loadingModel = self.state {
                            self.state = .loadingModel(progress)
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                self.activeModel = model
                self.state = .idle
                self.lastError = nil
                self.cacheRefreshToken += 1
                if self.preferences.vocabularyBoostingEnabled && !self.preferences.vocabularyTerms.isEmpty {
                    self.syncVocabularyToEngine()
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.state = .idle
                let message = "Failed to load \(model.displayName): \(error.localizedDescription)"
                self.lastError = message
                self.showNotice(.error, message, duration: 4.0)
            }
        }
    }

    public func toggleDictationFromUI() {
        switch state {
        case .idle:
            startListening()
        case .listening:
            stopAndTranscribe()
        case .loadingModel(let progress):
            showNotice(.info, progress.statusText, duration: 2.2)
        case .transcribing:
            break
        }
    }

    public func cancelDictation() {
        guard case .listening = state else { return }
        teardownStreamingSession()
        recorder.cancel()
        hotKeyManager.setCancelHotKeyEnabled(false)
        stopElapsedTimer()
        livePartialTranscript = ""
        state = .idle
        playFeedbackSound("Bottle", volume: 0.25)
        showNotice(.info, "Dictation cancelled", duration: 1.0)
    }

    public func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showNotice(.info, "Copied to clipboard", duration: 1.2)
    }

    public func deleteHistoryRecord(id: UUID) {
        history.removeAll { $0.id == id }
        historyStore.save(history)
    }

    public func clearHistory() {
        history.removeAll()
        historyStore.save(history)
    }

    public func addReplacement(from: String, to: String) {
        let trimmedFrom = from.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFrom.isEmpty else { return }
        preferences.replacements.append(WordReplacement(from: trimmedFrom, to: to))
    }

    public func removeReplacement(id: UUID) {
        preferences.replacements.removeAll { $0.id == id }
    }

    public func addVocabularyTerm(term: String, aliasesRaw: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let aliases = VocabularyEntry.parseAliases(aliasesRaw)
        preferences.vocabularyTerms.append(VocabularyEntry(term: trimmed, aliases: aliases))
    }

    public func removeVocabularyTerm(id: UUID) {
        preferences.vocabularyTerms.removeAll { $0.id == id }
    }

    private func handleHotKeyPressed() {
        let now = Date()
        if now.timeIntervalSince(lastPressTimestamp) < 0.18 {
            return
        }
        lastPressTimestamp = now

        switch state {
        case .idle:
            startListening()
        case .listening:
            if preferences.triggerMode == .toggle {
                stopAndTranscribe()
            }
        case .loadingModel(let progress):
            showNotice(.info, progress.statusText, duration: 2.2)
        case .transcribing:
            break
        }
    }

    private func handleHotKeyReleased() {
        guard preferences.triggerMode == .hold else { return }
        if case .listening = state {
            stopAndTranscribe()
        }
    }

    private func startListening() {
        permissions.refresh()

        guard let activeModel else {
            loadModel(preferences.selectedModel)
            showNotice(.info, "Loading \(preferences.selectedModel.displayName)…", duration: 2.0)
            return
        }

        if permissions.microphone != .authorized {
            Task {
                let granted = await permissions.requestMicrophoneAccess()
                if granted {
                    self.startListening()
                } else {
                    self.showNotice(
                        .warning,
                        "Enable Microphone access for LipSync in System Settings",
                        duration: 3.5
                    )
                }
            }
            return
        }

        do {
            teardownStreamingSession()
            levelHistory = Array(repeating: 0.08, count: 14)
            elapsedSeconds = 0
            livePartialTranscript = ""
            lastError = nil
            clearNotice()

            var chunkCallback: (@Sendable ([Float], Double) -> Void)?
            isCurrentUtteranceStreaming = activeModel.isStreaming

            if activeModel.isStreaming {
                let (stream, continuation) = AsyncStream<([Float], Double)>.makeStream()
                streamingContinuation = continuation
                chunkCallback = { chunk, rate in
                    continuation.yield((chunk, rate))
                }

                let asrEngine = engine
                streamingConsumerTask = Task { [weak self] in
                    do {
                        try await asrEngine.beginStreamingSession()
                        for await (chunk, rate) in stream {
                            if Task.isCancelled { return false }
                            let partial = try await asrEngine.pushStreamingChunk(
                                samples: chunk,
                                sampleRate: rate
                            )
                            await MainActor.run { [weak self] in
                                guard let self, case .listening = self.state else { return }
                                let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty && trimmed != self.livePartialTranscript {
                                    let wasEmpty = self.livePartialTranscript.isEmpty
                                    self.livePartialTranscript = trimmed
                                    if wasEmpty {
                                        self.hudController?.show()
                                    }
                                }
                            }
                        }
                        return true
                    } catch {
                        return false
                    }
                }
            }

            try recorder.start(
                preferredDeviceUID: preferences.preferredInputDeviceUID,
                onStreamingChunk: chunkCallback
            ) { [weak self] level in
                Task { @MainActor [weak self] in
                    self?.pushAudioLevel(level)
                }
            }

            let startedAt = Date()
            state = .listening(startedAt: startedAt)
            hotKeyManager.setCancelHotKeyEnabled(true)
            startElapsedTimer(from: startedAt)
            hudController?.show()
            playFeedbackSound("Tink", volume: 0.35)
        } catch {
            teardownStreamingSession()
            lastError = error.localizedDescription
            playFeedbackSound("Basso", volume: 0.35)
            showNotice(.error, error.localizedDescription, duration: 3.5)
        }
    }

    private func stopAndTranscribe() {
        guard case .listening = state else { return }

        hotKeyManager.setCancelHotKeyEnabled(false)
        stopElapsedTimer()

        let recorded: RecordedAudio
        do {
            recorded = try recorder.stop()
        } catch {
            teardownStreamingSession()
            livePartialTranscript = ""
            state = .idle
            showNotice(.info, "No audio captured", duration: 1.4)
            return
        }

        guard recorded.duration >= AudioUtils.minimumRecordingDuration,
              AudioUtils.containsAudibleSpeech(samples: recorded.samples16k)
        else {
            teardownStreamingSession()
            livePartialTranscript = ""
            state = .idle
            showNotice(.info, "No speech detected", duration: 1.4)
            return
        }

        let usedStreaming = isCurrentUtteranceStreaming
        let continuation = streamingContinuation
        let consumerTask = streamingConsumerTask
        streamingContinuation = nil
        streamingConsumerTask = nil
        isCurrentUtteranceStreaming = false

        state = .transcribing
        hudController?.show()

        let prefs = preferences
        let modelOption = activeModel ?? prefs.selectedModel

        Task { [weak self] in
            guard let self else { return }
            do {
                let output: TranscriptionOutput
                var didDenoise = false

                if usedStreaming {
                    // Flush trailing tail audio in exact FIFO order before finalizing the stream.
                    if !recorded.trailingStreamSamples.isEmpty {
                        continuation?.yield((
                            recorded.trailingStreamSamples,
                            recorded.trailingStreamSampleRate
                        ))
                    }
                    continuation?.finish()
                    let streamHealthy = await (consumerTask?.value ?? false)

                    if streamHealthy {
                        output = try await self.engine.finishStreamingSession(
                            trailingSamples: [],
                            sampleRate: recorded.trailingStreamSampleRate,
                            audioDuration: recorded.duration,
                            appendTrailingSpace: false
                        )
                    } else {
                        // Fallback if the live stream failed mid-utterance.
                        output = try await self.engine.transcribe(
                            samples16k: recorded.samples16k,
                            appendTrailingSpace: false
                        )
                    }
                } else {
                    var samples = recorded.samples16k

                    // Step 1: Fast audio preprocessing (trim dead air + gentle normalization).
                    if prefs.trimSilenceEnabled {
                        samples = AudioUtils.trimSilence(samples: samples)
                    }
                    if prefs.normalizeAudioEnabled {
                        samples = AudioUtils.normalizeQuietAudio(samples: samples)
                    }

                    // Step 2: Optional neural noise suppression & dereverberation (LocalVQE).
                    if prefs.neuralDenoiseEnabled {
                        do {
                            samples = try await self.enhancer.enhance(samples)
                            self.isDenoiserReady = true
                            self.denoiserError = nil
                            didDenoise = true
                        } catch {
                            self.denoiserError = error.localizedDescription
                        }
                    }

                    // Step 3: Core ML Apple Neural Engine batch transcription (+ CTC vocab boosting).
                    output = try await self.engine.transcribe(
                        samples16k: samples,
                        appendTrailingSpace: false
                    )
                }

                self.livePartialTranscript = ""

                let rawText = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawText.isEmpty else {
                    self.state = .idle
                    self.showNotice(.info, "No speech detected", duration: 1.4)
                    return
                }

                // Step 4: Transcript cleanup & custom word replacements.
                let refined = await TranscriptRefiner.refine(
                    rawText: rawText,
                    mode: prefs.cleanupMode,
                    customInstructions: prefs.customCleanupInstructions,
                    replacements: prefs.replacements,
                    appendTrailingSpace: prefs.appendTrailingSpace
                )

                let finalText = refined.text
                guard !finalText.isEmpty else {
                    self.state = .idle
                    self.showNotice(.info, "No speech detected", duration: 1.4)
                    return
                }

                let record = TranscriptRecord(
                    text: finalText.trimmingCharacters(in: .whitespacesAndNewlines),
                    rawText: rawText,
                    modelID: modelOption.rawValue,
                    modelName: modelOption.displayName,
                    audioDuration: output.audioDuration,
                    processingTime: output.processingTime,
                    cleanupTime: refined.cleanupTime,
                    denoised: didDenoise,
                    streamed: output.streamed,
                    boostedTerms: output.boostedTerms,
                    cleanupMode: refined.usedMode,
                    createdAt: Date()
                )
                self.history.insert(record, at: 0)
                if self.history.count > self.historyStore.maxEntries {
                    self.history.removeLast(self.history.count - self.historyStore.maxEntries)
                }
                self.historyStore.save(self.history)

                self.permissions.refresh()
                if self.permissions.accessibilityGranted {
                    try await TextInjector.inject(finalText, mode: prefs.outputMode)
                    self.state = .idle
                    self.playFeedbackSound("Pop", volume: 0.3)
                    let badge = output.streamed ? "Live · \(record.latencyLabel)" : "Typed · \(record.latencyLabel)"
                    self.showNotice(.success, badge, duration: 1.1)
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(finalText, forType: .string)
                    self.state = .idle
                    self.permissions.requestAccessibilityAccess()
                    self.playFeedbackSound("Basso", volume: 0.3)
                    self.showNotice(
                        .warning,
                        "Copied to clipboard · Grant Accessibility to auto-type",
                        duration: 3.8
                    )
                }
            } catch {
                self.livePartialTranscript = ""
                self.state = .idle
                self.lastError = error.localizedDescription
                self.playFeedbackSound("Basso", volume: 0.35)
                self.showNotice(.error, error.localizedDescription, duration: 3.5)
            }
        }
    }

    private func teardownStreamingSession() {
        streamingContinuation?.finish()
        streamingContinuation = nil
        streamingConsumerTask?.cancel()
        streamingConsumerTask = nil
        isCurrentUtteranceStreaming = false
    }

    private func pushAudioLevel(_ rawLevel: Float) {
        let clamped = min(max(rawLevel, 0.06), 1.0)
        levelHistory.removeFirst()
        levelHistory.append(clamped)
    }

    private func startElapsedTimer(from startedAt: Date) {
        elapsedTimerTask?.cancel()
        elapsedTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { break }
                self.elapsedSeconds = Date().timeIntervalSince(startedAt)
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimerTask?.cancel()
        elapsedTimerTask = nil
    }

    private func showNotice(_ kind: HUDNotice.Kind, _ message: String, duration: TimeInterval) {
        noticeDismissTask?.cancel()
        hudNotice = HUDNotice(kind: kind, message: message)
        hudController?.show()

        noticeDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            self.hudNotice = nil
            if !self.shouldShowHUD {
                self.hudController?.hide()
            }
        }
    }

    private func clearNotice() {
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        hudNotice = nil
    }

    private func playFeedbackSound(_ name: String, volume: Float) {
        guard preferences.soundFeedbackEnabled else { return }
        guard let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = volume
        sound.play()
    }
}
