import AppKit
import Combine
import Foundation
import Speech

enum ConnectionStatus: Equatable {
    case unknown
    case missingKey
    case testing
    case connected([String])
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var label: String {
        switch self {
        case .unknown: return "尚未检测"
        case .missingKey: return "未配置 API Key"
        case .testing: return "正在测试连接…"
        case .connected: return "已连接 DeepSeek"
        case .failed: return "连接失败"
        }
    }

    var detail: String? {
        switch self {
        case .connected(let models):
            return models.isEmpty ? "连接正常" : "可用模型：" + models.joined(separator: "、")
        case .failed(let message):
            return message
        default:
            return nil
        }
    }
}

struct BubbleState: Equatable {
    var role: TranscriptRole
    var text: String
    var streaming: Bool
    var sources: [String] = []
}

final class AppState: ObservableObject {
    let settingsStore: SettingsStore
    let profileStore: ProfileStore
    let listener = SpeechListener()
    let speaker = SpeechSpeaker()
    private let api = DeepSeekClient.shared

    // MARK: Published UI state

    @Published private(set) var phase: OrbPhase = .paused
    @Published private(set) var listeningEnabled = false
    @Published private(set) var liveTranscript = ""
    @Published private(set) var streamingReply = ""
    @Published private(set) var transcript: [TranscriptItem] = []
    @Published private(set) var microphoneLevel: Float = 0
    @Published private(set) var currentBubble: BubbleState?
    @Published private(set) var connectionStatus: ConnectionStatus = .unknown
    @Published private(set) var apiKeyPresent = false
    @Published private(set) var apiKeySource: APIKeySource = .none
    @Published var requestedSettingsTab: SettingsTab?
    @Published private(set) var isPerformingImport = false
    @Published private(set) var importMessage: String?
    @Published private(set) var isRequestingPermission = false
    @Published private(set) var permissionNotice: String?
    @Published private(set) var isPanelOpen = false
    @Published private(set) var microphonePermissionGranted = false
    @Published private(set) var speechPermissionGranted = false

    // MARK: Callbacks wired by the UI layer

    var onStateChanged: (() -> Void)?
    var onBubbleUpdate: ((BubbleState?) -> Void)?
    var onSettingsChange: ((AppSettings) -> Void)?
    var onInteractionHint: ((String) -> Void)?

    // MARK: Private turn state

    private var apiKey: String?
    private var conversation: [ChatMessage] = []
    private var currentReply = ""
    private var currentSources: [String] = []
    private var currentStreamTask: Task<Void, Never>?
    private var responseGeneration = 0
    private var isStreaming = false
    private var ttsEnabledForTurn = true
    private var anyTTSSentForTurn = false
    private var ttsQueuedFirstChunkForTurn = false
    private var ttsRestBuffer = ""
    private var streamCompletedForTurn = false
    private var chunker = SpeechChunker()
    private var liveUserItemID: UUID?
    private var assistantItemID: UUID?
    private var lastSubmittedText = ""
    private var lastSubmittedAt: TimeInterval = 0
    private var listenerErrorCount = 0
    private var restartWorkItem: DispatchWorkItem?
    private var bubbleHideWorkItem: DispatchWorkItem?
    private var isStartingListener = false
    private var isBootstrapped = false
    private var settingsCancellable: AnyCancellable?
    private var activationObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    private var importTask: Task<Void, Never>?
    private var lastAutoListenSetting: Bool?
    private var speechFileTask: SFSpeechRecognitionTask?

    init(settingsStore: SettingsStore = SettingsStore(), profileStore: ProfileStore = ProfileStore()) {
        self.settingsStore = settingsStore
        self.profileStore = profileStore
    }

    // MARK: Lifecycle

    func bootstrap() {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        let skipKeychain = ProcessInfo.processInfo.environment["AETHER_SKIP_KEYCHAIN"] == "1"
        if skipKeychain, let candidate = KeychainStore.localCandidate() {
            apiKey = candidate.key
            apiKeySource = candidate.source
        } else {
            apiKey = KeychainStore.bootstrapIfNeeded()
            apiKeySource = KeychainStore.source
        }
        apiKeyPresent = !(apiKey ?? "").isEmpty
        refreshPermissionFlags()

        let kb = KnowledgeBase.shared
        kb.loadIndex()
        if settingsStore.settings.useKnowledgeBase {
            kb.warmUpEmbeddings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                kb.warmUpSearch()
            }
        }
        if settingsStore.settings.preciseASR, WhisperASRClient.shared.available {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                WhisperASRClient.shared.warmUp()
            }
        }
        Log.info("knowledge: loaded=\(kb.isLoaded) chunks=\(kb.manifest?.chunkCount ?? 0) docs=\(kb.manifest?.documentCount ?? 0) error=\(kb.loadError ?? "none")")

        listener.onPartial = { [weak self] text in self?.handlePartial(text) }
        listener.onUtterance = { [weak self] text in self?.handleUtterance(text) }
        listener.onLevel = { [weak self] level in self?.handleMicrophoneLevel(level) }
        listener.onError = { [weak self] message, recoverable in self?.handleListenerError(message, recoverable: recoverable) }
        listener.onIdleEnded = { [weak self] in self?.handleListenerIdleEnded() }

        speaker.onStart = { [weak self] in self?.handleSpeechStarted() }
        speaker.onFinish = { [weak self] in self?.handleSpeechDrained() }
        speaker.configure(settings: settingsStore.settings)

        settingsCancellable = settingsStore.$settings
            .receive(on: RunLoop.main)
            .sink { [weak self] settings in self?.applySettings(settings) }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.resumeAutoListenAfterActivation()
        }
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.resumeAutoListenAfterActivation()
        }

        onSettingsChange?(settingsStore.settings)
        refreshConnectionStatus(silent: true)
        Log.info("bootstrap: apiKeyPresent=\(apiKeyPresent) source=\(apiKeySource.rawValue) autoListen=\(settingsStore.settings.autoListen)")

        let debugSpeechFile = ProcessInfo.processInfo.environment["AETHER_SPEECH_FILE"] ?? ""
        if !debugSpeechFile.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                self?.runSpeechFileDebug(path: debugSpeechFile)
            }
        } else if settingsStore.settings.autoListen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, self.phase == .paused, !self.listeningEnabled else { return }
                self.setListeningEnabled(true)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.currentBubble == nil, self.phase != .thinking, self.phase != .speaking else { return }
            let name = self.profileStore.profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let knowledge = KnowledgeBase.shared
            let kbLine = knowledge.isLoaded && self.settingsStore.settings.useKnowledgeBase
                ? "本地知识库已连接（\(knowledge.manifest?.chunkCount ?? 0) 个片段）。"
                : ""
            let greeting = name.isEmpty
                ? "FRIDAY 在线。\(kbLine)点我打开面板，或者直接开口说话。"
                : "FRIDAY 在线，\(name)。\(kbLine)今天想先推进哪件事？"
            self.showBubble(BubbleState(role: .assistant, text: greeting, streaming: false), hideAfter: 7)
        }
    }

    func shutdown() {
        cancelRestart()
        bubbleHideWorkItem?.cancel()
        importTask?.cancel()
        responseGeneration += 1
        currentStreamTask?.cancel()
        currentStreamTask = nil
        listener.stop()
        speaker.stop()
        speechFileTask?.cancel()
        speechFileTask = nil
        Log.info("shutdown complete")
    }

    /// QA helper: transcribe a local audio file with the same on-device
    /// SFSpeechRecognizer configuration, then run it through the full reply
    /// pipeline. Enabled only when AETHER_SPEECH_FILE is set in the environment.
    private func runSpeechFileDebug(path: String) {
        refreshPermissionFlags()
        guard speechPermissionGranted else {
            Log.warn("speech file debug: speech recognition permission not granted")
            return
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            Log.warn("speech file debug: file not found at \(path)")
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: settingsStore.settings.recognitionLocale)) else {
            Log.warn("speech file debug: recognizer unavailable")
            return
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        let onDevice = settingsStore.settings.onDeviceRecognition && recognizer.supportsOnDeviceRecognition
        request.requiresOnDeviceRecognition = onDevice
        Log.info("speech file debug started (onDevice=\(onDevice), file=\(url.lastPathComponent))")
        let start = Date()
        var delivered = false
        speechFileTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty && text != self.liveTranscript {
                        self.liveTranscript = text
                        self.currentBubble = BubbleState(role: .user, text: text, streaming: !result.isFinal)
                        self.onBubbleUpdate?(self.currentBubble)
                    }
                    if result.isFinal {
                        self.speechFileTask = nil
                        guard !delivered, !text.isEmpty else { return }
                        delivered = true
                        Log.info("speech file debug final (\(text.count) chars, \(String(format: "%.2f", Date().timeIntervalSince(start)))s)")
                        self.liveTranscript = ""
                        self.submitUserText(text, source: "voice")
                    }
                }
                if let error {
                    let ns = error as NSError
                    Log.warn("speech file debug error: \(ns.domain) \(ns.code) – \(ns.localizedDescription)")
                }
            }
        }
    }

    func setPanelOpen(_ open: Bool) {
        guard isPanelOpen != open else { return }
        isPanelOpen = open
        onStateChanged?()
    }

    // MARK: Settings propagation

    private func applySettings(_ settings: AppSettings) {
        onSettingsChange?(settings)
        speaker.configure(settings: settings)
        pushOrbState()
        let previousAuto = lastAutoListenSetting
        lastAutoListenSetting = settings.autoListen
        if isBootstrapped, previousAuto == false, settings.autoListen, phase == .paused {
            // Turning "持续聆听" on in Settings resumes listening immediately.
            listeningEnabled = true
            startListening(resetErrors: true)
        }
        if isBootstrapped {
            listener.preciseTranscriptionEnabled = settings.preciseASR && WhisperASRClient.shared.available
            if settings.preciseASR, WhisperASRClient.shared.available {
                WhisperASRClient.shared.warmUp()
            }
        }
    }

    private func pushOrbState() {
        guard let orbView = orbView else { return }
        let settings = settingsStore.settings
        let level: Float = phase == .listening ? microphoneLevel : 0
        orbView.apply(state: OrbRenderState(
            phase: phase,
            micLevel: level,
            palette: settings.palette,
            glowStrength: Float(settings.glowStrength),
            particleCount: settings.particleCount
        ))
    }

    /// Set by AppDelegate once the orb panel exists.
    weak var orbView: OrbMetalView? {
        didSet { pushOrbState() }
    }

    // MARK: Phase / status

    private func setPhase(_ newPhase: OrbPhase) {
        guard phase != newPhase else { return }
        phase = newPhase
        pushOrbState()
        onStateChanged?()
    }

    private func refreshPermissionFlags() {
        let status = PermissionCenter.current
        microphonePermissionGranted = status.microphone == .authorized
        speechPermissionGranted = status.speech == .authorized
    }

    var hasPermissionIssue: Bool {
        !microphonePermissionGranted || !speechPermissionGranted
    }

    func openPermissionSettings() {
        let status = PermissionCenter.current
        microphonePermissionGranted = status.microphone == .authorized
        speechPermissionGranted = status.speech == .authorized
        if status.microphone != .authorized {
            PermissionCenter.openMicrophoneSettings()
        } else if status.speech != .authorized {
            PermissionCenter.openSpeechSettings()
        } else {
            PermissionCenter.openMicrophoneSettings()
        }
    }

    // MARK: Listening control

    func toggleListening() {
        if phase == .thinking || phase == .speaking {
            bargeIn()
        } else if listeningEnabled {
            setListeningEnabled(false)
        } else {
            setListeningEnabled(true)
        }
    }

    func setListeningEnabled(_ enabled: Bool) {
        if enabled {
            if phase == .thinking || phase == .speaking {
                listeningEnabled = true
                onStateChanged?()
                return
            }
            listeningEnabled = true
            cancelRestart()
            addSystemNote("开始聆听。")
            startListening(resetErrors: true)
        } else {
            listeningEnabled = false
            cancelRestart()
            if phase == .listening || isStartingListener {
                listener.stop()
                isStartingListener = false
                clearLiveUserItem()
                liveTranscript = ""
                microphoneLevel = 0
                setPhase(.paused)
                showBubble(BubbleState(role: .system, text: "已暂停聆听。点击圆球或按 ⌃⌥Space 可继续。", streaming: false), hideAfter: 2.5)
            } else if phase == .paused {
                onStateChanged?()
            } else {
                onStateChanged?()
            }
        }
    }

    /// Vocabulary bias for SFSpeechRecognizer. Mixed Chinese/English research
    /// terms and proper nouns are frequent misrecognition candidates on the
    /// small on-device model, so we give the recognizer our domain words.
    private static func recognitionHints(profile: UserProfile) -> [String] {
        var candidates: [String] = []
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { candidates.append(name) }
        candidates.append(contentsOf: [
            "FRIDAY", "DeepSeek", "HighLight", "my_research", "dnnGrassland",
            "Formation", "Alliance", "AOA", "FT-Transformer", "GeoAI",
            "Transformer", "Attention", "RAG", "Ollama", "V4 Pro",
            "Landsat", "Sentinel", "MODIS", "NDVI", "GEE", "Google Earth Engine",
            "OA", "Kappa", "Macro F1", "F1", "SHAP", "Grad-CAM",
            "ResNet", "XGBoost", "Random Forest", "LightGBM", "CNN", "GNN", "MLP", "LLM", "BERT",
            "遥感", "植被", "植被图", "群系", "群丛", "草地", "欧亚大陆",
            "空间分块交叉验证", "知识库", "机器学习", "深度学习", "生态分区", "不确定性分级",
            "高德地图", "地图", "中餐", "附近餐厅"
        ])
        var seen = Set<String>()
        var result: [String] = []
        for item in candidates {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private func startListening(resetErrors: Bool) {
        guard listeningEnabled else { return }
        guard !listener.isRunning, !isStartingListener else { return }
        refreshPermissionFlags()
        if resetErrors { listenerErrorCount = 0 }
        cancelRestart()
        liveTranscript = ""
        clearLiveUserItem()
        listener.contextualStrings = Self.recognitionHints(profile: profileStore.profile)

        if !microphonePermissionGranted || !speechPermissionGranted {
            requestPermissionsAndStart()
            return
        }

        isStartingListener = true
        let settings = settingsStore.settings
        listener.preciseTranscriptionEnabled = settings.preciseASR && WhisperASRClient.shared.available
        listener.start(localeIdentifier: settings.recognitionLocale, preferOnDevice: settings.onDeviceRecognition)
        isStartingListener = false
        refreshPermissionFlags()
        if listener.isRunning {
            permissionNotice = nil
            listenerErrorCount = 0
            setPhase(.listening)
        }
    }

    private func requestPermissionsAndStart() {
        guard !isRequestingPermission else { return }
        isRequestingPermission = true
        permissionNotice = nil
        PermissionCenter.requestStartPermissions { [weak self] granted, message in
            guard let self else { return }
            self.isRequestingPermission = false
            self.refreshPermissionFlags()
            if granted {
                self.permissionNotice = nil
                self.startListening(resetErrors: true)
            } else {
                self.listeningEnabled = false
                self.setPhase(.paused)
                let text = message ?? "需要麦克风与语音识别权限才能开始聆听。"
                self.permissionNotice = text
                self.showBubble(BubbleState(role: .system, text: text, streaming: false), hideAfter: 12)
                self.onStateChanged?()
            }
        }
    }

    private func cancelRestart() {
        restartWorkItem?.cancel()
        restartWorkItem = nil
    }

    private func scheduleListenerRestart(after delay: TimeInterval) {
        cancelRestart()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.listeningEnabled, self.phase == .listening || self.phase == .paused else { return }
            guard !self.listener.isRunning, !self.isStartingListener else { return }
            guard self.phase == .listening || (self.phase == .paused && self.listeningEnabled) else { return }
            self.startListening(resetErrors: false)
        }
        restartWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func handleListenerIdleEnded() {
        guard listeningEnabled, phase == .listening, !isStartingListener else { return }
        scheduleListenerRestart(after: 0.25)
    }

    private func handleListenerError(_ message: String, recoverable: Bool) {
        Log.warn("listener error (recoverable=\(recoverable)): \(message)")
        refreshPermissionFlags()
        if recoverable && listeningEnabled && (phase == .listening || isStartingListener || phase == .paused) {
            listenerErrorCount += 1
            if listenerErrorCount <= 3 {
                // Keep the experience quiet during transient restarts.
                scheduleListenerRestart(after: 0.5 * Double(listenerErrorCount))
                return
            }
            listeningEnabled = false
            setPhase(.paused)
            showBubble(BubbleState(role: .system, text: "语音识别连续中断，已暂停聆听。点我或按 ⌃⌥Space 可重试。", streaming: false), hideAfter: 8)
            onStateChanged?()
            return
        }
        if !recoverable || !listeningEnabled {
            listeningEnabled = false
            if phase != .thinking && phase != .speaking {
                setPhase(.paused)
            }
            permissionNotice = message
            showBubble(BubbleState(role: .system, text: message, streaming: false), hideAfter: 12)
            onStateChanged?()
        }
    }

    // MARK: Microphone and partial transcripts

    private func handleMicrophoneLevel(_ level: Float) {
        microphoneLevel = level
        if phase == .listening {
            pushOrbState()
        }
    }

    private func handlePartial(_ text: String) {
        guard phase == .listening, listeningEnabled else { return }
        liveTranscript = text
        if let id = liveUserItemID, let index = transcript.firstIndex(where: { $0.id == id }) {
            transcript[index].text = text
            transcript[index].isStreaming = true
        } else {
            let item = TranscriptItem(role: .user, text: text, isStreaming: true)
            liveUserItemID = item.id
            transcript.append(item)
            trimTranscript()
        }
        bubbleHideWorkItem?.cancel()
        currentBubble = BubbleState(role: .user, text: text, streaming: true)
        onBubbleUpdate?(currentBubble)
    }

    private func handleUtterance(_ text: String) {
        guard listeningEnabled || phase == .listening else {
            scheduleListenerRestart(after: 0.3)
            return
        }
        liveTranscript = ""
        microphoneLevel = 0
        submitUserText(text, source: "voice")
    }

    private func clearLiveUserItem() {
        if let id = liveUserItemID, let index = transcript.firstIndex(where: { $0.id == id }), transcript[index].isStreaming {
            transcript.remove(at: index)
        }
        liveUserItemID = nil
    }

    // MARK: User turn

    func sendTypedMessage(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if listener.isRunning {
            listener.stop()
            isStartingListener = false
            clearLiveUserItem()
            liveTranscript = ""
            microphoneLevel = 0
        }
        cancelRestart()
        submitUserText(text, source: "typed")
    }

    private func submitUserText(_ raw: String, source: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            resumeListeningAfterTurn()
            return
        }
        let now = CACurrentMediaTime()
        if source == "voice", text == lastSubmittedText, now - lastSubmittedAt < 2.5 {
            Log.info("ignored duplicate voice utterance")
            resumeListeningAfterTurn()
            return
        }
        lastSubmittedText = text
        lastSubmittedAt = now

        // If a previous answer is still streaming or being spoken, drop it quietly.
        if phase == .thinking || phase == .speaking || isStreaming || speaker.isBusy {
            interruptCurrentResponse(announce: false)
        }
        if listener.isRunning {
            listener.stop()
            isStartingListener = false
        }
        cancelRestart()
        microphoneLevel = 0

        // Finalise the transcript row for this user message.
        if let id = liveUserItemID, let index = transcript.firstIndex(where: { $0.id == id }) {
            transcript[index].text = text
            transcript[index].isStreaming = false
            transcript[index].date = Date()
        } else {
            transcript.append(TranscriptItem(role: .user, text: text, isStreaming: false))
        }
        liveUserItemID = nil
        trimTranscript()

        // Prepare a fresh assistant row.
        let assistantItem = TranscriptItem(role: .assistant, text: "正在思考…", isStreaming: true)
        assistantItemID = assistantItem.id
        transcript.append(assistantItem)
        trimTranscript()

        responseGeneration += 1
        let generation = responseGeneration
        currentReply = ""
        currentSources = []
        streamingReply = ""
        chunker = SpeechChunker()
        anyTTSSentForTurn = false
        ttsQueuedFirstChunkForTurn = false
        ttsRestBuffer = ""
        streamCompletedForTurn = false
        isStreaming = true
        ttsEnabledForTurn = settingsStore.settings.voiceReply
        currentStreamTask?.cancel()
        currentStreamTask = nil

        setPhase(.thinking)
        bubbleHideWorkItem?.cancel()
        currentBubble = assistantBubble(text: "正在思考…", streaming: true)
        onBubbleUpdate?(currentBubble)

        guard let key = apiKey, !key.isEmpty else {
            handleTurnFailure(.missingKey, generation: generation)
            return
        }

        let settings = settingsStore.settings
        let userMessage = ChatMessage(role: "user", content: text)
        var systemPrompt = profileStore.buildSystemPrompt(responseStyle: settings.responseStyle)
        if settings.useKnowledgeBase {
            let kb = KnowledgeBase.shared
            if kb.isLoaded {
                let query = retrievalQuery(for: text)
                let hits = kb.search(query: query, topK: settings.knowledgeTopK)
                if !hits.isEmpty {
                    systemPrompt += knowledgeContext(for: hits)
                    currentSources = displaySources(from: hits)
                    if let id = assistantItemID, let index = transcript.firstIndex(where: { $0.id == id }) {
                        transcript[index].sources = currentSources
                    }
                    currentBubble = assistantBubble(text: "正在思考…", streaming: true)
                    onBubbleUpdate?(currentBubble)
                    Log.info("knowledge retrieval: \(hits.count) hits in \(String(format: "%.3f", kb.lastSearchTiming))s; top=\(String(format: "%.3f", hits[0].score)) \(hits[0].shortSource)")
                } else {
                    Log.info("knowledge retrieval: no relevant hits (query chars \(query.count))")
                }
            } else {
                Log.warn("knowledge retrieval skipped: index not loaded (\(kb.loadError ?? "unknown"))")
            }
        }
        let systemMessage = ChatMessage(role: "system", content: systemPrompt)
        let history = Array(conversation.suffix(12))
        let messages = [systemMessage] + history + [userMessage]
        let model = settings.model
        let maxTokens = settings.maxTokens
        Log.info("turn submitted (source=\(source), chars=\(text.count), model=\(model), tts=\(ttsEnabledForTurn))")

        currentStreamTask = api.streamChat(
            apiKey: key,
            model: model,
            messages: messages,
            maxTokens: maxTokens,
            onDelta: { [weak self] delta in self?.handleDelta(delta, generation: generation) },
            onReasoning: { _ in },
            onDone: { [weak self] result in self?.handleStreamDone(result, generation: generation, userMessage: userMessage) }
        )
    }

    private func handleDelta(_ delta: String, generation: Int) {
        guard generation == responseGeneration, isStreaming else { return }
        currentReply += delta
        streamingReply = currentReply
        if let id = assistantItemID, let index = transcript.firstIndex(where: { $0.id == id }) {
            transcript[index].text = currentReply
            transcript[index].isStreaming = true
        }
        currentBubble = assistantBubble(text: currentReply, streaming: true)
        onBubbleUpdate?(currentBubble)

        if ttsEnabledForTurn {
            let chunks = chunker.append(delta)
            for chunk in chunks {
                let cleaned = SpeechText.clean(chunk)
                guard !cleaned.isEmpty else { continue }
                if !ttsQueuedFirstChunkForTurn {
                    ttsQueuedFirstChunkForTurn = true
                    queueTTS(cleaned, first: true)
                } else {
                    ttsRestBuffer += (ttsRestBuffer.isEmpty ? "" : " ") + cleaned
                }
            }
        }
    }

    private func queueTTS(_ cleaned: String, first: Bool) {
        guard !cleaned.isEmpty else { return }
        if first { Log.info("first TTS chunk queued (chars=\(cleaned.count))") }
        anyTTSSentForTurn = true
        speaker.speak(cleaned, rate: Float(settingsStore.settings.voiceRate))
    }

    /// After the stream ends, remaining sentences are grouped into a small
    /// number of synthesis calls. This keeps the neural TTS pipeline smooth:
    /// the first short sentence starts quickly, while one or two follow-up
    /// requests cover the rest instead of one network call per tiny phrase.
    private func splitTTSRest(_ text: String, limit: Int = 38) -> [String] {
        let cleaned = SpeechText.clean(text)
        guard !cleaned.isEmpty else { return [] }
        if cleaned.count <= 46 { return [cleaned] }
        var pieces: [String] = []
        var current = ""
        for ch in cleaned {
            current.append(ch)
            let atBreak = "。！？!?；;，,、 ".contains(ch)
            // Kokoro on a busy CPU is slow per request, so the remainder is
            // kept in short ~40-character pieces: each one is synthesised
            // while the previous piece is playing, keeping speech continuous.
            if (current.count >= limit && atBreak) || current.count >= limit + 10 {
                let piece = current.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、")))
                if !piece.isEmpty { pieces.append(piece) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、")))
        if !tail.isEmpty { pieces.append(tail) }
        return pieces
    }

    private func handleStreamDone(_ result: DeepSeekStreamResult, generation: Int, userMessage: ChatMessage) {
        guard generation == responseGeneration else { return }
        switch result {
        case .finished(let hadContent):
            let reply = currentReply.trimmingCharacters(in: .whitespacesAndNewlines)
            guard hadContent, !reply.isEmpty else {
                handleTurnFailure(.emptyReply, generation: generation)
                return
            }
            isStreaming = false
            streamCompletedForTurn = true

            if ttsEnabledForTurn {
                let remaining = chunker.flush()
                for chunk in remaining {
                    let cleaned = SpeechText.clean(chunk)
                    guard !cleaned.isEmpty else { continue }
                    if !ttsQueuedFirstChunkForTurn {
                        ttsQueuedFirstChunkForTurn = true
                        queueTTS(cleaned, first: true)
                    } else {
                        ttsRestBuffer += (ttsRestBuffer.isEmpty ? "" : " ") + cleaned
                    }
                }
                if !ttsQueuedFirstChunkForTurn {
                    let cleaned = SpeechText.clean(reply)
                    if !cleaned.isEmpty {
                        ttsQueuedFirstChunkForTurn = true
                        queueTTS(cleaned, first: true)
                    }
                }
                if !ttsRestBuffer.isEmpty {
                    let rest = ttsRestBuffer
                    ttsRestBuffer = ""
                    for piece in splitTTSRest(rest) {
                        queueTTS(piece, first: false)
                    }
                }
            }

            // Keep the user/assistant exchange for follow-up questions.
            conversation.append(userMessage)
            conversation.append(ChatMessage(role: "assistant", content: reply))
            while conversation.count > 12 { conversation.removeFirst(2) }

            if let id = assistantItemID, let index = transcript.firstIndex(where: { $0.id == id }) {
                transcript[index].text = reply
                transcript[index].isStreaming = false
            }
            currentBubble = assistantBubble(text: reply, streaming: false)
            onBubbleUpdate?(currentBubble)
            scheduleBubbleHide(after: 8.0)
            Log.info("stream completed (chars=\(reply.count), speakerBusy=\(speaker.isBusy))")

            if ttsEnabledForTurn && speaker.isBusy {
                // Wait for handleSpeechDrained().
                streamCompletedForTurn = true
            } else {
                resumeListeningAfterTurn()
            }

        case .cancelled:
            guard generation == responseGeneration else { return }
            handleTurnFailure(.cancelled, generation: generation)

        case .failed(let error):
            handleTurnFailure(error, generation: generation)
        }
    }

    private func handleTurnFailure(_ error: DeepSeekError, generation: Int) {
        guard generation == responseGeneration else { return }
        isStreaming = false
        currentStreamTask = nil
        speaker.stop()
        let message: String
        if error == .cancelled {
            message = "已取消。"
        } else {
            message = error.errorDescription ?? "出了点问题，请稍后再试。"
        }
        if error == .invalidKey {
            connectionStatus = .failed(message)
        }
        if error != .cancelled {
            Log.warn("turn failed: \(message)")
        }
        let partial = currentReply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = assistantItemID, let index = transcript.firstIndex(where: { $0.id == id }) {
            if error == .cancelled && partial.isEmpty {
                transcript.remove(at: index)
            } else if partial.isEmpty {
                transcript[index].text = message
                transcript[index].isStreaming = false
            } else {
                transcript[index].isStreaming = false
            }
        }
        if error == .cancelled {
            if !partial.isEmpty {
                currentBubble = assistantBubble(text: partial, streaming: false)
            } else {
                currentBubble = BubbleState(role: .system, text: "已打断。", streaming: false)
            }
        } else {
            currentBubble = BubbleState(role: .error, text: message, streaming: false)
        }
        onBubbleUpdate?(currentBubble)
        scheduleBubbleHide(after: error == .cancelled ? 3.0 : 9.0)

        if error != .cancelled {
            // A failed typed message is deliberately not added to history; however a
            // voice user may simply repeat themselves, so nothing else is required.
        }
        resumeListeningAfterTurn()
    }

    // MARK: Speech

    private func handleSpeechStarted() {
        guard phase == .thinking else { return }
        Log.info("TTS started")
        setPhase(.speaking)
    }

    private func handleSpeechDrained() {
        guard phase == .speaking || phase == .thinking else { return }
        Log.info("TTS drained (streaming=\(isStreaming), streamCompleted=\(streamCompletedForTurn))")
        if isStreaming { return }
        if streamCompletedForTurn {
            resumeListeningAfterTurn()
        }
    }

    private func resumeListeningAfterTurn() {
        currentStreamTask = nil
        assistantItemID = nil
        if listeningEnabled && settingsStore.settings.autoListen {
            // Start the recognizer first, then switch the orb to listening.
            Log.info("turn finished; resuming listening")
            startListening(resetErrors: false)
            if !listener.isRunning { setPhase(.paused) }
        } else {
            Log.info("turn finished; staying paused")
            setPhase(.paused)
            onStateChanged?()
        }
    }

    /// If the app was launched while the screen was locked, a pending
    /// permission prompt can prevent the auto-listen session from starting.
    /// Retry once the app becomes active again (e.g. after unlocking).
    private func resumeAutoListenAfterActivation() {
        guard isBootstrapped, settingsStore.settings.autoListen, listeningEnabled else { return }
        guard !listener.isRunning, !isStartingListener, phase == .paused else { return }
        refreshPermissionFlags()
        if microphonePermissionGranted && speechPermissionGranted {
            isRequestingPermission = false
            startListening(resetErrors: true)
        } else if !isRequestingPermission {
            requestPermissionsAndStart()
        }
    }

    // MARK: Barge-in / interruption

    func bargeIn() {
        guard phase == .thinking || phase == .speaking || isStreaming || speaker.isBusy else { return }
        interruptCurrentResponse(announce: true)
        if listeningEnabled {
            startListening(resetErrors: false)
            if !listener.isRunning { setPhase(.paused) }
        } else {
            setPhase(.paused)
        }
    }

    private func interruptCurrentResponse(announce: Bool) {
        guard phase == .thinking || phase == .speaking || isStreaming || speaker.isBusy else { return }
        responseGeneration += 1
        isStreaming = false
        streamCompletedForTurn = false
        currentStreamTask?.cancel()
        currentStreamTask = nil
        speaker.stop()
        chunker = SpeechChunker()
        anyTTSSentForTurn = false
        ttsQueuedFirstChunkForTurn = false
        ttsRestBuffer = ""
        let partial = currentReply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = assistantItemID, let index = transcript.firstIndex(where: { $0.id == id }) {
            if partial.isEmpty {
                transcript.remove(at: index)
            } else {
                transcript[index].text = partial
                transcript[index].isStreaming = false
            }
        }
        assistantItemID = nil
        if announce {
            if !partial.isEmpty {
                currentBubble = assistantBubble(text: partial, streaming: false)
            } else {
                currentBubble = BubbleState(role: .system, text: "已打断，继续听你说。", streaming: false)
            }
            onBubbleUpdate?(currentBubble)
            scheduleBubbleHide(after: 3.0)
        }
    }

    // MARK: Knowledge-base context

    /// Follow-up questions ("那这个呢") need the previous user turn as context.
    private func retrievalQuery(for current: String) -> String {
        let previousUser = conversation.last(where: { $0.role == "user" })?.content
        let needsContext = current.count < 26
            || current.contains("这个") || current.contains("那个") || current.contains("它")
            || current.contains("上述") || current.contains("前面") || current.contains("刚才")
        if let previousUser, needsContext, previousUser != current {
            return String((previousUser + " " + current).prefix(520))
        }
        return String(current.prefix(520))
    }

    private func knowledgeContext(for hits: [KnowledgeHit]) -> String {
        var lines: [String] = []
        lines.append("【本地知识库检索结果｜来自 Binhe 的工作区】")
        lines.append("以下片段由本机检索得到，按相关度排序；如与用户问题无关请忽略。")
        for (index, hit) in hits.enumerated() {
            lines.append("[\(index + 1)] 来源：\(hit.chunk.relPath)（第 \(hit.chunk.ordinal + 1) 段）")
            lines.append(hit.chunk.text)
        }
        lines.append("使用这些片段时请自然说明依据（例如“根据你的研究计划”），语音回答中不要念长路径。")
        return "\n\n" + lines.joined(separator: "\n")
    }

    private func displaySources(from hits: [KnowledgeHit]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for hit in hits {
            let label = hit.shortSource
            if seen.insert(label).inserted { result.append(label) }
            if result.count >= 3 { break }
        }
        return result
    }

    private func assistantBubble(text: String, streaming: Bool) -> BubbleState {
        BubbleState(role: .assistant, text: text, streaming: streaming, sources: currentSources)
    }

    // MARK: Bubble helpers

    private func showBubble(_ bubble: BubbleState, hideAfter: TimeInterval?) {
        bubbleHideWorkItem?.cancel()
        currentBubble = bubble
        onBubbleUpdate?(bubble)
        if let hideAfter { scheduleBubbleHide(after: hideAfter) }
    }

    private func scheduleBubbleHide(after delay: TimeInterval) {
        bubbleHideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.phase == .listening || self.phase == .paused else { return }
            guard self.currentBubble?.streaming != true else { return }
            self.currentBubble = nil
            self.onBubbleUpdate?(nil)
        }
        bubbleHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Transcript helpers

    private func trimTranscript() {
        if transcript.count > 60 { transcript.removeFirst(transcript.count - 60) }
    }

    private func addSystemNote(_ text: String) {
        // System notes are kept out of the bubble stream; they are only helpful
        // when the control panel is open, so keep the transcript quiet by default.
        _ = text
    }

    var phaseSummary: String {
        if phase == .thinking || phase == .speaking { return phase.label }
        if !listeningEnabled { return hasPermissionIssue ? "等待授权" : "已暂停" }
        return phase.label
    }

    // MARK: API key + connection

    @discardableResult
    func updateAPIKey(_ raw: String) -> Bool {
        let key = KeychainStore.sanitize(raw)
        guard !key.isEmpty else { return false }
        guard KeychainStore.save(key, source: .manual) else {
            connectionStatus = .failed("无法把 API Key 写入 macOS 钥匙串。")
            return false
        }
        apiKey = key
        apiKeyPresent = true
        apiKeySource = .manual
        refreshConnectionStatus(silent: false)
        return true
    }

    func removeAPIKey() {
        KeychainStore.delete()
        apiKey = nil
        apiKeyPresent = false
        apiKeySource = .none
        connectionStatus = .missingKey
    }

    func refreshConnectionStatus(silent: Bool) {
        guard let key = apiKey, !key.isEmpty else {
            connectionStatus = .missingKey
            return
        }
        connectionStatus = .testing
        let client = api
        Task { [weak self] in
            do {
                let models = try await client.listModels(apiKey: key)
                await MainActor.run {
                    self?.connectionStatus = .connected(models)
                }
                Log.info("DeepSeek connection ok; models=\(models.joined(separator: ","))")
            } catch {
                let message: String
                if let ds = error as? DeepSeekError { message = ds.errorDescription ?? ds.localizedDescription }
                else { message = error.localizedDescription }
                await MainActor.run {
                    self?.connectionStatus = .failed(message)
                }
                Log.warn("DeepSeek connection check failed: \(message)")
            }
        }
    }

    // MARK: Import

    func setImportMessage(_ message: String?) {
        importMessage = message
    }

    func beginImport(from url: URL) {
        importTask?.cancel()
        isPerformingImport = true
        importMessage = "正在读取导出包…"
        let key = apiKey
        let model = settingsStore.settings.model
        importTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await ChatGPTExportImporter.run(url: url, apiKey: key, model: model)
                await MainActor.run {
                    var updated = self.profileStore.profile
                    if let name = result.name, !name.isEmpty { updated.name = name }
                    if let summary = result.memorySummary, !summary.isEmpty {
                        updated.memorySummary = summary
                        updated.source.method = "ChatGPT 官方导出包（user.json / conversations.json）自动摘要"
                        updated.source.syncedAt = ISO8601DateFormatter().string(from: Date())
                    }
                    updated.notes = "仅保存在本机 ~/Library/Application Support/FRIDAY；对话时会将必要的档案摘要作为系统提示发送给 DeepSeek API。"
                    self.profileStore.update(updated)
                    self.isPerformingImport = false
                    self.importMessage = result.message
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await MainActor.run {
                    self.isPerformingImport = false
                    self.importMessage = "导入失败：\(message)"
                }
            }
        }
    }
}
