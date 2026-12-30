import AVFoundation
import Foundation

// MARK: - Text helpers

enum SpeechText {
    /// Converts model output (usually plain prose) into something pleasant to read aloud.
    static func clean(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: "，代码略，", options: .regularExpression)
        s = s.replacingOccurrences(of: "`([^`]*)`", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "!\\[[^\\]]*\\]\\([^\\)]*\\)", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^\\)]+\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "https?://\\S+", with: "链接", options: .regularExpression)
        s = s.replacingOccurrences(of: "[*_#>|~]+", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*[-+]\\s+", with: "", options: .regularExpression)

        var filtered = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if scalar.properties.isEmojiPresentation || scalar.properties.isEmojiModifier
                || (0x1F000...0x1FAFF).contains(v) || (0x2600...0x27BF).contains(v)
                || v == 0xFE0F || v == 0x200D || v == 0x20E3 {
                continue
            }
            filtered.append(scalar)
        }
        s = String(filtered)
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{2,}", with: "。", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n", with: "，", options: .regularExpression)
        s = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、")))
        return s
    }

    static func detectLanguage(_ text: String) -> String {
        var cjk = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) { cjk += 1 }
            if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) { latin += 1 }
        }
        if cjk == 0 && latin > 2 { return "en-US" }
        return "zh-CN"
    }
}

/// Splits a token stream into speakable chunks so the first sentence can start
/// playing while the rest of the model reply is still being generated.
struct SpeechChunker {
    private var buffer = ""

    mutating func append(_ delta: String) -> [String] {
        buffer += delta
        var chunks: [String] = []
        while true {
            if let end = Self.sentenceBoundary(in: buffer, minLength: 22) {
                let chunk = String(buffer[...end])
                buffer = String(buffer[buffer.index(after: end)...])
                let cleaned = chunk.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、")))
                if !cleaned.isEmpty { chunks.append(cleaned) }
                continue
            }
            // Long sentence: cut at a natural comma/space so the first audio
            // request can start sooner (neural TTS latency grows with length).
            if buffer.count >= 32, let end = Self.softBoundary(in: buffer, minLength: 30) {
                let chunk = String(buffer[...end])
                buffer = String(buffer[buffer.index(after: end)...])
                let cleaned = chunk.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、")))
                if !cleaned.isEmpty { chunks.append(cleaned) }
                continue
            }
            // Never let unpunctuated text grow without bound; a ~46 character
            // passage is still a good first audio chunk and gives the next
            // synthesis request enough playback time to finish under load.
            if buffer.count >= 54 {
                let end = buffer.index(buffer.startIndex, offsetBy: 46)
                let chunk = String(buffer[..<end])
                buffer = String(buffer[end...])
                let cleaned = chunk.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、")))
                if !cleaned.isEmpty { chunks.append(cleaned) }
                continue
            }
            break
        }
        return chunks
    }

    mutating func flush() -> [String] {
        let remaining = buffer.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、")))
        buffer = ""
        return remaining.isEmpty ? [] : [remaining]
    }

    private static func sentenceBoundary(in text: String, minLength: Int) -> String.Index? {
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if "。！？!?；;…\n".contains(ch) {
                if text.distance(from: text.startIndex, to: idx) + 1 >= minLength { return idx }
            }
            if ch == "." {
                let next = text.index(after: idx)
                if next == text.endIndex || text[next].isWhitespace || text[next] == "\"" || text[next] == "”" {
                    if text.distance(from: text.startIndex, to: idx) + 1 >= minLength { return idx }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func softBoundary(in text: String, minLength: Int) -> String.Index? {
        var idx = text.startIndex
        var candidate: String.Index?
        let limit = text.index(text.startIndex, offsetBy: max(0, text.count - 2), limitedBy: text.endIndex) ?? text.endIndex
        while idx < text.endIndex && idx < limit {
            let ch = text[idx]
            if "，,、：:".contains(ch), text.distance(from: text.startIndex, to: idx) + 1 >= minLength {
                candidate = idx
            }
            idx = text.index(after: idx)
        }
        return candidate
    }
}

// MARK: - Speaker (local MeloTTS neural voice + system voices fallback)

final class SpeechSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    var onStart: (() -> Void)?
    /// Called once the queue drains after normal playback (not after stop()).
    var onFinish: (() -> Void)?

    private enum ItemState {
        case queued
        case synthesizing
        case ready
        case playing
        case playingLegacy
        case failed
    }

    private struct NeuralItem {
        let id: UUID
        let text: String
        let speed: Float
        let originalRate: Float
        let createdAt: Date
        let fileURL: URL
        let model: ActiveVoiceModel
        var state: ItemState
        var attempts: Int
    }

    private let synthesizer = AVSpeechSynthesizer()
    private var liveUtterances = Set<ObjectIdentifier>()
    private var liveUtteranceItemIDs: [ObjectIdentifier: UUID] = [:]

    private var neuralItems: [NeuralItem] = []
    private var playbackEngine: AVAudioEngine?
    private var playbackNode: AVAudioPlayerNode?
    private var playbackPitch: AVAudioUnitTimePitch?
    private var playbackEQ: AVAudioUnitEQ?
    private var isNeuralPlaybackActive = false
    private var playbackToken = UUID()
    private var playingItemID: UUID?
    private var synthesisInFlight = 0
    private var generation = 0
    private var startedForSession = false
    private var finishedNotified = true
    private var neuralFailureCount = 0
    private var neuralDisabledForNow = false

    private var useNeural = false
    private var pitchCents: Float = -100
    private var warmEQEnabled = true
    private var activeModel: ActiveVoiceModel?
    private var lastVoiceStatus = ""

    var isBusy: Bool {
        !neuralItems.isEmpty || isNeuralPlaybackActive || !liveUtterances.isEmpty || synthesisInFlight > 0
    }
    var isSpeakingNow = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    deinit {
        stopPlaybackGraph()
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// Called whenever settings change. Neural voice is used only when the
    /// setting is on and the bundled local engine was found.
    func configure(settings: AppSettings) {
        let resolved = NeuralTTSClient.shared.resolveActiveModel(for: settings)
        let model = resolved.model
        activeModel = model
        useNeural = settings.neuralVoice && model != nil
        pitchCents = Float(settings.voicePitchCents)
        warmEQEnabled = settings.warmEQ
        let status = "\(settings.neuralVoice ? "on" : "off")|\(model?.id ?? "none")|\(resolved.error ?? "")"
        if status != lastVoiceStatus {
            lastVoiceStatus = status
            if settings.neuralVoice {
                if let model {
                    Log.info("voice model selected: \(model.sourceLabel) [\(model.kind.rawValue), speaker=\(model.speakerId)]")
                    NeuralTTSClient.shared.warmUp(model: model)
                } else {
                    Log.warn("neural voice is on but no model is available: \(resolved.error ?? "未知原因"); using system voice")
                }
            } else {
                Log.info("neural voice disabled; using system voice")
            }
        }
    }

    // MARK: Public API

    func speak(_ text: String, rate: Float) {
        let clean = SpeechText.clean(text)
        guard !clean.isEmpty else { return }
        beginSessionIfNeeded()
        if useNeural, !neuralDisabledForNow, let model = activeModel {
            let item = NeuralItem(
                id: UUID(),
                text: clean,
                speed: model.speed(forRate: rate),
                originalRate: rate,
                createdAt: Date(),
                fileURL: Self.makeTemporaryURL(),
                model: model,
                state: .queued,
                attempts: 0
            )
            neuralItems.append(item)
            pumpSynthesis()
        } else {
            enqueueLegacy(clean, rate: rate, itemID: nil)
        }
    }

    func stop() {
        generation += 1
        startedForSession = false
        finishedNotified = true
        isSpeakingNow = false
        stopPlaybackGraph()
        playingItemID = nil
        liveUtterances.removeAll()
        liveUtteranceItemIDs.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        for item in neuralItems {
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        neuralItems.removeAll()
        synthesisInFlight = 0
        neuralFailureCount = 0
        neuralDisabledForNow = false
    }

    // MARK: Session / queue helpers

    private func beginSessionIfNeeded() {
        if !isBusy {
            startedForSession = false
            finishedNotified = false
            neuralFailureCount = 0
            neuralDisabledForNow = false
        }
    }

    private func notifyStartedIfNeeded() {
        guard !startedForSession else { return }
        startedForSession = true
        isSpeakingNow = true
        onStart?()
    }

    private func notifyFinishedIfNeeded() {
        guard startedForSession, !finishedNotified else { return }
        guard neuralItems.isEmpty, liveUtterances.isEmpty, !isNeuralPlaybackActive, synthesisInFlight == 0 else { return }
        finishedNotified = true
        startedForSession = false
        isSpeakingNow = false
        neuralFailureCount = 0
        neuralDisabledForNow = false
        onFinish?()
    }

    private static func makeTemporaryURL() -> URL {
        let dir = AppPaths.supportDirectory.appendingPathComponent("NeuralTTS/tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("tts-\(UUID().uuidString).wav")
    }

    private func finishItem(id: UUID) {
        guard let index = neuralItems.firstIndex(where: { $0.id == id }) else { return }
        let item = neuralItems.remove(at: index)
        try? FileManager.default.removeItem(at: item.fileURL)
        if playingItemID == id { playingItemID = nil }
    }

    // MARK: Neural synthesis

    private func pumpSynthesis() {
        guard useNeural else { return }
        var inFlight = neuralItems.reduce(0) { count, item in
            if case .synthesizing = item.state { return count + 1 }
            return count
        }
        // Kokoro's fp32 model is CPU-heavy; on a busy Mac two concurrent
        // syntheses are slower than running one after another. VITS models
        // (MeloTTS / Piper) are light enough to synthesize in parallel.
        let nextKind = neuralItems.first(where: {
            if case .queued = $0.state { return true }
            return false
        })?.model.kind
        let capacity = nextKind == .kokoro ? 1 : 2
        var slots = max(0, capacity - inFlight)
        guard slots > 0 else { return }
        for index in neuralItems.indices {
            guard slots > 0 else { break }
            guard case .queued = neuralItems[index].state else { continue }
            neuralItems[index].state = .synthesizing
            slots -= 1
            inFlight += 1
            synthesisInFlight = inFlight
            let item = neuralItems[index]
            let gen = generation
            Task.detached(priority: .userInitiated) { [weak self] in
                let result = await NeuralTTSClient.shared.synthesize(
                    text: item.text,
                    speed: item.speed,
                    model: item.model,
                    to: item.fileURL
                )
                await MainActor.run {
                    self?.synthesisFinished(id: item.id, fileURL: item.fileURL, generation: gen, result: result)
                }
            }
        }
    }

    private func synthesisFinished(id: UUID, fileURL: URL, generation gen: Int, result: Result<Void, NeuralTTSError>) {
        guard gen == generation else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        synthesisInFlight = max(0, synthesisInFlight - 1)
        guard let index = neuralItems.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: fileURL)
            pumpSynthesis()
            notifyFinishedIfNeeded()
            return
        }
        switch result {
        case .success:
            neuralItems[index].state = .ready
            let elapsed = Date().timeIntervalSince(neuralItems[index].createdAt)
            Log.info("neural TTS ready (chars=\(neuralItems[index].text.count), \(String(format: "%.2f", elapsed))s)")
        case .failure(let error):
            neuralItems[index].attempts += 1
            if neuralItems[index].attempts < 2, !neuralDisabledForNow {
                neuralItems[index].state = .queued
                Log.warn("neural TTS attempt \(neuralItems[index].attempts) failed: \(error.localizedDescription); retrying")
            } else {
                neuralItems[index].state = .failed
                neuralFailureCount += 1
                Log.warn("neural TTS failed: \(error.localizedDescription); falling back to system voice")
                if neuralFailureCount >= 2 {
                    neuralDisabledForNow = true
                    for j in neuralItems.indices {
                        if case .queued = neuralItems[j].state {
                            neuralItems[j].state = .failed
                        }
                    }
                }
            }
        }
        pumpSynthesis()
        playNextIfIdle()
        notifyFinishedIfNeeded()
    }

    // MARK: Playback scheduling

    private func playNextIfIdle() {
        guard !isNeuralPlaybackActive, liveUtterances.isEmpty else { return }
        guard let first = neuralItems.first else {
            notifyFinishedIfNeeded()
            return
        }
        switch first.state {
        case .ready:
            guard startNeuralPlayback(item: first) else {
                neuralItems[0].state = .failed
                playNextIfIdle()
                return
            }
            neuralItems[0].state = .playing
            notifyStartedIfNeeded()
            pumpSynthesis()

        case .failed:
            neuralItems[0].state = .playingLegacy
            if enqueueLegacy(first.text, rate: first.originalRate, itemID: first.id) {
                notifyStartedIfNeeded()
            } else {
                finishItem(id: first.id)
                playNextIfIdle()
            }

        default:
            pumpSynthesis()
        }
    }

    /// Plays one synthesised WAV through AVAudioEngine with a real-time pitch
    /// shift, giving FRIDAY a lower, calmer voice without re-rendering audio.
    /// A fresh engine graph is built for every chunk so device/route changes
    /// can never leave a stale graph behind.
    private func startNeuralPlayback(item: NeuralItem) -> Bool {
        stopPlaybackGraph()
        guard let file = try? AVAudioFile(forReading: item.fileURL) else {
            Log.warn("neural playback could not open \(item.fileURL.lastPathComponent)")
            return false
        }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        pitch.pitch = pitchCents
        pitch.rate = 1.0
        let eq = AVAudioUnitEQ(numberOfBands: 2)
        if let low = eq.bands.first {
            low.filterType = .lowShelf
            low.frequency = 180
            low.gain = 2.0
            low.bandwidth = 1.0
            low.bypass = !warmEQEnabled
        }
        if eq.bands.count > 1 {
            let high = eq.bands[1]
            high.filterType = .highShelf
            high.frequency = 4800
            high.gain = -1.5
            high.bandwidth = 1.0
            high.bypass = !warmEQEnabled
        }
        engine.attach(node)
        engine.attach(pitch)
        engine.attach(eq)
        let format = file.processingFormat
        engine.connect(node, to: pitch, format: format)
        engine.connect(pitch, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            Log.warn("neural playback engine failed to start: \(error.localizedDescription)")
            return false
        }
        let token = UUID()
        playbackToken = token
        playbackEngine = engine
        playbackNode = node
        playbackPitch = pitch
        playbackEQ = eq
        isNeuralPlaybackActive = true
        playingItemID = item.id
        node.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.neuralPlaybackCompleted(token: token) }
        }
        node.play()
        Log.info("neural playback started (model=\(item.model.sourceLabel), pitch=\(Int(pitchCents)) cents, speed=\(String(format: "%.2f", item.speed)))")
        return true
    }

    private func neuralPlaybackCompleted(token: UUID) {
        guard token == playbackToken else { return }
        let id = playingItemID
        stopPlaybackGraph()
        playingItemID = nil
        if let id, let index = neuralItems.firstIndex(where: { $0.id == id }) {
            let item = neuralItems.remove(at: index)
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        if liveUtterances.isEmpty { isSpeakingNow = false }
        playNextIfIdle()
        notifyFinishedIfNeeded()
    }

    private func stopPlaybackGraph() {
        playbackToken = UUID()
        playbackNode?.stop()
        playbackEngine?.stop()
        playbackNode = nil
        playbackPitch = nil
        playbackEQ = nil
        playbackEngine = nil
        isNeuralPlaybackActive = false
    }

    // MARK: System speech fallback / offline mode

    @discardableResult
    private func enqueueLegacy(_ clean: String, rate: Float, itemID: UUID?) -> Bool {
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = Self.fridayVoice(for: SpeechText.detectLanguage(clean))
        // Keep the offline fallback calm and slightly lower as well.
        utterance.rate = max(0.28, min(0.56, rate * 0.90))
        utterance.pitchMultiplier = 0.88
        utterance.volume = 1.0
        utterance.preUtteranceDelay = 0.0
        utterance.postUtteranceDelay = 0.025
        let uid = ObjectIdentifier(utterance)
        liveUtterances.insert(uid)
        if let itemID { liveUtteranceItemIDs[uid] = itemID }
        synthesizer.speak(utterance)
        return true
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        guard liveUtterances.contains(uid) else { return }
        isSpeakingNow = true
        notifyStartedIfNeeded()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        handleLegacyEnded(utterance, cancelled: false)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        handleLegacyEnded(utterance, cancelled: true)
    }

    private func handleLegacyEnded(_ utterance: AVSpeechUtterance, cancelled: Bool) {
        let uid = ObjectIdentifier(utterance)
        guard liveUtterances.remove(uid) != nil else { return }
        if let itemID = liveUtteranceItemIDs.removeValue(forKey: uid) {
            if cancelled {
                if let index = neuralItems.firstIndex(where: { $0.id == itemID }) {
                    neuralItems[index].state = .failed
                }
            } else {
                finishItem(id: itemID)
            }
        }
        if liveUtterances.isEmpty, !isNeuralPlaybackActive { isSpeakingNow = false }
        playNextIfIdle()
        notifyFinishedIfNeeded()
    }

    /// FRIDAY-style offline voice selection. Chinese replies use Tingting;
    /// English sentences use Moira's Irish accent. Used when neural voice is
    /// disabled or temporarily unreachable.
    static func fridayVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        if language.hasPrefix("en") {
            if let moira = voices.first(where: { $0.name == "Moira" && $0.language == "en-IE" }) {
                return moira
            }
            if let irish = voices.first(where: { $0.language == "en-IE" && $0.gender == .female }) {
                return irish
            }
            let british = voices.filter { $0.language == "en-GB" }
            if let female = british.first(where: { $0.gender == .female }) ?? british.first {
                return female
            }
            return AVSpeechSynthesisVoice(language: "en-GB") ?? AVSpeechSynthesisVoice(language: "en-US")
        }
        let chinese = voices.filter { $0.language == "zh-CN" || $0.language == "zh_CN" }
        if let tingting = chinese.first(where: { $0.name == "Tingting" }) {
            return tingting
        }
        if let female = chinese.first(where: { $0.gender == .female }) {
            return female
        }
        return AVSpeechSynthesisVoice(language: "zh-CN")
    }
}
