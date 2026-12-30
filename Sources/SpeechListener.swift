import AVFoundation
import AppKit
import Foundation
import QuartzCore
import Speech

// MARK: - Permissions

enum PermissionCenter {
    struct Status {
        let microphone: AVAuthorizationStatus
        let speech: SFSpeechRecognizerAuthorizationStatus

        var isAuthorized: Bool {
            microphone == .authorized && speech == .authorized
        }
    }

    static var current: Status {
        Status(microphone: AVCaptureDevice.authorizationStatus(for: .audio),
               speech: SFSpeechRecognizer.authorizationStatus())
    }

    static func requestStartPermissions(completion: @escaping (Bool, String?) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        var speechStatus = SFSpeechRecognizer.authorizationStatus()

        if speechStatus == .notDetermined {
            group.enter()
            SFSpeechRecognizer.requestAuthorization { status in
                lock.lock(); speechStatus = status; lock.unlock()
                group.leave()
            }
        }
        if micStatus == .notDetermined {
            group.enter()
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                lock.lock(); micStatus = granted ? .authorized : .denied; lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            lock.lock()
            let mic = micStatus
            let speech = speechStatus
            lock.unlock()
            if mic != .authorized {
                completion(false, "需要麦克风权限才能听见你说话。请在“系统设置 → 隐私与安全性 → 麦克风”中允许 FRIDAY。")
            } else if speech != .authorized {
                completion(false, "需要“语音识别”权限才能把对话转成文字。请在“系统设置 → 隐私与安全性 → 语音识别”中允许 FRIDAY。")
            } else {
                completion(true, nil)
            }
        }
    }

    static func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    static func openSpeechSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
    }

    private static func open(_ string: String) {
        guard let url = URL(string: string) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Continuous speech listener

/// Owns the microphone engine and a single SFSpeechRecognizer session at a time.
/// The owner stops the listener before sending text to DeepSeek and restarts it
/// after the answer has been spoken, so the assistant never hears itself.
final class SpeechListener {
    var onPartial: ((String) -> Void)?
    var onUtterance: ((String) -> Void)?
    var onLevel: ((Float) -> Void)?
    /// message, recoverable (true means restarting may fix it)
    var onError: ((String, Bool) -> Void)?
    /// Recognition ended without any text (usual silence timeout). The owner may restart.
    var onIdleEnded: (() -> Void)?

    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var monitor: DispatchSourceTimer?
    private var configObserver: NSObjectProtocol?

    private var sessionID = 0
    private var running = false
    private var tapInstalled = false
    private var currentPartial = ""
    private var lastPartialAt: TimeInterval = 0
    private var lastVoiceAt: TimeInterval = 0
    private var delivered = false
    private var serverFailureCount = 0
    private var lastLevelPush: TimeInterval = 0
    private var smoothedLevel: Float = 0
    private let audioLock = NSLock()
    private var recordedSamples: [Float] = []
    private var recordedSampleRate: Double = 0
    private var maxRecordedSamples = 0
    private var utteranceEpoch = 0

    /// How long a transcript has to stay unchanged before it is treated as a finished utterance.
    var silenceDelay: TimeInterval = 1.85

    /// Domain words passed to SFSpeechRecognizer to bias recognition towards
    /// names, research terms and mixed Chinese/English vocabulary.
    var contextualStrings: [String] = []

    /// When enabled and the bundled Whisper model is available, the utterance
    /// audio is re-transcribed locally after Apple's recognizer detects the
    /// end of speech. Apple STT still drives live partials and endpointing.
    var preciseTranscriptionEnabled = false

    private(set) var isRunning = false
    private(set) var usingOnDeviceRecognition = false

    init() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, self.running,
                  let changed = notification.object as? AVAudioEngine,
                  changed === self.engine else { return }
            Log.warn("audio engine configuration changed")
            if !self.currentPartial.isEmpty {
                self.finalizeCurrent(reason: "engine-config-change")
            } else {
                self.stopInternal()
                self.onError?("音频输入设备发生了变化，正在重新连接。", true)
            }
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        stopInternal()
    }

    // MARK: Start / stop

    func start(localeIdentifier: String, preferOnDevice: Bool) {
        guard !running else { return }
        let permissions = PermissionCenter.current
        guard permissions.speech == .authorized else {
            onError?("尚未授予“语音识别”权限。请在系统设置中允许 FRIDAY 使用语音识别。", false)
            return
        }
        guard permissions.microphone == .authorized else {
            onError?("尚未授予麦克风权限。请在系统设置中允许 FRIDAY 使用麦克风。", false)
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)) else {
            onError?("系统暂不支持语言 \(localeIdentifier) 的语音识别。", false)
            return
        }
        guard recognizer.isAvailable else {
            onError?("系统的语音识别服务暂时不可用，请稍后再试。", true)
            return
        }
        self.recognizer = recognizer

        lock.lock()
        sessionID += 1
        let sid = sessionID
        lock.unlock()

        delivered = false
        currentPartial = ""
        lastPartialAt = CACurrentMediaTime()
        lastVoiceAt = lastPartialAt
        lastLevelPush = 0
        smoothedLevel = 0

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        req.addsPunctuation = true
        let fallbackToOnDevice = serverFailureCount >= 2 && recognizer.supportsOnDeviceRecognition
        let onDevice = recognizer.supportsOnDeviceRecognition && (preferOnDevice || fallbackToOnDevice)
        if fallbackToOnDevice {
            Log.warn("server speech recognition failed \(serverFailureCount) times; falling back to on-device recognition")
        }
        req.requiresOnDeviceRecognition = onDevice
        if !contextualStrings.isEmpty {
            req.contextualStrings = Array(contextualStrings.prefix(100))
        }
        usingOnDeviceRecognition = onDevice
        request = req

        // Use a fresh AVAudioEngine for every listening session. Reusing an
        // engine after AVAudioEngineConfigurationChange (input/output device
        // switch, TTS route change) can make installTap throw an Objective-C
        // exception that Swift cannot catch, so we always tear it down and
        // build a clean graph for the next session.
        let engine = AVAudioEngine()
        self.engine = engine
        tapInstalled = false
        let input = engine.inputNode
        // Voice processing (AEC) turns the input node into a multi-channel
        // 7-channel format on some Macs, which SFSpeechRecognizer rejects.
        // We stop the mic entirely while FRIDAY speaks, so we do not need AEC;
        // the raw mic format is downmixed to mono below before recognition.
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            onError?("没有检测到可用的麦克风，请检查输入设备。", false)
            request = nil
            self.engine = nil
            return
        }
        guard format.sampleRate >= 8_000, format.channelCount <= 8 else {
            onError?("当前麦克风音频格式不受支持（\(Int(format.sampleRate)) Hz / \(format.channelCount) 声道）。", false)
            request = nil
            self.engine = nil
            return
        }
        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: format.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            onError?("无法为麦克风创建单声道音频格式。", false)
            request = nil
            self.engine = nil
            return
        }

        audioLock.lock()
        recordedSampleRate = format.sampleRate
        maxRecordedSamples = Int(format.sampleRate * 60)
        recordedSamples.removeAll(keepingCapacity: true)
        if recordedSamples.capacity < maxRecordedSamples {
            recordedSamples.reserveCapacity(maxRecordedSamples)
        }
        audioLock.unlock()

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let active = self.isSessionActive(sid)
            guard active, let mono = Self.makeMonoBuffer(from: buffer, format: monoFormat) else { return }
            req.append(mono)
            self.recordAudio(mono)
            self.processAudio(mono, sid: sid)
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            Log.error("failed to start audio engine: \(error.localizedDescription)")
            stopInternal()
            onError?("无法启动麦克风：\(error.localizedDescription)", true)
            return
        }

        running = true
        isRunning = true
        utteranceEpoch += 1
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                self?.handleRecognition(result: result, error: error, sid: sid)
            }
        }
        startMonitor()
        Log.info("listening session started (locale=\(localeIdentifier), onDevice=\(onDevice), input=\(Int(format.sampleRate))Hz/\(format.channelCount)ch → mono)")
    }

    /// Stops listening immediately and discards any in-flight partial transcript.
    func stop() {
        utteranceEpoch += 1
        stopInternal()
    }

    private func stopInternal() {
        running = false
        isRunning = false
        monitor?.cancel()
        monitor = nil
        lock.lock()
        sessionID += 1
        lock.unlock()

        if let engine {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            if engine.isRunning {
                engine.stop()
            }
        }
        engine = nil
        tapInstalled = false
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        currentPartial = ""
        delivered = true
        audioLock.lock()
        recordedSamples.removeAll(keepingCapacity: true)
        audioLock.unlock()
    }

    // MARK: Audio thread

    private func isSessionActive(_ sid: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && sid == sessionID
    }

    /// Called on the audio thread; keeps a bounded copy of the current
    /// utterance for the Whisper pass. The Float32 samples are mono at the
    /// hardware sample rate.
    private func recordAudio(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        audioLock.lock()
        defer { audioLock.unlock() }
        guard recordedSamples.count < maxRecordedSamples else { return }
        let take = min(count, maxRecordedSamples - recordedSamples.count)
        recordedSamples.append(contentsOf: UnsafeBufferPointer(start: channel, count: take))
    }

    private func takeRecordedAudio() -> (samples: [Float], sampleRate: Double) {
        audioLock.lock()
        defer { audioLock.unlock() }
        return (recordedSamples, recordedSampleRate)
    }

    /// SFSpeechAudioBufferRecognitionRequest expects a clean voice stream. The
    /// built-in microphone array reports 3 channels on macOS, so we take the
    /// primary channel and feed mono Float32 buffers at the hardware sample rate.
    private static func makeMonoBuffer(from buffer: AVAudioPCMBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0,
              let source = buffer.floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let destination = mono.floatChannelData?[0] else { return nil }
        mono.frameLength = buffer.frameLength
        memcpy(destination, source[0], Int(buffer.frameLength) * MemoryLayout<Float>.size)
        return mono
    }

    private func processAudio(_ buffer: AVAudioPCMBuffer, sid: Int) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let frameCount = Int(buffer.frameLength)
        let samples = channels[0]
        var sum: Float = 0
        var count = 0
        var i = 0
        while i < frameCount {
            let v = samples[i]
            sum += v * v
            count += 1
            i += 2
        }
        guard count > 0 else { return }
        let rms = sqrt(sum / Float(count))
        let db = 20 * log10(max(rms, 1e-7))
        let now = CACurrentMediaTime()

        if db > -46 {
            lock.lock()
            if running && sid == sessionID { lastVoiceAt = now }
            lock.unlock()
        }

        // Map -54 dB ... -8 dB to 0 ... 1 and gently smooth it.
        let normalized = max(0, min(1, (db + 54) / 46))
        smoothedLevel = smoothedLevel * 0.76 + normalized * 0.24
        if now - lastLevelPush >= 0.045 {
            lastLevelPush = now
            let level = smoothedLevel
            DispatchQueue.main.async { [weak self] in
                self?.onLevel?(level)
            }
        }
    }

    // MARK: Recognition callbacks (main thread)

    private func handleRecognition(result: SFSpeechRecognitionResult?, error: Error?, sid: Int) {
        guard running, sid == sessionID, !delivered else { return }

        if let result {
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && text != currentPartial {
                currentPartial = text
                lastPartialAt = CACurrentMediaTime()
                onPartial?(text)
            }
            if result.isFinal {
                if !currentPartial.isEmpty {
                    finalizeCurrent(reason: "final-result")
                } else {
                    Log.info("recognition session ended without text")
                    stopInternal()
                    onIdleEnded?()
                }
                return
            }
        }

        if let error {
            if !currentPartial.isEmpty {
                finalizeCurrent(reason: "recognition-error-with-partial")
                return
            }
            let ns = error as NSError
            Log.warn("speech recognition error: \(ns.domain) \(ns.code) – \(ns.localizedDescription)")
            if !usingOnDeviceRecognition {
                serverFailureCount += 1
            }
            stopInternal()
            let recoverable = ns.domain == "kAFAssistantErrorDomain" || ns.domain == "kLSRErrorDomain" || ns.domain == NSURLErrorDomain
            if recoverable {
                onError?("语音识别暂时中断，正在重新连接。", true)
            } else {
                onError?(error.localizedDescription, false)
            }
        }
    }

    private func startMonitor() {
        monitor?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.15, repeating: 0.15)
        timer.setEventHandler { [weak self] in self?.checkStableTranscript() }
        timer.resume()
        monitor = timer
    }

    private func checkStableTranscript() {
        guard running, !delivered, !currentPartial.isEmpty else { return }
        let age = CACurrentMediaTime() - lastPartialAt
        if age >= silenceDelay {
            finalizeCurrent(reason: "silence")
        }
    }

    private func finalizeCurrent(reason: String) {
        guard running, !delivered else { return }
        let text = currentPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            stopInternal()
            onIdleEnded?()
            return
        }
        delivered = true
        serverFailureCount = 0
        let epoch = utteranceEpoch
        let hints = contextualStrings
        let recorded = takeRecordedAudio()
        Log.info("utterance finalized (\(reason), \(text.count) chars, \(usingOnDeviceRecognition ? "on-device" : "server"))")
        stopInternal()
        guard preciseTranscriptionEnabled,
              WhisperASRClient.shared.available,
              recorded.sampleRate > 0,
              Double(recorded.samples.count) >= recorded.sampleRate * 0.25 else {
            onUtterance?(text)
            return
        }
        Log.info("whisper ASR transcribing \(String(format: "%.1f", Double(recorded.samples.count) / recorded.sampleRate))s of audio…")
        Task { [weak self] in
            let result = await WhisperASRClient.shared.transcribe(
                samples: recorded.samples,
                sampleRate: recorded.sampleRate,
                hints: hints,
                fallbackText: text
            )
            await MainActor.run {
                guard let self else { return }
                guard self.utteranceEpoch == epoch else {
                    Log.info("whisper transcript discarded (session changed)")
                    return
                }
                switch result {
                case .success(let refined):
                    Log.info("whisper transcript ready (chars=\(refined.count), apple=\(text.count))")
                    self.onUtterance?(refined)
                case .failure(let error):
                    Log.warn("whisper ASR failed: \(error.localizedDescription); using Apple transcript")
                    self.onUtterance?(text)
                }
            }
        }
    }
}
