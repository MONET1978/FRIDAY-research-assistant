import Foundation

/// Headless verification entry point: `FRIDAY --selftest`.
/// It never writes to the Keychain or sends user profile content to the API.
enum SelfTest {
    private static var failures: [String] = []

    // MARK: Knowledge-base CLI

    static func runKnowledgeBuild() {
        let dataDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/kb-data", isDirectory: true)
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        setenv("AETHER_DATA_DIR", dataDir.path, 1)
        print("Building local knowledge base into \(AppPaths.knowledgeDirectory.path)")
        fflush(stdout)
        var lastLine = ""
        do {
            let manifest = try KnowledgeIndexBuilder.build(
                roots: KnowledgeRoots.defaults(),
                destination: AppPaths.knowledgeDirectory,
                progress: { progress in
                    let line = "[\(progress.phase)] \(Int(progress.fraction * 100))% \(progress.detail)"
                    if line != lastLine, progress.phase != "extracting" || Int(progress.fraction * 100) % 2 == 0 {
                        lastLine = line
                        print(line)
                        fflush(stdout)
                    }
                }
            )
            print("KB_BUILD_OK docs=\(manifest.documentCount) chunks=\(manifest.chunkCount) chars=\(manifest.totalChars) elapsed=\(String(format: "%.1f", manifest.elapsedSeconds))s skipped=\(manifest.skipped)")
            KnowledgeBase.shared.loadIndex()
            print("KB_LOADED=\(KnowledgeBase.shared.isLoaded) error=\(KnowledgeBase.shared.loadError ?? "none")")
            let queries = [
                "欧亚大陆草地群系分类怎么用空间分块交叉验证？",
                "FT-Transformer 和 AOA 不确定性分级",
                "学习率调度器 AdamW 的公式"
            ]
            for query in queries {
                let hits = KnowledgeBase.shared.search(query: query, topK: 5)
                print("QUERY: \(query) [\(hits.count) hits, \(String(format: "%.3f", KnowledgeBase.shared.lastSearchTiming))s]")
                for hit in hits {
                    print(String(format: "  %.3f (sem %.3f lex %.3f) %@ #%d — %@", hit.score, hit.semantic, hit.lexical, hit.chunk.relPath, hit.chunk.ordinal, String(hit.snippet.prefix(110)).replacingOccurrences(of: "\n", with: " ")))
                }
                fflush(stdout)
            }
            exit(0)
        } catch {
            print("KB_BUILD_FAIL: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            fflush(stdout)
            exit(1)
        }
    }

    static func runKnowledgeSearch(_ query: String) {
        KnowledgeBase.shared.loadIndex()
        print("KB_LOADED=\(KnowledgeBase.shared.isLoaded) chunks=\(KnowledgeBase.shared.manifest?.chunkCount ?? 0) dir=\(KnowledgeBase.shared.indexDirectory?.path ?? "none")")
        guard KnowledgeBase.shared.isLoaded else {
            print("KB error: \(KnowledgeBase.shared.loadError ?? "not loaded")")
            exit(1)
        }
        let hits = KnowledgeBase.shared.search(query: query, topK: 6)
        print("QUERY: \(query) [\(hits.count) hits, \(String(format: "%.3f", KnowledgeBase.shared.lastSearchTiming))s]")
        for hit in hits {
            print(String(format: "  %.3f (sem %.3f lex %.3f) %@ #%d", hit.score, hit.semantic, hit.lexical, hit.chunk.relPath, hit.chunk.ordinal))
            print("    \(hit.snippet.replacingOccurrences(of: "\n", with: " "))")
        }
        exit(0)
    }

    static func run() {
        // Keep self-test artefacts inside the workspace instead of touching the
        // user's real Application Support directory.
        let sandboxData = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/selftest-data", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandboxData, withIntermediateDirectories: true)
        setenv("AETHER_DATA_DIR", sandboxData.path, 1)
        Task {
            await runAsync()
            if failures.isEmpty {
                print("SELFTEST: PASS")
                exit(0)
            } else {
                print("SELFTEST: FAIL")
                for failure in failures { print("  - \(failure)") }
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    private static func check(_ condition: Bool, _ label: String) {
        if condition {
            print("  ✓ \(label)")
        } else {
            print("  ✗ \(label)")
            failures.append(label)
        }
    }

    private static func runAsync() async {
        print("FRIDAY self-test")
        print("bundle: \(Bundle.main.bundlePath)")

        // 1. Profile snapshot.
        print("[1] profile")
        let store = ProfileStore()
        let profile = store.profile
        check(!profile.name.isEmpty, "profile name is present")
        check(profile.memorySummary.count >= 1, "profile memory summary has \(profile.memorySummary.count) paragraphs")
        let prompt = store.buildSystemPrompt(responseStyle: .concise)
        check(prompt.contains("FRIDAY") && prompt.contains("ChatGPT Classic"), "FRIDAY research prompt built")
        check(profile.memorySummary.allSatisfy { prompt.contains($0.prefix(12)) }, "memory summary paragraphs included in prompt")
        print("  prompt chars: \(prompt.count), memory paragraphs: \(profile.memorySummary.count)")

        // 2. Speech text helpers.
        print("[2] speech helpers")
        var chunker = SpeechChunker()
        var chunks: [String] = []
        chunks += chunker.append("你好，我是 FRIDAY。今天想先推进欧亚草地群系制图里的哪一件实验？还有")
        chunks += chunker.append("空间分块交叉验证要怎么设计才更稳妥？")
        chunks += chunker.flush()
        check(chunks.count >= 2, "sentence chunker produced \(chunks.count) chunks")
        check(SpeechText.clean("**你好** 😊 https://example.com").contains("链接"), "speech cleaner strips markdown and replaces URLs")
        check(SpeechText.detectLanguage("Hello there") == "en-US", "detectLanguage English")
        check(SpeechText.detectLanguage("你好 FRIDAY") == "zh-CN", "detectLanguage Chinese")
        let zhVoice = SpeechSpeaker.fridayVoice(for: "zh-CN")
        let enVoice = SpeechSpeaker.fridayVoice(for: "en-US")
        check(zhVoice != nil && enVoice != nil, "FRIDAY voices — zh: \(zhVoice?.name ?? "nil"), en: \(enVoice?.name ?? "nil")")
        let neural = NeuralTTSClient.shared
        check(neural.available && neural.builtinModel != nil, "neural TTS engine — \(neural.detail)")
        if let model = neural.builtinModel, ProcessInfo.processInfo.environment["AETHER_TTS_TEST"] == "1" {
            let outURL = AppPaths.supportDirectory.appendingPathComponent("neural-tts-selftest.wav")
            let started = Date()
            let result = await neural.synthesize(
                text: "你好，我是 FRIDAY。神经语音模型自检。",
                speed: 0.9,
                model: model,
                to: outURL
            )
            let attrs = try? FileManager.default.attributesOfItem(atPath: outURL.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            switch result {
            case .success:
                check(size > 2_000, "neural TTS synthesized \(size) bytes in \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
            case .failure(let error):
                check(false, "neural TTS synthesis failed: \(error.localizedDescription)")
            }
            try? FileManager.default.removeItem(at: outURL)
        }
        if let customDir = ProcessInfo.processInfo.environment["AETHER_TTS_CUSTOM_DIR"], !customDir.isEmpty {
            let inspection = NeuralTTSClient.inspect(folderPath: customDir, preferredKind: .vits)
            check(inspection.isValid, "custom model inspection — \(inspection.error ?? inspection.summaryLines.joined(separator: " · "))")
            if let customModel = inspection.makeActiveModel(name: "SelftestCustom", speakerId: 0, language: "zh", isBuiltin: false) {
                let outURL = AppPaths.supportDirectory.appendingPathComponent("custom-tts-selftest.wav")
                let result = await neural.synthesize(text: "你好，这是自定义声音模型测试。", speed: 0.9, model: customModel, to: outURL)
                switch result {
                case .success:
                    let size = ((try? FileManager.default.attributesOfItem(atPath: outURL.path))?[.size] as? NSNumber)?.intValue ?? 0
                    check(size > 2_000, "custom model synthesized \(size) bytes")
                case .failure(let error):
                    check(false, "custom model synthesis failed: \(error.localizedDescription)")
                }
                try? FileManager.default.removeItem(at: outURL)
            }
        }
        let whisper = WhisperASRClient.shared
        check(whisper.available, "whisper ASR engine — \(whisper.detail)")
        check(WhisperASRClient.normalizeTranscript("空间分块,结果?好的.") == "空间分块，结果？好的。", "whisper transcript punctuation normalisation")
        if whisper.available, ProcessInfo.processInfo.environment["AETHER_ASR_TEST"] == "1" {
            let dir = AppPaths.supportDirectory
            let aiff = dir.appendingPathComponent("asr-selftest.aiff")
            let wav = dir.appendingPathComponent("asr-selftest.wav")
            func runTool(_ path: String, _ arguments: [String]) -> Bool {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus == 0
                } catch {
                    return false
                }
            }
            let textForAudio = "FRIDAY，用一句话解释一下 dnnGrassland 里 Formation 和 AOA 的 AOA 不确定性分级，顺便看看 FT-Transformer 的结果。"
            let madeAudio = runTool("/usr/bin/say", ["-v", "Tingting", "-o", aiff.path, textForAudio])
                && runTool("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff.path, wav.path])
            check(madeAudio, "generated mixed zh/en test audio")
            if madeAudio {
                let started = Date()
                let result = await whisper.transcribeFile(
                    url: wav,
                    hints: ["FRIDAY", "dnnGrassland", "Formation", "Alliance", "AOA", "FT-Transformer", "不确定性分级"],
                    fallbackText: "中文测试"
                )
                switch result {
                case .success(let transcript):
                    let lower = transcript.lowercased()
                    check(lower.contains("friday") && lower.contains("dnngrassland") && lower.contains("aoa") && lower.contains("ft-transformer"),
                          "whisper mixed zh/en terms — \(transcript)")
                    check(transcript.contains("，") || transcript.contains("。"), "whisper Chinese punctuation")
                    print("  whisper transcript (\(String(format: "%.2f", Date().timeIntervalSince(started)))s): \(transcript)")
                case .failure(let error):
                    check(false, "whisper transcription failed: \(error.localizedDescription)")
                }
                let longText = "空间分块交叉验证应该怎么设计？请结合我的研究计划，用三句话回答。另外，dnnGrassland 里的 Formation OA 是多少？"
                let madeLong = runTool("/usr/bin/say", ["-v", "Tingting", "-o", aiff.path, longText])
                    && runTool("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff.path, wav.path])
                if madeLong {
                    let result = await whisper.transcribeFile(
                        url: wav,
                        hints: ["FRIDAY", "dnnGrassland", "Formation", "Alliance", "AOA", "FT-Transformer", "OA", "空间分块交叉验证", "不确定性分级"],
                        fallbackText: "中文测试"
                    )
                    if case .success(let transcript) = result {
                        check(transcript.contains("怎么设计？"), "whisper question punctuation — \(transcript)")
                        check(transcript.contains("回答。") || transcript.contains("回答。另外"), "whisper sentence break — \(transcript)")
                        check(transcript.contains("是多少？"), "whisper second question — \(transcript)")
                        print("  whisper multi-sentence: \(transcript)")
                    }
                }
            }
            try? FileManager.default.removeItem(at: aiff)
            try? FileManager.default.removeItem(at: wav)
        }

        // 3. ChatGPT profile import (plain text).
        print("[3] importer")
        let textURL = FileManager.default.temporaryDirectory.appendingPathComponent("aether-selftest-\(UUID().uuidString).txt")
        do {
            try "第一段：用户是一名研究生。\n第二段：用户喜欢简洁的回答。".write(to: textURL, atomically: true, encoding: .utf8)
            let imported = try await ChatGPTExportImporter.run(url: textURL, apiKey: nil, model: "deepseek-flash")
            check((imported.memorySummary?.count ?? 0) == 2, "plain-text importer returns two paragraphs")
            try? FileManager.default.removeItem(at: textURL)
        } catch {
            check(false, "plain-text importer threw: \(error.localizedDescription)")
        }

        // 4. DeepSeek API (uses environment / local credentials read-only).
        print("[4] DeepSeek API")
        guard let key = KeychainStore.localCandidate()?.key else {
            check(false, "no local DeepSeek credential found (set DEEPSEEK_API_KEY)")
            return
        }
        let client = DeepSeekClient.shared
        do {
            let models = try await client.listModels(apiKey: key)
            check(!models.isEmpty, "models endpoint returned \(models.joined(separator: ", "))")
            let chosen = models.contains("deepseek-flash") ? "deepseek-flash" : (models.first ?? "deepseek-flash")

            let start = Date()
            var reply = ""
            let messages = [
                ChatMessage(role: "system", content: "你是一个简洁的中文语音助手，回答不超过 20 个字。"),
                ChatMessage(role: "user", content: "用一句话跟我打个招呼，不要问我问题。")
            ]
            let result: DeepSeekStreamResult = await withCheckedContinuation { continuation in
                _ = client.streamChat(
                    apiKey: key,
                    model: chosen,
                    messages: messages,
                    maxTokens: 160,
                    onDelta: { reply += $0 },
                    onDone: { continuation.resume(returning: $0) }
                )
            }
            let elapsed = Date().timeIntervalSince(start)
            switch result {
            case .finished(let hadContent):
                check(hadContent && !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "streaming chat returned content in \(String(format: "%.2f", elapsed))s")
                print("  reply preview: \(reply.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))")
            case .failed(let error):
                check(false, "streaming chat failed: \(error.errorDescription ?? "unknown")")
            case .cancelled:
                check(false, "streaming chat was cancelled")
            }

            let completion = try await client.complete(
                apiKey: key,
                model: chosen,
                systemPrompt: "你是简洁的中文助手，只输出一个词。",
                userPrompt: "回答：好",
                maxTokens: 64
            )
            check(!completion.isEmpty, "one-shot completion returned \(completion.count) chars")
        } catch {
            let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            check(false, "DeepSeek API error: \(detail)")
        }
    }
}
