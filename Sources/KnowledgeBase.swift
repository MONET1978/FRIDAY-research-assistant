import Accelerate
import Combine
import Foundation
import NaturalLanguage
import PDFKit

// MARK: - Configuration

struct KnowledgeRoot: Codable, Hashable {
    var id: String
    var name: String
    var path: String
    var priority: Float
}

enum KnowledgeRoots {
    static func defaults() -> [KnowledgeRoot] {
        let home = NSHomeDirectory()
        let highlight = home + "/Desktop/HighLight"
        return [
            KnowledgeRoot(id: "my_research", name: "my_research", path: highlight + "/my_research", priority: 1.25),
            KnowledgeRoot(id: "machine_learning", name: "机器学习", path: home + "/Desktop/机器学习", priority: 1.15),
            KnowledgeRoot(id: "highlight", name: "HighLight", path: highlight, priority: 1.0)
        ]
    }

    static func installedPaths() -> [String] {
        defaults().map(\.path)
    }
}

struct KnowledgeBuildProgress: Equatable {
    var phase: String
    var fraction: Double
    var detail: String
}

enum KnowledgeError: LocalizedError {
    case embedderUnavailable
    case noDocuments
    case unreadable(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .embedderUnavailable:
            return "无法加载 Apple 本机语义嵌入模型（中文 / English）。请确认 macOS 语言资源可用后重试。"
        case .noDocuments:
            return "在知识库目录中没有找到可索引的文档。"
        case .unreadable(let detail):
            return detail
        case .cancelled:
            return "已取消。"
        }
    }
}

struct KnowledgeChunk: Codable {
    var id: Int
    var root: String
    var relPath: String
    var title: String
    var kind: String
    var ordinal: Int
    var text: String
    var priority: Float
}

struct KnowledgeManifest: Codable {
    var schema: Int = 1
    var app: String = "FRIDAY"
    var builtAt: String
    var roots: [KnowledgeRoot]
    var documentCount: Int
    var chunkCount: Int
    var zhDimension: Int
    var enDimension: Int
    var zhModel: String
    var enModel: String
    var totalChars: Int
    var elapsedSeconds: Double
    var skipped: [String: Int]
    var chunkMaxChars: Int
    var notes: String

    var vectorStride: Int { zhDimension + enDimension }

    var builtAtDate: Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: builtAt) ?? ISO8601DateFormatter().date(from: builtAt)
    }
}

// MARK: - Chunking

enum KnowledgeChunker {
    static func normalizeText(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        s = s.replacingOccurrences(of: "\u{000C}", with: "\n").replacingOccurrences(of: "\u{0000}", with: "")
        s = s.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func chunks(for raw: String, maxLength: Int = 760, overlap: Int = 80) -> [String] {
        let text = normalizeText(raw)
        guard !text.isEmpty else { return [] }
        if text.count <= maxLength { return [text] }
        let paragraphs = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var chunks: [String] = []
        var current = ""
        for paragraph in paragraphs {
            if paragraph.count > maxLength {
                if !current.isEmpty {
                    chunks.append(current)
                    current = ""
                }
                chunks.append(contentsOf: splitLongParagraph(paragraph, maxLength: maxLength, overlap: overlap))
            } else if current.isEmpty {
                current = paragraph
            } else if current.count + 1 + paragraph.count <= maxLength {
                current += "\n" + paragraph
            } else {
                chunks.append(current)
                let carry = tailOverlap(of: current, maxChars: overlap)
                let next = carry.isEmpty ? paragraph : carry + "\n" + paragraph
                current = next.count <= maxLength + overlap ? next : paragraph
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).count >= 20 }
    }

    static func embeddingSegments(_ text: String, maxLength: Int = 230) -> [String] {
        let chars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !chars.isEmpty else { return [] }
        if chars.count <= maxLength { return [String(chars)] }
        var segments: [String] = []
        var start = 0
        while start < chars.count {
            var end = min(start + maxLength, chars.count)
            if end < chars.count {
                let floor = max(start + maxLength * 7 / 10, start + 1)
                var j = end - 1
                while j >= floor {
                    let c = chars[j]
                    if "。！？!?；;\n.，,、：: ".contains(c) {
                        end = j + 1
                        break
                    }
                    j -= 1
                }
            }
            let piece = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { segments.append(piece) }
            start = end
        }
        return segments
    }

    private static func tailOverlap(of text: String, maxChars: Int) -> String {
        guard maxChars > 0, text.count > maxChars else { return text }
        let suffix = String(text.suffix(maxChars))
        if let nl = suffix.firstIndex(of: "\n") {
            let after = suffix.index(after: nl)
            if after < suffix.endIndex {
                let piece = String(suffix[after...]).trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { return piece }
            }
        }
        if let space = suffix.firstIndex(of: " ") {
            let after = suffix.index(after: space)
            if after < suffix.endIndex {
                let piece = String(suffix[after...]).trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { return piece }
            }
        }
        return suffix
    }

    private static func splitLongParagraph(_ paragraph: String, maxLength: Int, overlap: Int) -> [String] {
        let chars = Array(paragraph)
        var result: [String] = []
        var start = 0
        while start < chars.count {
            var end = min(start + maxLength, chars.count)
            if end < chars.count {
                let floor = max(start + maxLength * 6 / 10, start + 1)
                var soft: Int?
                var cut: Int?
                var j = end - 1
                while j >= floor {
                    let c = chars[j]
                    if "。！？!?；;\n".contains(c) {
                        cut = j + 1
                        break
                    }
                    if soft == nil && "，,、：: ".contains(c) { soft = j + 1 }
                    j -= 1
                }
                end = cut ?? soft ?? end
            }
            let piece = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { result.append(piece) }
            if end >= chars.count { break }
            var next = max(start + 1, end - overlap)
            while next < end && chars[next].isWhitespace { next += 1 }
            start = next
        }
        return result
    }
}

// MARK: - On-device embeddings (Apple NaturalLanguage)

final class KnowledgeTextEmbedder {
    private let zhModel: NLContextualEmbedding?
    private let enModel: NLContextualEmbedding?
    let zhDimension: Int
    let enDimension: Int
    let stride: Int
    let zhModelIdentifier: String
    let enModelIdentifier: String

    init?() {
        let zh = NLContextualEmbedding.contextualEmbeddings(forValues: [.languages: [NLLanguage.simplifiedChinese]]).first
        let en = NLContextualEmbedding.contextualEmbeddings(forValues: [.languages: [NLLanguage.english]]).first
        guard let zh, let en else { return nil }
        do {
            try zh.load()
            try en.load()
        } catch {
            Log.warn("knowledge embedder failed to load: \(error.localizedDescription)")
            return nil
        }
        zhModel = zh
        enModel = en
        zhDimension = zh.dimension
        enDimension = en.dimension
        stride = zh.dimension + en.dimension
        zhModelIdentifier = zh.modelIdentifier
        enModelIdentifier = en.modelIdentifier
    }

    deinit {
        zhModel?.unload()
        enModel?.unload()
    }

    func embed(_ text: String) -> [Float] {
        let z = Self.embed(with: zhModel, text: text, language: .simplifiedChinese, dimension: zhDimension)
        let e = Self.embed(with: enModel, text: text, language: .english, dimension: enDimension)
        return z + e
    }

    /// Query-time embedding only needs the model that matches the question's
    /// language; embedding both doubled retrieval latency for no benefit.
    func embedQuery(_ text: String, chineseOnly: Bool) -> [Float] {
        if chineseOnly {
            let z = Self.embed(with: zhModel, text: text, language: .simplifiedChinese, dimension: zhDimension)
            return z + [Float](repeating: 0, count: enDimension)
        } else {
            let e = Self.embed(with: enModel, text: text, language: .english, dimension: enDimension)
            return [Float](repeating: 0, count: zhDimension) + e
        }
    }

    /// Index-time embedding: Chinese-dominant passages are embedded with the
    /// Chinese model, everything else with the English model. This roughly
    /// halves indexing time and storage compute while query-time search still
    /// embeds the question with both models and takes the stronger similarity.
    func embedForIndex(_ text: String) -> [Float] {
        var cjk = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) { cjk += 1 }
            else if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) { latin += 1 }
        }
        let useChinese = cjk >= 8 || (cjk > 0 && cjk * 2 >= latin)
        if useChinese {
            let z = Self.embed(with: zhModel, text: text, language: .simplifiedChinese, dimension: zhDimension)
            return z + [Float](repeating: 0, count: enDimension)
        } else {
            let e = Self.embed(with: enModel, text: text, language: .english, dimension: enDimension)
            return [Float](repeating: 0, count: zhDimension) + e
        }
    }

    static func embed(with model: NLContextualEmbedding?, text: String, language: NLLanguage, dimension: Int) -> [Float] {
        guard let model, dimension > 0 else { return [] }
        let segments = KnowledgeChunker.embeddingSegments(text)
        var sum = [Float](repeating: 0, count: dimension)
        var tokenCount: Float = 0
        for segment in segments {
            guard let result = try? model.embeddingResult(for: segment, language: language) else { continue }
            result.enumerateTokenVectors(in: segment.startIndex..<segment.endIndex) { vector, _ in
                let limit = min(dimension, vector.count)
                for i in 0..<limit { sum[i] += Float(vector[i]) }
                tokenCount += 1
                return true
            }
        }
        guard tokenCount > 0 else { return sum }
        let inverse = 1.0 / tokenCount
        var norm: Float = 0
        for i in 0..<dimension {
            sum[i] *= inverse
            norm += sum[i] * sum[i]
        }
        if norm > 1e-12 {
            let invNorm = 1.0 / sqrt(norm)
            for i in 0..<dimension { sum[i] *= invNorm }
        }
        return sum
    }
}

// MARK: - Text extraction

enum KnowledgeExtractor {
    static func extractText(from url: URL, kind: String, maxChars: Int) throws -> String {
        switch kind {
        case "pdf":
            return try extractPDF(url, maxChars: maxChars)
        case "doc", "html":
            return try extractWithTextutil(url, maxChars: maxChars)
        case "ipynb":
            return try extractNotebook(url, maxChars: maxChars)
        default:
            return try extractPlain(url, maxChars: maxChars)
        }
    }

    private static func extractPlain(_ url: URL, maxChars: Int) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !data.isEmpty else { return "" }
        var text: String?
        if data.count >= 2, data[0] == 0xFF, data[1] == 0xFE { text = String(data: data, encoding: .utf16LittleEndian) }
        if data.count >= 2, data[0] == 0xFE, data[1] == 0xFF { text = String(data: data, encoding: .utf16BigEndian) }
        if text == nil { text = String(data: data, encoding: .utf8) }
        if text == nil { text = String(data: data, encoding: .utf16) }
        if text == nil { text = String(data: data, encoding: .isoLatin1) }
        guard let value = text else { throw KnowledgeError.unreadable("无法解码文本：\(url.lastPathComponent)") }
        return String(value.prefix(maxChars))
    }

    private static func extractWithTextutil(_ url: URL, maxChars: Int) throws -> String {
        let fm = FileManager.default
        let tempDir = AppPaths.supportDirectory.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let outURL = tempDir.appendingPathComponent("kb-\(UUID().uuidString).txt")
        defer { try? fm.removeItem(at: outURL) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = ["-convert", "txt", "-output", outURL.path, url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw KnowledgeError.unreadable("textutil 启动失败：\(error.localizedDescription)")
        }
        guard process.terminationStatus == 0, fm.fileExists(atPath: outURL.path) else {
            throw KnowledgeError.unreadable("textutil 无法转换 \(url.lastPathComponent)（退出码 \(process.terminationStatus)）")
        }
        let data = try Data(contentsOf: outURL, options: .mappedIfSafe)
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return String(text.prefix(maxChars))
    }

    private static func extractPDF(_ url: URL, maxChars: Int) throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw KnowledgeError.unreadable("PDF 无法打开：\(url.lastPathComponent)")
        }
        guard !document.isLocked else { throw KnowledgeError.unreadable("PDF 已加密：\(url.lastPathComponent)") }
        let pageLimit = min(document.pageCount, 85)
        var pieces: [String] = []
        var total = 0
        for pageIndex in 0..<pageLimit {
            autoreleasepool {
                if let pageText = document.page(at: pageIndex)?.string {
                    let cleaned = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        pieces.append(cleaned)
                        total += cleaned.count + 1
                    }
                }
            }
            if total >= maxChars { break }
        }
        return String(pieces.joined(separator: "\n").prefix(maxChars))
    }

    private static func extractNotebook(_ url: URL, maxChars: Int) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cells = obj["cells"] as? [[String: Any]] else {
            return try extractPlain(url, maxChars: maxChars)
        }
        var pieces: [String] = []
        var total = 0
        for cell in cells {
            let cellType = cell["cell_type"] as? String ?? "cell"
            var source = ""
            if let parts = cell["source"] as? [String] {
                source = parts.joined()
            } else if let text = cell["source"] as? String {
                source = text
            }
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            pieces.append("[\(cellType)]\n\(trimmed)")
            total += trimmed.count
            if total >= maxChars { break }
        }
        return String(pieces.joined(separator: "\n\n").prefix(maxChars))
    }
}

// MARK: - Index builder

enum KnowledgeIndexBuilder {
    private struct Candidate {
        var url: URL
        var rootID: String
        var root: String
        var relativePath: String
        var displayPath: String
        var title: String
        var ext: String
        var kind: String
        var maxChars: Int
        var priority: Float
        var size: Int
    }

    private struct RawChunk {
        var ordinal: Int
        var text: String
    }

    private struct RawDocument {
        var candidate: Candidate
        var chunks: [RawChunk]
    }

    static let chunkMaxChars = 760
    static let chunkOverlap = 80
    static let maxChunks = 6000

    static func build(
        roots: [KnowledgeRoot] = KnowledgeRoots.defaults(),
        destination: URL = AppPaths.knowledgeDirectory,
        progress: @escaping (KnowledgeBuildProgress) -> Void
    ) throws -> KnowledgeManifest {
        let start = Date()
        progress(KnowledgeBuildProgress(phase: "scanning", fraction: 0.0, detail: "扫描工作区…"))
        let candidates = collectCandidates(roots: roots, progress: progress)
        guard !candidates.isEmpty else { throw KnowledgeError.noDocuments }
        Log.info("knowledge build: \(candidates.count) candidate files from \(roots.count) roots")

        // Phase 1 — extract and chunk.
        var docs: [RawDocument] = []
        var skipped: [String: Int] = [:]
        let extractionStart = Date()
        for (index, candidate) in candidates.enumerated() {
            autoreleasepool {
                let fraction = 0.02 + 0.15 * Double(index + 1) / Double(candidates.count)
                progress(KnowledgeBuildProgress(
                    phase: "extracting",
                    fraction: fraction,
                    detail: "读取 \(index + 1)/\(candidates.count) · \(shortPath(candidate.displayPath))"
                ))
                do {
                    let raw = try KnowledgeExtractor.extractText(from: candidate.url, kind: candidate.kind, maxChars: candidate.maxChars)
                    let normalized = KnowledgeChunker.normalizeText(raw)
                    guard normalized.count >= 60 else {
                        skipped["too_short", default: 0] += 1
                        return
                    }
                    let pieces = KnowledgeChunker.chunks(for: normalized, maxLength: chunkMaxChars, overlap: chunkOverlap)
                        .filter { Self.isUsefulChunk($0) }
                    guard !pieces.isEmpty else {
                        skipped["too_short", default: 0] += 1
                        return
                    }
                    // Reject image-only / scanned PDFs, empty conversions, and
                    // documents dominated by unsupported scripts (e.g. Russian
                    // reference books) so the index stays Chinese/English-centric.
                    var letterCount = 0
                    var supportedLetters = 0
                    for scalar in normalized.unicodeScalars where scalar.properties.isAlphabetic {
                        letterCount += 1
                        let v = scalar.value
                        let isCJK = (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
                        let isLatin = (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
                        if isCJK || isLatin { supportedLetters += 1 }
                    }
                    guard supportedLetters >= 45 else {
                        skipped["no_text_\(candidate.ext)", default: 0] += 1
                        return
                    }
                    guard Double(supportedLetters) / Double(max(1, letterCount)) >= 0.45 else {
                        skipped["unsupported_language", default: 0] += 1
                        return
                    }
                    let cap = chunkCap(for: candidate)
                    let selected = Self.selectChunks(from: pieces, cap: cap)
                    docs.append(RawDocument(candidate: candidate, chunks: selected))
                } catch {
                    skipped["extract_failed_\(candidate.ext)", default: 0] += 1
                    if KnowledgeExtractor.isPDF(candidate.kind) {
                        Log.warn("knowledge: skipped PDF \(shortPath(candidate.displayPath)): \(error.localizedDescription)")
                    }
                }
            }
            if (index + 1) % 60 == 0 {
                Log.info("knowledge extract progress: \(index + 1)/\(candidates.count) files, \(docs.count) docs, \(docs.reduce(0) { $0 + $1.chunks.count }) chunks")
            }
        }
        Log.info("knowledge extract finished in \(String(format: "%.1f", Date().timeIntervalSince(extractionStart)))s: \(docs.count) docs, skipped \(skipped)")

        // Keep the index fast enough for an in-app rebuild. Each requested root
        // gets a quota so that large PDF collections in my_research cannot crowd
        // out the HighLight experiments or the machine-learning notes.
        var totalChunks = docs.reduce(0) { $0 + $1.chunks.count }
        if totalChunks > maxChunks {
            let quotas: [String: Int] = ["my_research": 2600, "machine_learning": 500, "highlight": 2800]
            docs.sort { a, b in
                if a.candidate.priority != b.candidate.priority { return a.candidate.priority > b.candidate.priority }
                return a.candidate.displayPath.localizedStandardCompare(b.candidate.displayPath) == .orderedAscending
            }
            var kept: [RawDocument] = []
            var keptPaths = Set<String>()
            var usedByRoot: [String: Int] = [:]
            for doc in docs {
                let rootID = doc.candidate.rootID
                let quota = quotas[rootID] ?? 900
                let used = usedByRoot[rootID] ?? 0
                guard used + doc.chunks.count <= quota else { continue }
                kept.append(doc)
                keptPaths.insert(doc.candidate.displayPath)
                usedByRoot[rootID] = used + doc.chunks.count
            }
            var running = kept.reduce(0) { $0 + $1.chunks.count }
            if running < maxChunks {
                for doc in docs where !keptPaths.contains(doc.candidate.displayPath) {
                    if running + doc.chunks.count <= maxChunks {
                        kept.append(doc)
                        keptPaths.insert(doc.candidate.displayPath)
                        running += doc.chunks.count
                    }
                    if running >= maxChunks { break }
                }
            }
            let dropped = docs.count - kept.count
            docs = kept
            totalChunks = running
            skipped["chunk_cap_dropped_docs", default: 0] += dropped
            Log.warn("knowledge: quotas applied; kept \(kept.count) docs / \(running) chunks; dropped \(dropped) docs")
        }
        guard totalChunks > 0 else { throw KnowledgeError.noDocuments }

        guard let embedder = KnowledgeTextEmbedder() else {
            throw KnowledgeError.embedderUnavailable
        }
        Log.info("knowledge embedding begins: \(totalChunks) chunks, dims \(embedder.zhDimension)+\(embedder.enDimension)")

        // Phase 2 — embed every chunk with both language models.
        var chunks: [KnowledgeChunk] = []
        chunks.reserveCapacity(totalChunks)
        var vectors: [Float] = []
        vectors.reserveCapacity(totalChunks * embedder.stride)
        var processedChunks = 0
        var totalChars = 0
        let embeddingStart = Date()
        var nextID = 0
        for doc in docs {
            autoreleasepool {
                let c = doc.candidate
                for selectedChunk in doc.chunks {
                    let ordinal = selectedChunk.ordinal
                    let piece = selectedChunk.text
                    let embeddingText = c.title + "\n" + piece
                    let vector = embedder.embedForIndex(embeddingText)
                    let padded: [Float]
                    if vector.count == embedder.stride {
                        padded = vector
                    } else {
                        padded = vector + [Float](repeating: 0, count: max(0, embedder.stride - vector.count))
                    }
                    vectors.append(contentsOf: padded.prefix(embedder.stride))
                    chunks.append(KnowledgeChunk(
                        id: nextID,
                        root: c.root,
                        relPath: c.displayPath,
                        title: c.title,
                        kind: c.kind,
                        ordinal: ordinal,
                        text: piece,
                        priority: c.priority
                    ))
                    nextID += 1
                    processedChunks += 1
                    totalChars += piece.count
                }
            }
            let fraction = 0.17 + 0.80 * Double(processedChunks) / Double(max(1, totalChunks))
            progress(KnowledgeBuildProgress(
                phase: "embedding",
                fraction: fraction,
                detail: "嵌入片段 \(processedChunks)/\(totalChunks) · \(shortPath(doc.candidate.displayPath))"
            ))
            if processedChunks % 120 < doc.chunks.count || processedChunks == totalChunks {
                Log.info("knowledge embed progress: \(processedChunks)/\(totalChunks) chunks (\(String(format: "%.0f", Date().timeIntervalSince(embeddingStart)))s)")
            }
        }
        Log.info("knowledge embedding finished in \(String(format: "%.1f", Date().timeIntervalSince(embeddingStart)))s")

        let manifest = KnowledgeManifest(
            builtAt: ISO8601DateFormatter().string(from: Date()),
            roots: roots,
            documentCount: docs.count,
            chunkCount: chunks.count,
            zhDimension: embedder.zhDimension,
            enDimension: embedder.enDimension,
            zhModel: embedder.zhModelIdentifier,
            enModel: embedder.enModelIdentifier,
            totalChars: totalChars,
            elapsedSeconds: Date().timeIntervalSince(start),
            skipped: skipped,
            chunkMaxChars: chunkMaxChars,
            notes: "本地索引：文本仅保存在本机；对话时只会把检索到的片段发送给 DeepSeek。"
        )

        try writeIndex(manifest: manifest, chunks: chunks, vectors: vectors, destination: destination)
        progress(KnowledgeBuildProgress(phase: "done", fraction: 1.0, detail: "索引已更新：\(chunks.count) 个片段"))
        Log.info("knowledge index written: docs=\(docs.count) chunks=\(chunks.count) chars=\(totalChars) elapsed=\(String(format: "%.1f", manifest.elapsedSeconds))s dir=\(destination.path)")
        return manifest
    }

    private static func writeIndex(manifest: KnowledgeManifest, chunks: [KnowledgeChunk], vectors: [Float], destination: URL) throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent("Knowledge.staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            try encoder.encode(manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
            try encoder.encode(chunks).write(to: staging.appendingPathComponent("chunks.json"), options: .atomic)
            let vectorData = vectors.withUnsafeBufferPointer { buffer in
                Data(buffer: buffer)
            }
            try vectorData.write(to: staging.appendingPathComponent("vectors.f32"), options: .atomic)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: staging, to: destination)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    // MARK: Candidate selection

    private static func collectCandidates(roots: [KnowledgeRoot], progress: @escaping (KnowledgeBuildProgress) -> Void) -> [Candidate] {
        let fm = FileManager.default
        var candidates: [Candidate] = []
        var seenFingerprints = Set<String>()
        for (rootIndex, root) in roots.enumerated() {
            let rootURL = URL(fileURLWithPath: root.path, isDirectory: true)
            guard fm.fileExists(atPath: root.path) else {
                Log.warn("knowledge root missing: \(root.path)")
                continue
            }
            progress(KnowledgeBuildProgress(
                phase: "scanning",
                fraction: 0.01 * Double(rootIndex) / Double(max(1, roots.count)),
                detail: "扫描 \(root.name)…"
            ))
            let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
            guard let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), let isDir = values.isDirectory else { continue }
                let full = url.path
                let relative: String
                if full.hasPrefix(rootPrefix) {
                    relative = String(full.dropFirst(rootPrefix.count))
                } else {
                    continue
                }
                let lowerRel = relative.lowercased()
                if isDir {
                    if shouldPruneDirectory(lowerRel: lowerRel, root: root) {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let size = values.fileSize ?? 0
                guard let candidate = classify(url: url, root: root, relativePath: relative, size: size) else { continue }
                if ["pdf", "doc", "docx", "doc"].contains(candidate.ext) || candidate.kind == "doc" || candidate.kind == "pdf" {
                    let fingerprint = "\(url.lastPathComponent.lowercased())|\(size)"
                    if !seenFingerprints.insert(fingerprint).inserted { continue }
                }
                candidates.append(candidate)
            }
        }
        candidates.sort { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            return a.displayPath.localizedStandardCompare(b.displayPath) == .orderedAscending
        }
        return candidates
    }

    private static func shouldPruneDirectory(lowerRel: String, root: KnowledgeRoot) -> Bool {
        if lowerRel.contains("/.parser") || lowerRel.hasPrefix(".parser") { return true }
        if lowerRel.contains("/checkpoints") || lowerRel.hasSuffix("/checkpoints") { return true }
        if lowerRel.contains("/node_modules") || lowerRel.contains("__pycache__") || lowerRel.contains("/.git") { return true }
        if lowerRel.contains("/宣传册") { return true }
        if lowerRel.contains("/data/processed") || lowerRel.hasSuffix("/labels") || lowerRel.contains("/labels/") { return true }
        if lowerRel.hasSuffix("/lists") || lowerRel.contains("/lists/") { return false } // list files are txt and filtered later
        if root.id == "highlight" {
            if lowerRel == "my_research" || lowerRel.hasPrefix("my_research/") { return true }
            if lowerRel.hasPrefix("cv/") && (lowerRel.contains("/data") || lowerRel.contains("/transfer")) { return true }
            if lowerRel.hasPrefix("my_research") { return true }
        }
        return false
    }

    private static func classify(url: URL, root: KnowledgeRoot, relativePath: String, size: Int) -> Candidate? {
        let name = url.lastPathComponent
        if name.hasPrefix(".") || name.hasPrefix("~$") { return nil }
        let lowerRel = relativePath.lowercased()
        let lowerName = name.lowercased()
        let ext = url.pathExtension.lowercased()
        var kind: String
        var maxChars: Int
        switch ext {
        case "md", "markdown":
            guard size >= 80, size <= 1_500_000 else { return nil }
            if lowerName.hasPrefix("api-") || lowerName.hasPrefix("api_") || lowerRel.contains("/api-") { return nil }
            if lowerName.contains("recaptcha") || lowerName.hasPrefix("checking your browser") { return nil }
            kind = "md"; maxChars = 130_000
        case "txt":
            guard size >= 20, size <= 200_000 else { return nil }
            if lowerRel.contains("/data/processed/") || lowerRel.contains("/labels/") { return nil }
            kind = "txt"; maxChars = 50_000
        case "py":
            guard size <= 250_000 else { return nil }
            kind = "py"; maxChars = 80_000
        case "json":
            guard size <= 120_000 else { return nil }
            if lowerRel.contains("/data/") || lowerRel.contains("/samples/") || lowerRel.contains("/web/") || lowerRel.contains("eurasia_samplesdata") { return nil }
            kind = "json"; maxChars = 15_000
        case "csv":
            guard size <= 250_000 else { return nil }
            if lowerRel.contains("/data/") || lowerRel.contains("/raw/") || lowerRel.contains("/shp/") || lowerRel.contains("/processed/") || lowerRel.contains("/tiles/") || lowerRel.contains("samplesdata") { return nil }
            kind = "csv"; maxChars = 15_000
        case "ipynb":
            guard size <= 600_000 else { return nil }
            kind = "ipynb"; maxChars = 80_000
        case "html", "htm":
            guard size <= 500_000 else { return nil }
            if lowerName.hasPrefix("api-") || lowerName.hasPrefix("api_") || lowerRel.contains("/api-") { return nil }
            kind = "html"; maxChars = 60_000
        case "bib":
            guard size <= 800_000 else { return nil }
            kind = "bib"; maxChars = 20_000
        case "tex":
            guard size <= 300_000 else { return nil }
            kind = "txt"; maxChars = 80_000
        case "pdf":
            guard size >= 5_000, size <= 45_000_000 else { return nil }
            if lowerRel.contains("/宣传册/") || lowerRel.contains("/transfer/") { return nil }
            kind = "pdf"; maxChars = 45_000
        case "docx", "doc", "rtf", "odt":
            guard size >= 500, size <= 45_000_000 else { return nil }
            if lowerRel.contains("/宣传册/") { return nil }
            kind = "doc"; maxChars = 100_000
        default:
            return nil
        }
        if root.id == "highlight" && (lowerRel == "my_research" || lowerRel.hasPrefix("my_research/")) { return nil }
        var priority = root.priority
        if root.id == "my_research" {
            if !relativePath.contains("/") { priority = 1.45 }
            else if relativePath.hasPrefix("bohr/") { priority = 1.32 }
            else if relativePath.hasPrefix("pdf_downloads/") { priority = 1.22 }
            else if relativePath.hasPrefix("参考文献/") { priority = 1.12 }
            else if relativePath.hasPrefix("web/") { priority = 1.05 }
            else { priority = 1.20 }
        } else if root.id == "machine_learning" {
            priority = relativePath.contains("/") ? 1.16 : 1.22
        } else if root.id == "highlight" {
            let first = relativePath.split(separator: "/").first.map(String.init) ?? ""
            switch first {
            case "dnnGrassland", "欧亚大陆草地报告", "欧亚生态分区训练": priority = 1.06
            case "CV": priority = 0.92
            default: priority = 0.98
            }
        }
        let displayPath = root.id == "highlight" ? "HighLight/\(relativePath)" : "\(root.name)/\(relativePath)"
        return Candidate(
            url: url,
            rootID: root.id,
            root: root.name,
            relativePath: relativePath,
            displayPath: displayPath,
            title: url.deletingPathExtension().lastPathComponent,
            ext: ext,
            kind: kind,
            maxChars: maxChars,
            priority: priority,
            size: size
        )
    }

    private static func shortPath(_ path: String) -> String {
        let parts = path.split(separator: "/")
        if parts.count <= 3 { return path }
        return String(parts.suffix(2).joined(separator: "/"))
    }

    /// Per-document chunk caps keep one huge book, web scrape, or repeated
    /// white-paper draft from monopolising the index. Long documents are
    /// sampled evenly from start to end so results and conclusions survive.
    private static func chunkCap(for candidate: Candidate) -> Int {
        let rel = candidate.relativePath.lowercased()
        if candidate.rootID == "my_research" {
            if !candidate.relativePath.contains("/") { return 70 }
            if rel.hasPrefix("bohr/") { return 48 }
            if rel.hasPrefix("pdf_downloads/") { return 28 }
            if rel.hasPrefix("参考文献/") { return 20 }
            if rel.hasPrefix("web/") { return 10 }
            return 36
        }
        if candidate.rootID == "machine_learning" { return 40 }
        if candidate.rootID == "highlight" {
            if rel.hasPrefix("欧亚大陆草地报告/whitebook/") { return 22 }
            if rel.hasPrefix("欧亚生态分区训练/web/") { return 10 }
            if rel.hasPrefix("dnngrassland/") {
                if candidate.kind == "pdf" { return 22 }
                if rel.contains("补缺方法说明") { return 60 }
                if candidate.kind == "md" && rel.split(separator: "/").count == 2 { return 48 }
                if candidate.kind == "md" { return 40 }
                return 36
            }
            if rel.hasPrefix("欧亚大陆草地报告/参考文献/") { return 18 }
            if candidate.kind == "pdf" { return 28 }
            return 36
        }
        return 36
    }

    private static func selectChunks(from pieces: [String], cap: Int) -> [RawChunk] {
        guard !pieces.isEmpty else { return [] }
        let limit = max(1, cap)
        if pieces.count <= limit {
            return pieces.enumerated().map { RawChunk(ordinal: $0.offset, text: $0.element) }
        }
        var result: [RawChunk] = []
        var seen = Set<Int>()
        let step = Double(pieces.count) / Double(limit)
        for k in 0..<limit {
            let index = min(pieces.count - 1, Int(Double(k) * step))
            if seen.insert(index).inserted {
                result.append(RawChunk(ordinal: index, text: pieces[index]))
            }
        }
        return result
    }

    /// Figure-only PDF pages ("● ● ● ●" axis ticks), tables of dots and boilerplate
    /// produce degenerate semantic vectors. Drop chunks with too little language.
    private static func isUsefulChunk(_ text: String) -> Bool {
        var alphabetic = 0
        var meaningful = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic {
                alphabetic += 1
                let v = scalar.value
                if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
                    || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                    meaningful += 1
                }
            }
        }
        guard meaningful >= 18 else { return false }
        return Double(meaningful) / Double(max(1, text.count)) >= 0.22
    }
}

private extension KnowledgeExtractor {
    static func isPDF(_ kind: String) -> Bool { kind == "pdf" }
}

// MARK: - Runtime retrieval

struct KnowledgeHit {
    var chunk: KnowledgeChunk
    var score: Float
    var semantic: Float
    var lexical: Float

    var sourceName: String { URL(fileURLWithPath: chunk.relPath).lastPathComponent }
    var shortSource: String {
        let parts = chunk.relPath.split(separator: "/")
        if parts.count <= 2 { return chunk.relPath }
        return parts.suffix(2).joined(separator: "/")
    }
    var snippet: String { String(chunk.text.prefix(260)) }
}

final class KnowledgeBase: ObservableObject {
    static let shared = KnowledgeBase()

    @Published private(set) var manifest: KnowledgeManifest?
    @Published private(set) var isLoaded = false
    @Published private(set) var loadError: String?
    @Published private(set) var isBuilding = false
    @Published private(set) var buildProgress: KnowledgeBuildProgress?
    @Published private(set) var lastBuildError: String?
    @Published private(set) var lastSearchTiming: Double = 0

    private var chunks: [KnowledgeChunk] = []
    private var vectors: [Float] = []
    private var meanZh: [Float] = []
    private var meanEn: [Float] = []
    private var zhDim = 0
    private var enDim = 0
    private var stride = 0
    private var lexTexts: [String] = []
    private var embedder: KnowledgeTextEmbedder?
    private let embedderLock = NSLock()
    private let stateLock = NSLock()
    private(set) var indexDirectory: URL?
    private var buildTask: Task<Void, Never>?

    private init() {}

    // MARK: Index loading

    /// Loads the index synchronously. Called once at app launch (the index is a
    /// few MB of JSON plus a vector blob) and after rebuilding.
    func loadIndex() {
        stateLock.lock()
        defer { stateLock.unlock() }
        let fm = FileManager.default
        var directory: URL?
        let support = AppPaths.knowledgeDirectory
        let seed = Self.seedDirectory()

        if fm.fileExists(atPath: support.appendingPathComponent("manifest.json").path) {
            directory = support
        } else if let seed, fm.fileExists(atPath: seed.appendingPathComponent("manifest.json").path) {
            // Seed the writable Application Support copy on first launch.
            do {
                try fm.createDirectory(at: support, withIntermediateDirectories: true)
                for name in ["manifest.json", "chunks.json", "vectors.f32"] {
                    let src = seed.appendingPathComponent(name)
                    let dst = support.appendingPathComponent(name)
                    if fm.fileExists(atPath: src.path) {
                        if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
                        try fm.copyItem(at: src, to: dst)
                    }
                }
                directory = support
                Log.info("knowledge seed copied to \(support.path)")
            } catch {
                Log.warn("knowledge seed copy failed (\(error.localizedDescription)); using bundle seed read-only")
                directory = seed
            }
        }

        guard let directory else {
            manifest = nil
            chunks = []
            vectors = []
            lexTexts = []
            isLoaded = false
            loadError = "尚未构建本地知识库。"
            indexDirectory = nil
            return
        }

        do {
            let decoder = JSONDecoder()
            let manifestData = try Data(contentsOf: directory.appendingPathComponent("manifest.json"), options: .mappedIfSafe)
            let newManifest = try decoder.decode(KnowledgeManifest.self, from: manifestData)
            let chunksData = try Data(contentsOf: directory.appendingPathComponent("chunks.json"), options: .mappedIfSafe)
            let newChunks = try decoder.decode([KnowledgeChunk].self, from: chunksData)
            let vectorData = try Data(contentsOf: directory.appendingPathComponent("vectors.f32"), options: .mappedIfSafe)
            let vectorStride = newManifest.vectorStride
            let expected = newChunks.count * vectorStride * MemoryLayout<Float>.size
            guard vectorData.count == expected, expected > 0 else {
                throw KnowledgeError.unreadable("向量文件大小不匹配（期望 \(expected) 字节，实际 \(vectorData.count) 字节）。")
            }
            var newVectors: [Float] = vectorData.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: Float.self))
            }
            guard newChunks.count == newManifest.chunkCount else {
                throw KnowledgeError.unreadable("片段数量与索引清单不一致。")
            }
            let means = Self.centerVectors(&newVectors, count: newChunks.count, zhDim: newManifest.zhDimension, enDim: newManifest.enDimension)
            manifest = newManifest
            chunks = newChunks
            vectors = newVectors
            meanZh = means.zh
            meanEn = means.en
            zhDim = newManifest.zhDimension
            enDim = newManifest.enDimension
            self.stride = vectorStride
            lexTexts = newChunks.map { ($0.title + " " + $0.text).lowercased() }
            indexDirectory = directory
            isLoaded = true
            loadError = nil
            Log.info("knowledge index loaded: \(newChunks.count) chunks, docs \(newManifest.documentCount), stride \(stride), dir=\(directory.path)")
        } catch {
            manifest = nil
            chunks = []
            vectors = []
            meanZh = []
            meanEn = []
            lexTexts = []
            isLoaded = false
            loadError = "读取本地知识库失败：\(error.localizedDescription)"
            indexDirectory = nil
            Log.error("knowledge index load failed: \(error.localizedDescription)")
        }
    }

    private static func seedDirectory() -> URL? {
        if let env = ProcessInfo.processInfo.environment["AETHER_KNOWLEDGE_SEED_DIR"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path) { return url }
        }
        if let url = Bundle.main.url(forResource: "KnowledgeSeed", withExtension: nil) {
            return url
        }
        let fallback = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/KnowledgeSeed", isDirectory: true)
        if FileManager.default.fileExists(atPath: fallback.appendingPathComponent("manifest.json").path) { return fallback }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/KnowledgeSeed", isDirectory: true)
        if FileManager.default.fileExists(atPath: cwd.appendingPathComponent("manifest.json").path) { return cwd }
        return nil
    }

    // MARK: Embedding

    func warmUpEmbeddings() {
        let existing: Bool = {
            embedderLock.lock()
            defer { embedderLock.unlock() }
            return embedder != nil
        }()
        guard !existing else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let created = KnowledgeTextEmbedder()
            guard let self else { return }
            self.embedderLock.lock()
            if self.embedder == nil { self.embedder = created }
            self.embedderLock.unlock()
            if created == nil { Log.warn("knowledge: query embedder unavailable; falling back to lexical retrieval") }
        }
    }

    private func embedQuery(_ query: String, chineseOnly: Bool) -> [Float]? {
        embedderLock.lock()
        defer { embedderLock.unlock() }
        if embedder == nil { embedder = KnowledgeTextEmbedder() }
        guard let embedder else { return nil }
        let vector = embedder.embedQuery(query, chineseOnly: chineseOnly)
        return vector.count == embedder.stride ? vector : nil
    }

    /// Contextual token embeddings are anisotropic (every pair looks similar).
    /// We subtract the corpus mean from each active half and renormalise; this
    /// turns the raw dot product into a much more discriminative centred cosine.
    private static func centerVectors(_ vectors: inout [Float], count: Int, zhDim: Int, enDim: Int) -> (zh: [Float], en: [Float]) {
        let stride = zhDim + enDim
        var mz = [Float](repeating: 0, count: zhDim)
        var me = [Float](repeating: 0, count: enDim)
        var nz: Float = 0
        var ne: Float = 0
        if count > 0 {
            for i in 0..<count {
                let base = i * stride
                var sz: Float = 0
                for j in 0..<zhDim { sz += vectors[base + j] * vectors[base + j] }
                if sz > 1e-8 {
                    nz += 1
                    for j in 0..<zhDim { mz[j] += vectors[base + j] }
                }
                var se: Float = 0
                for j in 0..<enDim {
                    let v = vectors[base + zhDim + j]
                    se += v * v
                }
                if se > 1e-8 {
                    ne += 1
                    for j in 0..<enDim { me[j] += vectors[base + zhDim + j] }
                }
            }
            if nz > 0 { for j in 0..<zhDim { mz[j] /= nz } }
            if ne > 0 { for j in 0..<enDim { me[j] /= ne } }
            for i in 0..<count {
                let base = i * stride
                var sz: Float = 0
                for j in 0..<zhDim { sz += vectors[base + j] * vectors[base + j] }
                if sz > 1e-8 {
                    var norm: Float = 0
                    for j in 0..<zhDim {
                        let v = vectors[base + j] - mz[j]
                        vectors[base + j] = v
                        norm += v * v
                    }
                    if norm > 1e-12 {
                        let inv = 1.0 / sqrt(norm)
                        for j in 0..<zhDim { vectors[base + j] *= inv }
                    }
                }
                var se: Float = 0
                for j in 0..<enDim {
                    let v = vectors[base + zhDim + j]
                    se += v * v
                }
                if se > 1e-8 {
                    var norm: Float = 0
                    for j in 0..<enDim {
                        let v = vectors[base + zhDim + j] - me[j]
                        vectors[base + zhDim + j] = v
                        norm += v * v
                    }
                    if norm > 1e-12 {
                        let inv = 1.0 / sqrt(norm)
                        for j in 0..<enDim { vectors[base + zhDim + j] *= inv }
                    }
                }
            }
        }
        return (mz, me)
    }

    private static func centerQueryVector(_ raw: [Float], zhDim: Int, enDim: Int, meanZh: [Float], meanEn: [Float]) -> [Float]? {
        guard raw.count == zhDim + enDim, meanZh.count == zhDim, meanEn.count == enDim else { return nil }
        var q = raw
        var sz: Float = 0
        for j in 0..<zhDim { sz += q[j] * q[j] }
        if sz > 1e-8 {
            var norm: Float = 0
            for j in 0..<zhDim {
                let v = q[j] - meanZh[j]
                q[j] = v
                norm += v * v
            }
            if norm > 1e-12 {
                let inv = 1.0 / sqrt(norm)
                for j in 0..<zhDim { q[j] *= inv }
            }
        } else {
            for j in 0..<zhDim { q[j] = 0 }
        }
        var se: Float = 0
        for j in 0..<enDim {
            let v = q[zhDim + j]
            se += v * v
        }
        if se > 1e-8 {
            var norm: Float = 0
            for j in 0..<enDim {
                let v = q[zhDim + j] - meanEn[j]
                q[zhDim + j] = v
                norm += v * v
            }
            if norm > 1e-12 {
                let inv = 1.0 / sqrt(norm)
                for j in 0..<enDim { q[zhDim + j] *= inv }
            }
        } else {
            for j in 0..<enDim { q[zhDim + j] = 0 }
        }
        return q
    }

    // MARK: Search

    func search(query: String, topK: Int = 5, recordTiming: Bool = true) -> [KnowledgeHit] {
        let started = Date()
        stateLock.lock()
        let localManifest = manifest
        let localChunks = chunks
        let localLex = lexTexts
        let localMeanZh = meanZh
        let localMeanEn = meanEn
        stateLock.unlock()
        guard let localManifest, !localChunks.isEmpty else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        let zhDim = localManifest.zhDimension
        let enDim = localManifest.enDimension
        let stride = localManifest.vectorStride
        // Match the query language to the embedding space. Feeding a Chinese
        // question through the English model produces unreliable, overly broad
        // similarities (especially against degenerate chunks), so we score in
        // the model that matches the question's script. English terms inside a
        // Chinese question are still handled by keyword matching and by the
        // multilingual Chinese model.
        let cjkInQuery = q.unicodeScalars.reduce(0) { count, scalar in
            let v = scalar.value
            let isCJK = (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
            return count + (isCJK ? 1 : 0)
        }
        let useChineseSemantics = cjkInQuery > 0
        let rawQuery = embedQuery(String(q.prefix(420)), chineseOnly: useChineseSemantics)
        let queryVector = rawQuery.flatMap { Self.centerQueryVector($0, zhDim: zhDim, enDim: enDim, meanZh: localMeanZh, meanEn: localMeanEn) }
        let terms = Self.lexicalTerms(q)
        var scored: [(Int, Float, Float, Float)] = []
        scored.reserveCapacity(localChunks.count)

        stateLock.lock()
        let localVectors = vectors
        stateLock.unlock()

        localVectors.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            queryVector?.withUnsafeBufferPointer { qbuf in
                guard let qbase = qbuf.baseAddress, qbuf.count == stride else { return }
                for i in 0..<localChunks.count {
                    let chunkBase = base + i * stride
                    var semZh: Float = 0
                    var semEn: Float = 0
                    vDSP_dotpr(qbase, 1, chunkBase, 1, &semZh, vDSP_Length(zhDim))
                    vDSP_dotpr(qbase + zhDim, 1, chunkBase + zhDim, 1, &semEn, vDSP_Length(enDim))
                    let semantic = useChineseSemantics ? semZh : semEn
                    let lex = Self.lexicalScore(terms: terms, text: localLex[i])
                    let score = semantic + 0.42 * lex + 0.02 * (localChunks[i].priority - 1.0)
                    scored.append((i, semantic, lex, score))
                }
            }
            if queryVector == nil {
                for i in 0..<localChunks.count {
                    let lex = Self.lexicalScore(terms: terms, text: localLex[i])
                    let score = 0.42 * lex + 0.02 * (localChunks[i].priority - 1.0)
                    scored.append((i, 0, lex, score))
                }
            }
        }
        scored.sort { $0.3 > $1.3 }

        // Keep the best passages but limit to two chunks per file for diversity.
        var hits: [KnowledgeHit] = []
        var perSource: [String: Int] = [:]
        for item in scored {
            let chunk = localChunks[item.0]
            let semantic = item.1
            let lexical = item.2
            let qualifies = semantic >= 0.20 || lexical >= 0.30
            guard qualifies else { continue }
            let source = chunk.relPath
            if (perSource[source] ?? 0) >= 2 { continue }
            perSource[source, default: 0] += 1
            hits.append(KnowledgeHit(chunk: chunk, score: item.3, semantic: semantic, lexical: lexical))
            if hits.count >= max(1, topK) { break }
        }
        if recordTiming {
            lastSearchTiming = Date().timeIntervalSince(started)
        }
        return hits
    }

    func searchDetailed(query: String, topK: Int = 5) -> [KnowledgeHit] {
        search(query: query, topK: topK)
    }

    /// Runs one throw-away retrieval in the background so the first real
    /// question does not pay the CoreML model's first-inference cost.
    func warmUpSearch() {
        guard isLoaded else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let started = Date()
            _ = self.search(query: "欧亚大陆草地群系制图 空间分块交叉验证", topK: 1, recordTiming: false)
            _ = self.search(query: "spatial cross validation for vegetation mapping", topK: 1, recordTiming: false)
            Log.info("knowledge retrieval warm-up in \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
        }
    }

    // MARK: Lexical helpers

    private static let asciiStopWords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "are", "was", "were", "have", "has", "had",
        "not", "but", "you", "your", "can", "could", "please", "about", "what", "how", "which", "who",
        "into", "using", "used", "use", "its", "their", "there", "then", "than", "will", "would", "should",
        "our", "out", "all", "any", "may", "might", "does", "did", "doing", "been", "being", "also"
    ]

    private static let cjkStopBigrams: Set<String> = [
        "什么", "怎么", "怎样", "如何", "哪些", "哪个", "帮我", "一下", "我的", "我们", "你可", "可以",
        "这个", "那个", "这些", "那些", "现在", "目前", "请你", "告诉", "介绍", "总结", "根据", "以及",
        "关于", "需要", "应该", "是否", "有没", "没有", "一个", "一些", "的是", "你能", "不能", "能否",
        "请帮", "看看", "找找", "查查", "说说", "讲讲", "我想", "想要", "知道", "觉得", "然后", "如果",
        "因为", "所以", "但是", "还是", "或者", "已经", "正在", "进行", "相关", "方面", "问题", "内容"
    ]

    private static func lexicalTerms(_ query: String) -> [(String, Float)] {
        let lower = query.lowercased()
        var seen = Set<String>()
        var terms: [(String, Float)] = []
        let ns = lower as NSString
        let asciiRegex = try? NSRegularExpression(pattern: "[a-z0-9][a-z0-9_\\-\\.]{1,}", options: [])
        asciiRegex?.enumerateMatches(in: lower, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            let term = ns.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
            guard term.count >= 2, !asciiStopWords.contains(term), seen.insert(term).inserted else { return }
            let weight: Float = term.rangeOfCharacter(from: .decimalDigits) != nil ? 1.6 : 1.4
            terms.append((term, weight))
        }
        let cjkRegex = try? NSRegularExpression(pattern: "[\u{4E00}-\u{9FFF}]{2,}", options: [])
        cjkRegex?.enumerateMatches(in: lower, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            let run = ns.substring(with: match.range)
            let chars = Array(run)
            if chars.count <= 8, seen.insert(run).inserted {
                terms.append((run, 0.85))
            }
            if chars.count >= 2 {
                for i in 0..<(chars.count - 1) {
                    let bigram = String(chars[i...i + 1])
                    guard !cjkStopBigrams.contains(bigram), seen.insert(bigram).inserted else { continue }
                    terms.append((bigram, 0.48))
                }
            }
        }
        return terms
    }

    private static func lexicalScore(terms: [(String, Float)], text: String) -> Float {
        guard !terms.isEmpty else { return 0 }
        var raw: Float = 0
        for (term, weight) in terms where text.contains(term) {
            raw += weight
        }
        return min(2.0, raw / 2.4)
    }

    // MARK: Rebuild

    func rebuildInBackground() {
        guard !isBuilding else { return }
        isBuilding = true
        lastBuildError = nil
        buildProgress = KnowledgeBuildProgress(phase: "scanning", fraction: 0, detail: "准备扫描工作区…")
        Log.info("knowledge rebuild requested")
        buildTask = Task.detached(priority: .utility) { [weak self] in
            do {
                let manifest = try KnowledgeIndexBuilder.build(
                    roots: KnowledgeRoots.defaults(),
                    destination: AppPaths.knowledgeDirectory,
                    progress: { progress in
                        DispatchQueue.main.async { self?.buildProgress = progress }
                    }
                )
                await MainActor.run {
                    self?.buildProgress = nil
                    self?.isBuilding = false
                    self?.loadIndex()
                    Log.info("knowledge rebuild finished: docs=\(manifest.documentCount) chunks=\(manifest.chunkCount)")
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await MainActor.run {
                    self?.isBuilding = false
                    self?.buildProgress = nil
                    self?.lastBuildError = "重建知识库失败：\(message)"
                    Log.error("knowledge rebuild failed: \(message)")
                }
            }
        }
    }
}
