import Foundation

enum NeuralTTSError: LocalizedError {
    case unavailable
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "本地神经语音引擎不可用"
        case .failed(let message): return message
        }
    }
}

enum VoiceModelKind: String, Codable, CaseIterable, Identifiable {
    case vits
    case kokoro

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .vits: return "VITS / MeloTTS / Piper"
        case .kokoro: return "Kokoro"
        }
    }
}

enum CustomVoiceKindChoice: String, CaseIterable, Identifiable {
    case auto
    case vits
    case kokoro

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "自动识别"
        case .vits: return "VITS / Piper / MeloTTS"
        case .kokoro: return "Kokoro"
        }
    }

    var preferredKind: VoiceModelKind? {
        switch self {
        case .auto: return nil
        case .vits: return .vits
        case .kokoro: return .kokoro
        }
    }
}

/// Fully resolved configuration for one sherpa-onnx offline TTS model.
struct ActiveVoiceModel: Equatable {
    let id: String
    let name: String
    let kind: VoiceModelKind
    let isBuiltin: Bool
    let folderURL: URL
    let modelURL: URL
    let tokensURL: URL
    let lexiconURLs: [URL]
    let voicesURL: URL?
    let ruleFSTs: [URL]
    let language: String
    let speakerId: Int
    let speedBase: Float
    let speedSlope: Float
    let engineLabel: String

    var sourceLabel: String {
        isBuiltin ? "内置 · \(name)" : "自定义 · \(name)"
    }

    /// Maps the shared 0.38...0.60 rate slider onto the model's native speed
    /// parameter. Kokoro's native pace is already calm, while MeloTTS needs a
    /// slightly lower base to sound composed.
    func speed(forRate rate: Float) -> Float {
        let value = speedBase + (rate - 0.50) * speedSlope
        return max(0.72, min(1.45, value))
    }
}

/// One of the curated voices bundled with the app. Kokoro presets all share
/// the 103-voice v1.1-zh model and simply select different speaker IDs.
struct BuiltinVoicePreset: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    let engineLabel: String
    let folderName: String
    let kind: VoiceModelKind
    let speakerId: Int
    let language: String
    let speedBase: Float
    let speedSlope: Float
    let lexiconFiles: [String]
    let ruleFSTs: [String]
}

struct ResolvedBuiltinPreset: Identifiable, Equatable {
    let preset: BuiltinVoicePreset
    let model: ActiveVoiceModel
    var id: String { preset.id }
}

extension BuiltinVoicePreset {
    static let all: [BuiltinVoicePreset] = [
        BuiltinVoicePreset(
            id: "kokoro-calm-female",
            name: "沉稳女声 · Kokoro",
            detail: "自然偏低的成熟女声，冷静克制（推荐）",
            engineLabel: "Kokoro",
            folderName: "kokoro-multi-lang-v1_1",
            kind: .kokoro,
            speakerId: 8,
            language: "",
            speedBase: 1.0,
            speedSlope: 1.2,
            lexiconFiles: ["lexicon-us-en.txt", "lexicon-zh.txt"],
            ruleFSTs: ["phone-zh.fst", "date-zh.fst", "number-zh.fst"]
        ),
        BuiltinVoicePreset(
            id: "kokoro-calm-male",
            name: "沉稳男声 · Kokoro",
            detail: "低沉克制的男声，适合严肃汇报与阅读",
            engineLabel: "Kokoro",
            folderName: "kokoro-multi-lang-v1_1",
            kind: .kokoro,
            speakerId: 58,
            language: "",
            speedBase: 1.0,
            speedSlope: 1.2,
            lexiconFiles: ["lexicon-us-en.txt", "lexicon-zh.txt"],
            ruleFSTs: ["phone-zh.fst", "date-zh.fst", "number-zh.fst"]
        ),
        BuiltinVoicePreset(
            id: "kokoro-deep-male",
            name: "低沉男声 · Kokoro",
            detail: "音高最低的男声，厚重、沉稳",
            engineLabel: "Kokoro",
            folderName: "kokoro-multi-lang-v1_1",
            kind: .kokoro,
            speakerId: 81,
            language: "",
            speedBase: 1.0,
            speedSlope: 1.2,
            lexiconFiles: ["lexicon-us-en.txt", "lexicon-zh.txt"],
            ruleFSTs: ["phone-zh.fst", "date-zh.fst", "number-zh.fst"]
        ),
        BuiltinVoicePreset(
            id: "melo-female",
            name: "温暖女声 · MeloTTS",
            detail: "原内置 44.1 kHz 女声，偏明亮温暖",
            engineLabel: "MeloTTS",
            folderName: "melo-zh-en",
            kind: .vits,
            speakerId: 0,
            language: "zh",
            speedBase: 0.92,
            speedSlope: 1.4,
            lexiconFiles: ["lexicon.txt"],
            ruleFSTs: ["date.fst", "new_heteronym.fst", "number.fst", "phone.fst"]
        )
    ]
}

/// Result of scanning a model folder; shared by the settings UI and the
/// runtime client so what the user sees is exactly what gets executed.
struct VoiceModelInspection: Equatable {
    var folderPath: String = ""
    var kind: VoiceModelKind?
    var modelFile: String?
    var tokensFile: String?
    var lexiconFiles: [String] = []
    var voicesFile: String?
    var ruleFSTs: [String] = []
    var error: String?
    var summaryLines: [String] = []
    var notes: [String] = []

    var isValid: Bool {
        error == nil && modelFile != nil && tokensFile != nil && (kind != .kokoro || voicesFile != nil)
    }

    func makeActiveModel(name: String, speakerId: Int, language: String, isBuiltin: Bool) -> ActiveVoiceModel? {
        guard isValid, let kind, let modelFile, let tokensFile else { return nil }
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        let modelURL = folder.appendingPathComponent(modelFile)
        let tokensURL = folder.appendingPathComponent(tokensFile)
        let lexicons = lexiconFiles.map { folder.appendingPathComponent($0) }
        let voices = voicesFile.map { folder.appendingPathComponent($0) }
        let fsts = ruleFSTs.map { folder.appendingPathComponent($0) }
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = "\(isBuiltin ? "builtin" : "custom")|\(folder.path)|\(kind.rawValue)|\(speakerId)|\(lang)"
        return ActiveVoiceModel(
            id: id,
            name: name,
            kind: kind,
            isBuiltin: isBuiltin,
            folderURL: folder,
            modelURL: modelURL,
            tokensURL: tokensURL,
            lexiconURLs: lexicons,
            voicesURL: voices,
            ruleFSTs: fsts,
            language: lang,
            speakerId: max(0, speakerId),
            speedBase: kind == .kokoro ? 1.0 : 0.88,
            speedSlope: kind == .kokoro ? 1.2 : 1.4,
            engineLabel: kind == .kokoro ? "Kokoro" : "VITS / MeloTTS / Piper"
        )
    }
}

/// Runs the bundled sherpa-onnx offline TTS binary with curated built-in
/// voices (Kokoro v1.1-zh, MeloTTS) or any user-imported sherpa-onnx-compatible
/// model. Everything stays on this Mac: no network access and no Python
/// runtime are required.
final class NeuralTTSClient {
    static let shared = NeuralTTSClient()

    let binaryPath: String?
    let builtinPresets: [ResolvedBuiltinPreset]
    let supplementalKokoroLexicons: [String]
    let available: Bool
    let detail: String

    private let warmUpLock = NSLock()
    private var warmedModelIDs = Set<String>()

    var builtinModel: ActiveVoiceModel? { builtinPresets.first?.model }

    private init() {
        let fm = FileManager.default
        var rootCandidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            rootCandidates.append(res.appendingPathComponent("NeuralTTS", isDirectory: true))
        }
        if let env = ProcessInfo.processInfo.environment["AETHER_RESOURCE_DIR"], !env.isEmpty {
            rootCandidates.append(URL(fileURLWithPath: env).appendingPathComponent("NeuralTTS", isDirectory: true))
        }
        rootCandidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/NeuralTTS", isDirectory: true))

        var foundRoot: URL?
        for root in rootCandidates {
            let bin = root.appendingPathComponent("bin/sherpa-onnx-offline-tts")
            if fm.isExecutableFile(atPath: bin.path) {
                foundRoot = root
                break
            }
        }
        guard let root = foundRoot else {
            binaryPath = nil
            builtinPresets = []
            supplementalKokoroLexicons = []
            available = false
            detail = "未找到内置的 sherpa-onnx 可执行文件"
            Log.warn("neural TTS: unavailable — \(detail)")
            return
        }
        binaryPath = root.appendingPathComponent("bin/sherpa-onnx-offline-tts").path
        supplementalKokoroLexicons = ["lexicon-tech-en.txt", "lexicon-friday-domain.txt"]
            .map { root.appendingPathComponent("lexicons/\($0)").path }
            .filter { fm.fileExists(atPath: $0) }

        var resolved: [ResolvedBuiltinPreset] = []
        for preset in BuiltinVoicePreset.all {
            if let model = Self.makeBuiltinModel(root: root, preset: preset, supplementalKokoroLexicons: supplementalKokoroLexicons) {
                resolved.append(ResolvedBuiltinPreset(preset: preset, model: model))
            }
        }
        builtinPresets = resolved
        if resolved.isEmpty {
            available = true
            detail = "内置语音模型文件不完整（缺少 Kokoro / MeloTTS 模型）"
        } else {
            available = true
            detail = "本地神经语音就绪：\(resolved.count) 个内置声音（Kokoro / MeloTTS）"
        }
        Log.info("neural TTS: available=\(available) builtinPresets=\(resolved.map { $0.preset.id }.joined(separator: ",")) — \(detail)")
    }

    private static func makeBuiltinModel(root: URL, preset: BuiltinVoicePreset, supplementalKokoroLexicons: [String]) -> ActiveVoiceModel? {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("models/\(preset.folderName)", isDirectory: true)
        func existing(_ name: String) -> URL? {
            let url = folder.appendingPathComponent(name)
            return fm.fileExists(atPath: url.path) ? url : nil
        }
        guard let modelURL = existing("model.onnx") ?? existing("model.int8.onnx"),
              let tokensURL = existing("tokens.txt") else { return nil }
        let voicesURL = preset.kind == .kokoro ? existing("voices.bin") : nil
        if preset.kind == .kokoro && voicesURL == nil { return nil }
        var lexicons = preset.lexiconFiles.compactMap(existing)
        if preset.kind == .kokoro {
            for path in supplementalKokoroLexicons where !lexicons.contains(where: { $0.path == path }) {
                lexicons.append(URL(fileURLWithPath: path))
            }
        }
        let fsts = preset.ruleFSTs.compactMap(existing)
        return ActiveVoiceModel(
            id: "builtin|\(preset.id)|\(folder.path)",
            name: preset.name,
            kind: preset.kind,
            isBuiltin: true,
            folderURL: folder,
            modelURL: modelURL,
            tokensURL: tokensURL,
            lexiconURLs: lexicons,
            voicesURL: voicesURL,
            ruleFSTs: fsts,
            language: preset.language,
            speakerId: preset.speakerId,
            speedBase: preset.speedBase,
            speedSlope: preset.speedSlope,
            engineLabel: preset.engineLabel
        )
    }

    // MARK: Model folder inspection

    /// Scans a folder for sherpa-onnx TTS files. Handles the common VITS /
    /// MeloTTS / Piper layout and Kokoro's model + voices.bin layout.
    static func inspect(folderPath: String, preferredKind: VoiceModelKind? = nil) -> VoiceModelInspection {
        let fm = FileManager.default
        var result = VoiceModelInspection(folderPath: folderPath)
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            result.error = "文件夹不存在"
            return result
        }
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            result.error = "无法读取文件夹内容"
            return result
        }

        let regular = files.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true || $0.pathExtension.lowercased() == "onnx" || $0.pathExtension.lowercased() == "bin" }
        let onnxFiles = regular.filter { $0.pathExtension.lowercased() == "onnx" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let voiceBins = regular.filter {
            $0.pathExtension.lowercased() == "bin" && $0.lastPathComponent.lowercased().contains("voice")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let tokensFile = regular.first { $0.lastPathComponent.lowercased() == "tokens.txt" }
            ?? regular.first { $0.pathExtension.lowercased() == "txt" && $0.lastPathComponent.lowercased().contains("token") }
        let lexicons = regular.filter {
            let n = $0.lastPathComponent.lowercased()
            return n.hasPrefix("lexicon") && n.hasSuffix(".txt")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let ruleFSTs = regular.filter { $0.pathExtension.lowercased() == "fst" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        let kind = preferredKind ?? (voiceBins.isEmpty ? .vits : .kokoro)
        result.kind = kind

        let chosenONNX: URL?
        switch kind {
        case .kokoro:
            chosenONNX = onnxFiles.first { $0.lastPathComponent.lowercased().contains("model") } ?? onnxFiles.first
        case .vits:
            chosenONNX = onnxFiles.first { $0.lastPathComponent.lowercased() == "model.onnx" }
                ?? onnxFiles.first { $0.lastPathComponent.lowercased().contains("model") }
                ?? onnxFiles.first { !$0.lastPathComponent.lowercased().contains("vocoder") }
                ?? onnxFiles.first
        }

        result.modelFile = chosenONNX?.lastPathComponent
        result.tokensFile = tokensFile?.lastPathComponent
        result.voicesFile = voiceBins.first?.lastPathComponent
        result.lexiconFiles = lexicons.map { $0.lastPathComponent }
        result.ruleFSTs = ruleFSTs.map { $0.lastPathComponent }

        if let chosenONNX,
           let attrs = try? fm.attributesOfItem(atPath: chosenONNX.path),
           let size = (attrs[.size] as? NSNumber)?.intValue, size < 500_000 {
            result.error = "模型文件过小（\(size) bytes），可能不是完整模型"
        } else if chosenONNX == nil {
            result.error = "未找到 .onnx 模型文件"
        } else if tokensFile == nil {
            result.error = "未找到 tokens.txt"
        } else if kind == .kokoro && voiceBins.isEmpty {
            result.error = "Kokoro 模型需要 voices*.bin 声音库"
        }

        if let k = result.kind {
            result.summaryLines.append("类型：\(k.displayName)")
        }
        if let m = result.modelFile { result.summaryLines.append("模型：\(m)") }
        if let t = result.tokensFile { result.summaryLines.append("词表：\(t)") }
        if !result.lexiconFiles.isEmpty {
            result.summaryLines.append("词典：" + result.lexiconFiles.joined(separator: ", "))
        }
        if let v = result.voicesFile { result.summaryLines.append("声音库：\(v)") }
        if !result.ruleFSTs.isEmpty {
            result.summaryLines.append("文本规则：" + result.ruleFSTs.joined(separator: ", "))
        }
        if kind == .vits && result.lexiconFiles.isEmpty {
            result.notes.append("未找到 lexicon*.txt；如果朗读时没有声音或发音异常，请换用带词典的模型")
        }
        if kind == .kokoro {
            result.notes.append("Kokoro 的声音由“说话人编号”选择（0 起）；不同模型编号对应的声音不同")
        }
        return result
    }

    /// Resolves settings into the model that should be used for synthesis.
    func resolveActiveModel(for settings: AppSettings) -> (model: ActiveVoiceModel?, error: String?) {
        if settings.useCustomVoice, let custom = settings.customVoice {
            let inspection = Self.inspect(
                folderPath: custom.folderPath,
                preferredKind: VoiceModelKind(rawValue: custom.kind)
            )
            if let error = inspection.error {
                return (nil, "自定义模型不可用：\(error)")
            }
            guard let model = inspection.makeActiveModel(
                name: custom.name.isEmpty ? URL(fileURLWithPath: custom.folderPath).lastPathComponent : custom.name,
                speakerId: custom.speakerId,
                language: custom.language,
                isBuiltin: false
            ) else {
                return (nil, "自定义模型配置无效")
            }
            let missingLexicons = supplementalKokoroLexicons.filter { path in
                !model.lexiconURLs.contains(where: { $0.path == path })
            }
            if model.kind == .kokoro, !missingLexicons.isEmpty {
                let withTech = ActiveVoiceModel(
                    id: model.id,
                    name: model.name,
                    kind: model.kind,
                    isBuiltin: false,
                    folderURL: model.folderURL,
                    modelURL: model.modelURL,
                    tokensURL: model.tokensURL,
                    lexiconURLs: model.lexiconURLs + missingLexicons.map { URL(fileURLWithPath: $0) },
                    voicesURL: model.voicesURL,
                    ruleFSTs: model.ruleFSTs,
                    language: model.language,
                    speakerId: model.speakerId,
                    speedBase: model.speedBase,
                    speedSlope: model.speedSlope,
                    engineLabel: model.engineLabel
                )
                return (withTech, nil)
            }
            return (model, nil)
        }
        if let preset = builtinPresets.first(where: { $0.preset.id == settings.builtinVoiceID }) {
            return (preset.model, nil)
        }
        if let first = builtinPresets.first { return (first.model, nil) }
        return (nil, detail)
    }

    // MARK: Warm-up / synthesis

    /// Loads a model once in the background so the first reply benefits from
    /// a warm file cache. The output audio is thrown away.
    func warmUp(model: ActiveVoiceModel?) {
        guard let model, available, binaryPath != nil else { return }
        warmUpLock.lock()
        if warmedModelIDs.contains(model.id) {
            warmUpLock.unlock()
            return
        }
        warmedModelIDs.insert(model.id)
        warmUpLock.unlock()
        let dir = AppPaths.supportDirectory.appendingPathComponent("NeuralTTS/tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("warmup-\(UUID().uuidString).wav")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let started = Date()
            let result = self.runSynthesis(text: "FRIDAY 就绪。", speed: 1.0, model: model, outputPath: out.path)
            switch result {
            case .success:
                Log.info("neural TTS warm-up ready in \(String(format: "%.2f", Date().timeIntervalSince(started)))s (\(model.sourceLabel))")
            case .failure(let error):
                Log.warn("neural TTS warm-up failed (\(model.sourceLabel)): \(error.localizedDescription)")
            }
            try? FileManager.default.removeItem(at: out)
        }
    }

    /// Synthesises one short passage. Thread-safe; callers may run up to two
    /// of these concurrently.
    func synthesize(text: String, speed: Float, model: ActiveVoiceModel, to output: URL) async -> Result<Void, NeuralTTSError> {
        guard available, binaryPath != nil else { return .failure(.unavailable) }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = self.runSynthesis(text: text, speed: speed, model: model, outputPath: output.path)
                continuation.resume(returning: outcome)
            }
        }
    }

    func runSynthesis(text: String, speed: Float, model: ActiveVoiceModel, outputPath: String) -> Result<Void, NeuralTTSError> {
        guard let binaryPath else { return .failure(.unavailable) }
        let fm = FileManager.default
        try? fm.removeItem(atPath: outputPath)
        let safeSpeed = max(0.65, min(1.45, speed))

        var args: [String] = []
        switch model.kind {
        case .vits:
            args.append("--vits-model=\(model.modelURL.path)")
            args.append("--vits-tokens=\(model.tokensURL.path)")
            if !model.lexiconURLs.isEmpty {
                args.append("--vits-lexicon=" + model.lexiconURLs.map { $0.path }.joined(separator: ","))
            }
            if !model.ruleFSTs.isEmpty {
                args.append("--tts-rule-fsts=" + model.ruleFSTs.map { $0.path }.joined(separator: ","))
            }
            args.append("--sid=\(max(0, model.speakerId))")
            args.append("--speed=" + String(format: "%.2f", safeSpeed))
        case .kokoro:
            args.append("--kokoro-model=\(model.modelURL.path)")
            args.append("--kokoro-tokens=\(model.tokensURL.path)")
            if let voices = model.voicesURL {
                args.append("--kokoro-voices=\(voices.path)")
            }
            if !model.lexiconURLs.isEmpty {
                args.append("--kokoro-lexicon=" + model.lexiconURLs.map { $0.path }.joined(separator: ","))
            }
            let lang = model.language.trimmingCharacters(in: .whitespacesAndNewlines)
            if !lang.isEmpty, lang.lowercased() != "auto" {
                args.append("--kokoro-lang=\(lang)")
            }
            args.append("--sid=\(max(0, model.speakerId))")
            args.append("--kokoro-length-scale=" + String(format: "%.3f", 1.0 / safeSpeed))
        }
        let threads = model.kind == .kokoro ? 8 : 4
        args.append(contentsOf: [
            "--num-threads=\(threads)",
            "--output-filename=\(outputPath)",
            text
        ])

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        let binDir = URL(fileURLWithPath: binaryPath).deletingLastPathComponent().path
        if let existing = env["DYLD_LIBRARY_PATH"], !existing.isEmpty {
            env["DYLD_LIBRARY_PATH"] = binDir + ":" + existing
        } else {
            env["DYLD_LIBRARY_PATH"] = binDir
        }
        process.environment = env
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        do {
            try process.run()
        } catch {
            return .failure(.failed("无法启动本地神经语音：\(error.localizedDescription)"))
        }

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outputPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let watchdog = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 45, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()
        group.wait()

        let attrs = try? fm.attributesOfItem(atPath: outputPath)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        if process.terminationStatus == 0, size > 1_000 {
            return .success(())
        }
        let errText = String(data: errData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let outText = String(data: outData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let details = [errText, outText].filter { !$0.isEmpty }.joined(separator: " | ")
        let message = details.isEmpty ? "sherpa-onnx 退出码 \(process.terminationStatus)" : String(details.suffix(400))
        return .failure(.failed(message))
    }
}
