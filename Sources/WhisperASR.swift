import Foundation

enum WhisperASRError: LocalizedError {
    case unavailable
    case emptyAudio
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "内置 Whisper 语音识别不可用"
        case .emptyAudio: return "没有检测到有效语音"
        case .failed(let message): return message
        }
    }
}

/// Runs the bundled whisper.cpp CLI (large-v3-turbo, q5_0, Metal) to produce the
/// final transcript of an utterance. Apple's SFSpeechRecognizer still provides
/// live partials and end-of-speech detection, while Whisper supplies accurate
/// Chinese/English mixed text, technical terms and punctuation.
final class WhisperASRClient {
    static let shared = WhisperASRClient()

    let available: Bool
    let detail: String

    private let binaryPath: String?
    private let modelPath: String?
    private let libDirectory: String?
    private let runQueue = DispatchQueue(label: "com.brinley.friday.whisper", qos: .userInitiated)
    private let warmUpLock = NSLock()
    private var didWarmUp = false

    private init() {
        let fm = FileManager.default
        var roots: [URL] = []
        if let res = Bundle.main.resourceURL {
            roots.append(res.appendingPathComponent("NeuralASR", isDirectory: true))
        }
        if let env = ProcessInfo.processInfo.environment["AETHER_RESOURCE_DIR"], !env.isEmpty {
            roots.append(URL(fileURLWithPath: env).appendingPathComponent("NeuralASR", isDirectory: true))
        }
        roots.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/NeuralASR", isDirectory: true))

        var found: URL?
        for root in roots {
            let bin = root.appendingPathComponent("bin/whisper-cli")
            let model = root.appendingPathComponent("models/ggml-large-v3-turbo-q5_0.bin")
            if fm.isExecutableFile(atPath: bin.path), fm.fileExists(atPath: model.path) {
                found = root
                break
            }
        }
        guard let root = found else {
            binaryPath = nil
            modelPath = nil
            libDirectory = nil
            available = false
            detail = "未找到内置的 whisper.cpp 可执行文件或模型"
            Log.warn("whisper ASR: unavailable — \(detail)")
            return
        }
        binaryPath = root.appendingPathComponent("bin/whisper-cli").path
        modelPath = root.appendingPathComponent("models/ggml-large-v3-turbo-q5_0.bin").path
        libDirectory = root.appendingPathComponent("lib").path
        available = true
        detail = "Whisper large-v3-turbo（本地 Metal 加速）"
        Log.info("whisper ASR: available=true — \(detail)")
    }

    // MARK: Warm-up / transcription

    /// Loads the model and compiles Metal kernels once at launch so the first
    /// real utterance does not pay the cold-start cost.
    func warmUp() {
        guard available, let binaryPath, let modelPath, let libDirectory else { return }
        warmUpLock.lock()
        if didWarmUp {
            warmUpLock.unlock()
            return
        }
        didWarmUp = true
        warmUpLock.unlock()

        let dir = AppPaths.supportDirectory.appendingPathComponent("ASR/tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wav = dir.appendingPathComponent("warmup-\(UUID().uuidString).wav")
        let sampleRate = 16_000.0
        var samples = [Float](repeating: 0, count: Int(sampleRate))
        // A quiet speech-like wobble keeps the decoder path warm without being
        // loud or needing any TTS engine.
        for i in samples.indices {
            let t = Double(i) / sampleRate
            samples[i] = Float(sin(2 * .pi * 190 * t) * 0.045 + sin(2 * .pi * 420 * t) * 0.025)
        }
        guard (try? Self.writeWAV(samples: samples, sampleRate: sampleRate, to: wav)) != nil else { return }
        let started = Date()
        runQueue.async {
            let result = Self.runWhisper(
                binaryPath: binaryPath,
                modelPath: modelPath,
                libDirectory: libDirectory,
                wavURL: wav,
                language: "zh",
                prompt: "",
                hints: []
            )
            try? FileManager.default.removeItem(at: wav)
            switch result {
            case .success:
                Log.info("whisper ASR warm-up ready in \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
            case .failure(let error):
                Log.warn("whisper ASR warm-up failed: \(error.localizedDescription)")
            }
        }
    }

    /// Final transcription of a recorded utterance.
    func transcribe(samples: [Float], sampleRate: Double, hints: [String], fallbackText: String) async -> Result<String, WhisperASRError> {
        guard available else { return .failure(.unavailable) }
        let trimmed = Self.trimSilence(samples, sampleRate: sampleRate)
        guard Double(trimmed.count) >= sampleRate * 0.25 else { return .failure(.emptyAudio) }
        let capped = trimmed.count > Int(sampleRate * 50) ? Array(trimmed.prefix(Int(sampleRate * 50))) : trimmed
        let dir = AppPaths.supportDirectory.appendingPathComponent("ASR/tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wav = dir.appendingPathComponent("utt-\(UUID().uuidString).wav")
        do {
            try Self.writeWAV(samples: capped, sampleRate: sampleRate, to: wav)
        } catch {
            return .failure(.failed("无法写入临时音频：\(error.localizedDescription)"))
        }
        defer { try? FileManager.default.removeItem(at: wav) }
        return await transcribeFile(url: wav, hints: hints, fallbackText: fallbackText)
    }

    /// Also used by the headless self-test and diagnostics.
    func transcribeFile(url: URL, hints: [String], fallbackText: String) async -> Result<String, WhisperASRError> {
        guard available, let binaryPath, let modelPath, let libDirectory else { return .failure(.unavailable) }
        let language = Self.language(for: fallbackText)
        let prompt = Self.prompt(hints: hints, language: language)
        return await withCheckedContinuation { continuation in
            runQueue.async {
                let result = Self.runWhisper(
                    binaryPath: binaryPath,
                    modelPath: modelPath,
                    libDirectory: libDirectory,
                    wavURL: url,
                    language: language,
                    prompt: prompt,
                    hints: hints
                )
                continuation.resume(returning: result)
            }
        }
    }

    // MARK: Process execution

    private static func language(for fallbackText: String) -> String {
        let hasCJK = fallbackText.unicodeScalars.contains { isCJK($0) }
        if hasCJK { return "zh" }
        let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2 { return "en" }
        return "auto"
    }

    private static func prompt(hints: [String], language: String) -> String {
        var selected: [String] = []
        var budget = 0
        for hint in hints where !hint.isEmpty {
            let cost = hint.count + 1
            if budget + cost > 480 { continue }
            selected.append(hint)
            budget += cost
        }
        let terms = selected.joined(separator: "、")
        if language == "en" {
            return "Scientific voice assistant transcription in English. Preserve technical terms, casing and punctuation. Terms: \(terms)."
        }
        return "以下是普通话与英文混说的科研对话，请输出简体中文，保留标准英文术语、大小写与标点符号。术语：\(terms)。"
    }

    private static func runWhisper(
        binaryPath: String,
        modelPath: String,
        libDirectory: String,
        wavURL: URL,
        language: String,
        prompt: String,
        hints: [String]
    ) -> Result<String, WhisperASRError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        var args = ["-m", modelPath, "-f", wavURL.path, "-l", language, "-nt", "-t", "6"]
        if !prompt.isEmpty {
            args.append(contentsOf: ["--prompt", prompt])
        }
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        if let existing = env["DYLD_LIBRARY_PATH"], !existing.isEmpty {
            env["DYLD_LIBRARY_PATH"] = libDirectory + ":" + existing
        } else {
            env["DYLD_LIBRARY_PATH"] = libDirectory
        }
        process.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return .failure(.failed("无法启动 Whisper：\(error.localizedDescription)"))
        }

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let watchdog = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 45, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()
        group.wait()

        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            let tail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)
            return .failure(.failed("Whisper 退出码 \(process.terminationStatus)\(tail.isEmpty ? "" : "：\(tail)")"))
        }
        let raw = joinSegments(stdout)
        let repaired = applyTermRepair(raw, hints: hints)
        let normalized = applyTermCasing(normalizeTranscript(repaired), hints: hints)
        guard !normalized.isEmpty else { return .failure(.failed("Whisper 未识别出文字")) }
        return .success(normalized)
    }

    // MARK: Text / audio helpers

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
            || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v)
    }

    private static func isCJK(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { isCJK($0) }
    }

    private static func joinSegments(_ stdout: String) -> String {
        var joined = ""
        for rawLine in stdout.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if joined.isEmpty {
                joined = line
            } else {
                let last = joined.last.map(isCJK) ?? false
                let first = line.first.map(isCJK) ?? false
                joined += (last || first) ? "" : " "
                joined += line
            }
        }
        return joined
    }

    /// Whisper tends to emit ASCII punctuation for Chinese even when the text
    /// is Simplified Chinese. Normalise commas/periods/question marks and
    /// remove spaces between CJK characters so the transcript reads naturally.
    static func normalizeTranscript(_ raw: String) -> String {
        let joined = joinSegments(raw)
        let hasCJK = joined.unicodeScalars.contains { isCJK($0) }
        guard hasCJK else {
            return joined.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let chars = Array(joined)
        var converted = ""
        converted.reserveCapacity(chars.count)
        for (index, ch) in chars.enumerated() {
            switch ch {
            case ",":
                converted.append("，")
            case "?":
                converted.append("？")
            case "!":
                converted.append("！")
            case ";":
                converted.append("；")
            case ":":
                converted.append("：")
            case ".":
                let prev = index > 0 ? chars[index - 1] : nil
                let next = index + 1 < chars.count ? chars[index + 1] : nil
                if let prev, let next, prev.isNumber, next.isNumber {
                    converted.append(".")
                } else if let prev, let next, prev.isASCII, prev.isLetter, next.isASCII, next.isLetter {
                    converted.append(".")
                } else {
                    converted.append("。")
                }
            default:
                converted.append(ch)
            }
        }
        let arr = Array(converted)
        var cleaned = String()
        cleaned.reserveCapacity(arr.count)
        let punctuation = "，。？！；：、"
        for index in arr.indices {
            let ch = arr[index]
            if ch == " " {
                let prev = index > 0 ? arr[index - 1] : nil
                let next = index + 1 < arr.count ? arr[index + 1] : nil
                if let prev, let next {
                    if isCJK(prev) && (isCJK(next) || punctuation.contains(next)) { continue }
                    if punctuation.contains(next) || punctuation.contains(prev) { continue }
                } else if let next, punctuation.contains(next) {
                    continue
                }
                if let prev = cleaned.last, prev == " " { continue }
                cleaned.append(ch)
            } else if ch == "、" {
                let prev = index > 0 ? arr[index - 1] : nil
                let next = index + 1 < arr.count ? arr[index + 1] : nil
                if let prev, let next, isAsciiAlnum(prev), isAsciiAlnum(next) {
                    cleaned.append(" ")
                } else {
                    cleaned.append(ch)
                }
            } else {
                cleaned.append(ch)
            }
        }
        let cleanedChars = Array(cleaned)
        var spaced = String()
        spaced.reserveCapacity(cleanedChars.count + 12)
        for index in cleanedChars.indices {
            let ch = cleanedChars[index]
            if index > 0 {
                let prev = cleanedChars[index - 1]
                let prevLatin = isAsciiAlnum(prev)
                let currLatin = isAsciiAlnum(ch)
                if (isCJKIdeograph(prev) && currLatin) || (prevLatin && isCJKIdeograph(ch)) {
                    if spaced.last != " " { spaced.append(" ") }
                }
            }
            spaced.append(ch)
        }
        return refineQuestionPunctuation(spaced.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func isAsciiAlnum(_ ch: Character) -> Bool {
        guard ch.isASCII else { return false }
        return ch.isLetter || ch.isNumber
    }

    private static func isCJKIdeograph(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    /// Repairs Whisper's habit of splitting CamelCase / hyphenated domain names
    /// into separate words, e.g. "DNN、Grassland" → "dnnGrassland",
    /// "High Light" → "HighLight", "FT Transformer" → "FT-Transformer".
    private static func applyTermRepair(_ text: String, hints: [String]) -> String {
        var result = text
        let terms = hints.filter { term in
            term.count >= 4 && term.unicodeScalars.contains { scalar in
                (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
            } && term.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
                    || (0x30...0x39).contains(v) || v == 0x2D || v == 0x5F
            }
        }.sorted { $0.count > $1.count }
        for term in terms {
            let parts = termParts(term)
            guard parts.count >= 2 else { continue }
            let joined = parts.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[\\s、\\-_]*")
            let pattern = "(?i)(?<![A-Za-z0-9])" + joined + "(?![A-Za-z0-9])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: NSRegularExpression.escapedTemplate(for: term)
            )
        }
        // Whisper occasionally merges the Chinese particle "里" into a preceding
        // English term as "ly" (e.g. "DnnGrasslandlyFormation"). Repair that
        // common code-switch boundary for known terminology.
        for term in terms {
            let pattern = "(?i)(" + NSRegularExpression.escapedPattern(for: term) + ")ly(?=\\s|$|[A-Z]|[\\u4e00-\\u9fff])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: NSRegularExpression.escapedTemplate(for: term) + " 里"
            )
        }
        // Insert a space before an all-caps acronym glued to a preceding word,
        // e.g. "FormationOA" → "Formation OA".
        let acronyms = hints.filter { hint in
            (2...6).contains(hint.count)
                && hint == hint.uppercased() && hint != hint.lowercased()
                && hint.unicodeScalars.allSatisfy { (0x41...0x5A).contains($0.value) }
        }.sorted { $0.count > $1.count }
        if !acronyms.isEmpty {
            let alternatives = acronyms.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            let pattern = "(?<=[a-z])(?=(?:" + alternatives + ")(?![A-Za-z]))"
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: " ")
            }
        }
        return result
    }

    private static func termParts(_ term: String) -> [String] {
        var parts: [String] = []
        var current = ""
        let chars = Array(term)
        for index in chars.indices {
            let ch = chars[index]
            if ch == "-" || ch == "_" {
                if !current.isEmpty { parts.append(current); current = "" }
                continue
            }
            if !current.isEmpty {
                let prev = chars[index - 1]
                let lowerToUpper = prev.isLowercase && ch.isUppercase
                let acronymToWord = prev.isUppercase && ch.isUppercase
                    && index + 1 < chars.count && chars[index + 1].isLowercase
                if lowerToUpper || acronymToWord {
                    parts.append(current)
                    current = String(ch)
                    continue
                }
            }
            current.append(ch)
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    /// Whisper sometimes uses commas where a question mark or a full stop is
    /// clearer, especially on flat synthetic voices. Restore question marks
    /// for clauses with interrogatives and split before new-sentence cues.
    private static func refineQuestionPunctuation(_ text: String) -> String {
        let delimiters = "，。？！；："
        let interrogative = "怎么|怎样|如何|什么|为什么|为何|多少|哪个|哪里|哪儿|哪些|哪天|谁|何时|是否|能否|可否|能不能|可不可以|有没有|吗$|呢$|几"
        let sentenceStarter = "^(另外|最后|然后|此外|接下来|因此|所以|但是|不过|另一方面|总结来说|换句话说|举个例子|比如|第二|第三|首先|其次)"
        var clauses: [String] = []
        var separators: [String] = []
        var current = ""
        for ch in text {
            if delimiters.contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    clauses.append(trimmed)
                    separators.append(String(ch))
                }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            clauses.append(tail)
            separators.append("")
        }
        guard !clauses.isEmpty else { return text }
        var rebuilt = ""
        for index in clauses.indices {
            let clause = clauses[index]
            var separator = index < separators.count ? separators[index] : ""
            let isQuestion = clause.range(of: interrogative, options: .regularExpression) != nil
            let nextStartsSentence = index + 1 < clauses.count
                && clauses[index + 1].range(of: sentenceStarter, options: .regularExpression) != nil
            if separator == "，" {
                if isQuestion {
                    separator = "？"
                } else if nextStartsSentence {
                    separator = "。"
                }
            } else if separator.isEmpty {
                if isQuestion {
                    separator = "？"
                } else if index == clauses.count - 1 || nextStartsSentence {
                    separator = "。"
                } else {
                    separator = "，"
                }
            } else if separator == "。", isQuestion {
                separator = "？"
            }
            rebuilt += clause + separator
        }
        return rebuilt
    }

    /// Restore the canonical casing of known vocabulary/terms from hints, e.g.
    /// "DnnGrassland" → "dnnGrassland", "ft-transformer" → "FT-Transformer".
    private static func applyTermCasing(_ text: String, hints: [String]) -> String {
        let terms = hints.filter { term in
            term.count >= 2 && term.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
                    || (0x30...0x39).contains(v) || v == 0x2D || v == 0x5F || v == 0x2E
            }
        }.sorted { $0.count > $1.count }
        var result = text
        for term in terms {
            let pattern = "(?i)(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: term) + "(?![A-Za-z0-9])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: NSRegularExpression.escapedTemplate(for: term)
            )
        }
        return result
    }

    private static func trimSilence(_ samples: [Float], sampleRate: Double) -> [Float] {
        guard !samples.isEmpty else { return [] }
        var maxAbs: Float = 0
        for value in samples { maxAbs = max(maxAbs, abs(value)) }
        guard maxAbs > 0.003 else { return [] }
        let threshold = max(0.003, maxAbs * 0.035)
        let frame = max(1, Int(sampleRate * 0.02))
        var first = -1
        var last = -1
        var index = 0
        while index < samples.count {
            let end = min(index + frame, samples.count)
            var sum: Float = 0
            for j in index..<end { sum += samples[j] * samples[j] }
            let rms = sqrt(sum / Float(max(1, end - index)))
            if rms >= threshold {
                if first < 0 { first = index }
                last = end
            }
            index = end
        }
        guard first >= 0, last > first else { return [] }
        let pad = Int(sampleRate * 0.15)
        let start = max(0, first - pad)
        let end = min(samples.count, last + pad)
        return Array(samples[start..<end])
    }

    private static func writeWAV(samples: [Float], sampleRate: Double, to url: URL) throws {
        let sr = UInt32(sampleRate.rounded())
        let dataSize = UInt32(samples.count * 2)
        var data = Data()
        data.reserveCapacity(44 + samples.count * 2)
        func append(_ string: String) {
            if let d = string.data(using: .ascii) { data.append(d) }
        }
        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        append("RIFF")
        appendUInt32(36 + dataSize)
        append("WAVE")
        append("fmt ")
        appendUInt32(16)
        appendUInt16(1)                 // PCM
        appendUInt16(1)                 // mono
        appendUInt32(sr)
        appendUInt32(sr * 2)            // byte rate
        appendUInt16(2)                 // block align
        appendUInt16(16)                // bits per sample
        append("data")
        appendUInt32(dataSize)
        var pcm = [Int16](repeating: 0, count: samples.count)
        for i in samples.indices {
            let clamped = max(-1, min(1, samples[i]))
            pcm[i] = Int16(clamped * 32_767)
        }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url, options: .atomic)
    }
}
