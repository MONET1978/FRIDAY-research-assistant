import Foundation

struct ChatGPTImportResult {
    var name: String?
    var memorySummary: [String]?
    var message: String
}

enum ChatGPTImportError: LocalizedError {
    case unreadable(String)
    case unsupported(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .unreadable(let detail): return detail
        case .unsupported(let detail): return detail
        case .empty: return "文件里没有找到可用的个人信息或对话。"
        }
    }
}

enum ChatGPTExportImporter {
    static func run(url: URL, apiKey: String?, model: String) async throws -> ChatGPTImportResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "zip":
            return try await importZip(url: url, apiKey: apiKey, model: model)
        case "json":
            return try await importJSON(url: url, apiKey: apiKey, model: model)
        case "txt", "md", "markdown", "text":
            return try importPlainText(url: url)
        default:
            throw ChatGPTImportError.unsupported("不支持的文件类型 .\(ext)。请选择 ChatGPT 导出包 .zip、.json 或 .txt 文件。")
        }
    }

    // MARK: ZIP

    private static func importZip(url: URL, apiKey: String?, model: String) async throws -> ChatGPTImportResult {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("friday-import-\(UUID().uuidString)", isDirectory: true)
        try? fm.removeItem(at: temp)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        try unzip(url, to: temp)

        let files = allFiles(in: temp)
        let userURL = files.first { $0.lastPathComponent.lowercased() == "user.json" }
        let conversationsURL = files.first { $0.lastPathComponent.lowercased() == "conversations.json" }

        var name: String?
        if let userURL, let data = try? Data(contentsOf: userURL) {
            name = parseUserName(data)
        }

        if let conversationsURL {
            let size = (try? fm.attributesOfItem(atPath: conversationsURL.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size < 250_000_000 else {
                throw ChatGPTImportError.unreadable("conversations.json 超过 250 MB，V1 暂不便直接解析。可解压后先只导入 user.json，或手动粘贴记忆摘要。")
            }
            if let data = try? Data(contentsOf: conversationsURL) {
                let conversations = try parseConversations(data)
                let excerpts = buildExcerpts(from: conversations)
                if !excerpts.isEmpty {
                    if let apiKey, !apiKey.isEmpty {
                        do {
                            let summary = try await summarize(excerpts: excerpts, apiKey: apiKey, model: model)
                            return ChatGPTImportResult(
                                name: name,
                                memorySummary: summary,
                                message: "已读取导出包，并用 DeepSeek 把最近 \(excerpts.messageCount) 条提问更新为 \(summary.count) 段记忆摘要。"
                            )
                        } catch {
                            let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                            return ChatGPTImportResult(
                                name: name,
                                memorySummary: nil,
                                message: "已读取导出包中的姓名，但对话摘要失败：\(detail)"
                            )
                        }
                    } else {
                        return ChatGPTImportResult(
                            name: name,
                            memorySummary: nil,
                            message: "已读取导出包中的姓名。配置 DeepSeek API Key 后，可以从对话自动生成记忆摘要。"
                        )
                    }
                }
            }
        }

        if let name {
            return ChatGPTImportResult(name: name, memorySummary: nil, message: "已读取导出包中的姓名；没有找到可摘要的对话记录，记忆摘要保持不变。")
        }
        throw ChatGPTImportError.empty
    }

    private static func unzip(_ zipURL: URL, to destination: URL) throws {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipURL.path, destination.path]
        let pipe = Pipe()
        ditto.standardOutput = pipe
        ditto.standardError = pipe
        do {
            try ditto.run()
            ditto.waitUntilExit()
            if ditto.terminationStatus == 0 { return }
        } catch {
            Log.warn("ditto failed: \(error.localizedDescription)")
        }
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-o", "-q", zipURL.path, "-d", destination.path]
        unzip.standardOutput = pipe
        unzip.standardError = pipe
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else {
            throw ChatGPTImportError.unreadable("无法解压这个 ZIP 文件，请确认它是 ChatGPT 官方导出的压缩包。")
        }
    }

    private static func allFiles(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append(url)
            }
        }
        return files
    }

    // MARK: JSON / text

    private static func importJSON(url: URL, apiKey: String?, model: String) async throws -> ChatGPTImportResult {
        let data = try Data(contentsOf: url)
        // Our own editable profile format.
        if let profile = try? JSONDecoder().decode(UserProfile.self, from: data), !profile.memorySummary.isEmpty || !profile.name.isEmpty {
            return ChatGPTImportResult(
                name: profile.name,
                memorySummary: profile.memorySummary.isEmpty ? nil : profile.memorySummary,
                message: "已导入 FRIDAY 个人档案 JSON。"
            )
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            throw ChatGPTImportError.unreadable("这个 JSON 文件无法解析。")
        }
        if let dict = obj as? [String: Any] {
            if let conversations = dict["conversations"] as? [[String: Any]] {
                return try await summarizeConversations(conversations, name: dict["name"] as? String, apiKey: apiKey, model: model)
            }
            // ChatGPT export user.json or similar.
            if let name = dict["name"] as? String, !name.isEmpty {
                let directSummary = extractLooseMemory(from: dict)
                if let directSummary {
                    return ChatGPTImportResult(name: name, memorySummary: directSummary, message: "已导入 JSON 中的姓名与记忆信息。")
                }
                return ChatGPTImportResult(name: name, memorySummary: nil, message: "已导入 JSON 中的姓名。这个文件没有对话内容，记忆摘要保持不变。")
            }
            if dict["mapping"] != nil {
                return try await summarizeConversations([dict], name: nil, apiKey: apiKey, model: model)
            }
        }
        if let conversations = obj as? [[String: Any]] {
            return try await summarizeConversations(conversations, name: nil, apiKey: apiKey, model: model)
        }
        throw ChatGPTImportError.unsupported("没有在这个 JSON 中识别到 ChatGPT 导出数据、FRIDAY 档案或对话记录。")
    }

    private static func extractLooseMemory(from dict: [String: Any]) -> [String]? {
        let keys = ["memorySummary", "memory_summary", "memories", "memory", "about", "details"]
        for key in keys {
            if let arr = dict[key] as? [String] {
                let cleaned = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                if !cleaned.isEmpty { return cleaned }
            }
            if let text = dict[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return splitParagraphs(text)
            }
        }
        return nil
    }

    private static func importPlainText(url: URL) throws -> ChatGPTImportResult {
        let raw = try String(contentsOf: url, encoding: .utf8)
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ChatGPTImportError.empty }
        let paragraphs = splitParagraphs(text)
        return ChatGPTImportResult(
            name: nil,
            memorySummary: paragraphs.isEmpty ? [text] : paragraphs,
            message: "已导入文本，并更新为 \(paragraphs.count) 段记忆摘要。你可以在下面的文本框继续修改。"
        )
    }

    private static func summarizeConversations(_ conversations: [[String: Any]], name: String?, apiKey: String?, model: String) async throws -> ChatGPTImportResult {
        let excerpts = buildExcerpts(from: conversations)
        guard !excerpts.isEmpty else {
            if let name { return ChatGPTImportResult(name: name, memorySummary: nil, message: "已读取姓名；对话中没有足够文本可用于摘要。") }
            throw ChatGPTImportError.empty
        }
        guard let apiKey, !apiKey.isEmpty else {
            return ChatGPTImportResult(name: name, memorySummary: nil, message: "已找到 \(excerpts.messageCount) 条对话，但配置 DeepSeek API Key 后才能自动生成记忆摘要。")
        }
        do {
            let summary = try await summarize(excerpts: excerpts, apiKey: apiKey, model: model)
            return ChatGPTImportResult(name: name, memorySummary: summary, message: "已根据 \(excerpts.messageCount) 条提问生成 \(summary.count) 段记忆摘要。")
        } catch {
            let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return ChatGPTImportResult(name: name, memorySummary: nil, message: "已读取对话，但摘要失败：\(detail)")
        }
    }

    // MARK: Parsing helpers

    private static func parseUserName(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let name = obj["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func parseConversations(_ data: Data) throws -> [[String: Any]] {
        do {
            let obj = try JSONSerialization.jsonObject(with: data)
            if let arr = obj as? [[String: Any]] { return arr }
            if let dict = obj as? [String: Any], let arr = dict["conversations"] as? [[String: Any]] { return arr }
        } catch {
            throw ChatGPTImportError.unreadable("conversations.json 解析失败：\(error.localizedDescription)")
        }
        throw ChatGPTImportError.unreadable("conversations.json 的结构与 ChatGPT 官方导出格式不一致。")
    }

    private struct Excerpts {
        var text: String
        var messageCount: Int
        var isEmpty: Bool { messageCount == 0 || text.isEmpty }
    }

    private static func buildExcerpts(from conversations: [[String: Any]]) -> Excerpts {
        struct Record {
            var time: Double
            var title: String
            var text: String
        }
        var records: [Record] = []
        for conv in conversations {
            let title = (conv["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "未命名对话"
            guard let mapping = conv["mapping"] as? [String: Any] else { continue }
            for (_, nodeAny) in mapping {
                guard let node = nodeAny as? [String: Any],
                      let msg = node["message"] as? [String: Any],
                      let author = msg["author"] as? [String: Any],
                      (author["role"] as? String) == "user",
                      let content = msg["content"] as? [String: Any] else { continue }
                let contentType = content["content_type"] as? String ?? ""
                if !contentType.isEmpty && !contentType.contains("text") { continue }
                var text = ""
                if let parts = content["parts"] as? [Any] {
                    for part in parts {
                        if let s = part as? String { text += s + "\n" }
                    }
                }
                if text.isEmpty, let s = content["text"] as? String { text = s }
                text = cleanExcerpt(text)
                guard text.count >= 4 else { continue }
                let time = (msg["create_time"] as? Double) ?? 0
                records.append(Record(time: time, title: title, text: text))
            }
        }
        records.sort { $0.time > $1.time }
        var selected: [Record] = []
        var total = 0
        for record in records {
            let segment = "【\(record.title)】\n\(record.text)\n"
            if total + segment.count > 14000 && !selected.isEmpty { break }
            selected.append(record)
            total += segment.count
            if selected.count >= 70 { break }
        }
        guard !selected.isEmpty else { return Excerpts(text: "", messageCount: 0) }
        selected.reverse()
        return Excerpts(text: selected.map { "【\($0.title)】\n\($0.text)" }.joined(separator: "\n\n"), messageCount: selected.count)
    }

    private static func cleanExcerpt(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: "\\[image[^\\]]*\\]", with: "", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]{1,80}>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Skip obvious secrets rather than feeding them into a summary.
        if text.contains("sk-") && text.count > 40 { return "" }
        if text.count > 500 { text = String(text.prefix(500)) + "…" }
        return text
    }

    private static func splitParagraphs(_ text: String) -> [String] {
        var paragraphs: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            line = line.replacingOccurrences(of: #"^[\-\*•·]\s*"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^\d+[\.、\)]\s*"#, with: "", options: .regularExpression)
            if !line.isEmpty { paragraphs.append(line) }
        }
        return paragraphs
    }

    private static func summarize(excerpts: Excerpts, apiKey: String, model: String) async throws -> [String] {
        let systemPrompt = """
        你是一个个人档案整理助手。你会收到用户本人在 ChatGPT 中的一部分历史提问摘录（按时间排序，可能不完整）。请只根据摘录中反复出现、相对稳定的事实与偏好，整理出 4 到 7 段中文记忆摘要，用来让另一个语音助手更了解用户。
        要求：
        1. 只写摘录中有依据的信息，不要猜测或编造。
        2. 优先覆盖身份与研究方向、正在做的项目或工作、长期目标与关注点、沟通与回答偏好、与学习/科研/生活相关的重要背景。
        3. 每段直接陈述，以“你”开头更自然；不要 Markdown 标题、编号、项目符号、加粗或 emoji。
        4. 每段只写一到三句话，段与段之间用换行分隔，总长度 300 到 900 字。
        5. 不要包含邮箱、电话、密码、API Key、住址等敏感凭据；不要逐字复述很长的问题。
        """
        let userPrompt = "以下是按时间排序的对话摘录：\n\n" + excerpts.text
        let raw = try await DeepSeekClient.shared.complete(
            apiKey: apiKey,
            model: model,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxTokens: 1100
        )
        var paragraphs = splitParagraphs(raw)
        paragraphs = paragraphs.filter { $0.count >= 6 }
        if paragraphs.count > 9 { paragraphs = Array(paragraphs.prefix(9)) }
        guard !paragraphs.isEmpty else { throw DeepSeekError.emptyReply }
        return paragraphs
    }
}
