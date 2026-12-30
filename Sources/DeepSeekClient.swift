import Foundation

enum DeepSeekError: LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case insufficientBalance
    case rateLimited
    case server(String)
    case network(String)
    case badResponse
    case emptyReply
    case unknownModel(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "还没有配置 DeepSeek API Key。点击圆球打开面板，再到“设置 → 助手”填入 Key。"
        case .invalidKey:
            return "DeepSeek API Key 无效或已过期，请在“设置 → 助手”更新。"
        case .insufficientBalance:
            return "DeepSeek 账户余额不足，请到 platform.deepseek.com 充值后再试。"
        case .rateLimited:
            return "请求有点频繁，DeepSeek 让我缓一缓，请稍后再试。"
        case .server(let message):
            return message
        case .network(let message):
            return message
        case .badResponse:
            return "DeepSeek 返回了无法解析的响应，请稍后再试。"
        case .emptyReply:
            return "DeepSeek 这次没有返回内容，请再试一次。"
        case .unknownModel(let model):
            return "当前 API Key 无法使用模型 \(model)，请在“设置 → 助手”切换模型。"
        case .cancelled:
            return "已取消"
        }
    }
}

enum DeepSeekStreamResult {
    case finished(hadContent: Bool)
    case cancelled
    case failed(DeepSeekError)
}

final class DeepSeekClient {
    static let shared = DeepSeekClient()

    private let session: URLSession
    private let baseURL: URL

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = ["Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8"]
        session = URLSession(configuration: config)
        if let override = ProcessInfo.processInfo.environment["AETHER_DEEPSEEK_BASE_URL"],
           let url = URL(string: override) {
            baseURL = url
        } else {
            baseURL = URL(string: "https://api.deepseek.com")!
        }
    }

    private func request(path: String, apiKey: String, method: String = "POST", body: [String: Any]? = nil) throws -> URLRequest {
        let key = KeychainStore.sanitize(apiKey)
        guard !key.isEmpty else { throw DeepSeekError.missingKey }
        guard let url = URL(string: baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path) else {
            throw DeepSeekError.badResponse
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("FRIDAY/1.1 (macOS)", forHTTPHeaderField: "User-Agent")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        }
        return req
    }

    // MARK: Models

    func listModels(apiKey: String) async throws -> [String] {
        let req = try request(path: "/models", apiKey: apiKey, method: "GET")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw DeepSeekError.badResponse }
            guard http.statusCode == 200 else { throw Self.mapHTTPError(status: http.statusCode, body: data) }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["data"] as? [[String: Any]] else { throw DeepSeekError.badResponse }
            return list.compactMap { $0["id"] as? String }
        } catch let error as DeepSeekError {
            throw error
        } catch let error as URLError {
            throw Self.mapURLError(error)
        } catch {
            throw DeepSeekError.network("连接 DeepSeek 失败：\(error.localizedDescription)")
        }
    }

    // MARK: Streaming chat

    @discardableResult
    func streamChat(
        apiKey: String,
        model: String,
        messages: [ChatMessage],
        maxTokens: Int,
        onDelta: @escaping (String) -> Void,
        onReasoning: @escaping (String) -> Void = { _ in },
        onDone: @escaping (DeepSeekStreamResult) -> Void
    ) -> Task<Void, Never> {
        let body: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "stream": true,
            "max_tokens": max(64, min(2048, maxTokens)),
            "temperature": 0.65
        ]
        var requestBody = body
        if let thinking = Self.thinkingParameter(for: model) {
            requestBody["thinking"] = thinking
        }

        return Task { [session] in
            var sawContent = false
            do {
                let req = try self.request(path: "/chat/completions", apiKey: apiKey, body: requestBody)
                let (bytes, response) = try await session.bytes(for: req)
                guard let http = response as? HTTPURLResponse else { throw DeepSeekError.badResponse }
                if http.statusCode != 200 {
                    var data = Data()
                    for try await byte in bytes {
                        data.append(byte)
                        if data.count >= 8192 { break }
                    }
                    if Task.isCancelled { throw DeepSeekError.cancelled }
                    throw Self.mapHTTPError(status: http.statusCode, body: data)
                }

                for try await line in bytes.lines {
                    if Task.isCancelled { throw DeepSeekError.cancelled }
                    guard line.hasPrefix("data:") else { continue }
                    let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if payload.isEmpty { continue }
                    if payload == "[DONE]" { break }
                    guard let data = payload.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let choices = obj["choices"] as? [[String: Any]],
                          let delta = choices.first?["delta"] as? [String: Any] else { continue }

                    if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                        await MainActor.run { onReasoning(reasoning) }
                    }
                    if let content = delta["content"] as? String, !content.isEmpty {
                        sawContent = true
                        await MainActor.run { onDelta(content) }
                    }
                }

                if Task.isCancelled { throw DeepSeekError.cancelled }
                let hadContent = sawContent
                await MainActor.run { onDone(.finished(hadContent: hadContent)) }
            } catch is CancellationError {
                await MainActor.run { onDone(.cancelled) }
            } catch let error as DeepSeekError {
                if error == .cancelled {
                    await MainActor.run { onDone(.cancelled) }
                } else {
                    await MainActor.run { onDone(.failed(error)) }
                }
            } catch let error as URLError {
                if error.code == .cancelled {
                    await MainActor.run { onDone(.cancelled) }
                } else {
                    let mapped = Self.mapURLError(error)
                    await MainActor.run { onDone(.failed(mapped)) }
                }
            } catch {
                let mapped = DeepSeekError.network("连接 DeepSeek 时出错：\(error.localizedDescription)")
                await MainActor.run { onDone(.failed(mapped)) }
            }
        }
    }

    // MARK: One-shot completion (export summarisation)

    func complete(
        apiKey: String,
        model: String,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int = 900
    ) async throws -> String {
        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ],
            "stream": false,
            "max_tokens": maxTokens,
            "temperature": 0.4
        ]
        var requestBody = body
        if let thinking = Self.thinkingParameter(for: model) {
            requestBody["thinking"] = thinking
        }
        let req = try request(path: "/chat/completions", apiKey: apiKey, body: requestBody)
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw DeepSeekError.badResponse }
            guard http.statusCode == 200 else { throw Self.mapHTTPError(status: http.statusCode, body: data) }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else { throw DeepSeekError.badResponse }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw DeepSeekError.emptyReply }
            return trimmed
        } catch let error as DeepSeekError {
            throw error
        } catch let error as URLError {
            throw Self.mapURLError(error)
        } catch {
            throw DeepSeekError.network("连接 DeepSeek 失败：\(error.localizedDescription)")
        }
    }

    // MARK: Error mapping

    /// Flash is tuned for low-latency voice turns, so reasoning is disabled.
    /// V4 Pro keeps a light reasoning pass for harder questions.
    private static func thinkingParameter(for model: String) -> [String: Any]? {
        if model.contains("flash") {
            return ["type": "disabled"]
        }
        if model.contains("pro") {
            return ["type": "enabled", "effort": "low"]
        }
        return nil
    }

    private static func mapURLError(_ error: URLError) -> DeepSeekError {
        switch error.code {
        case .timedOut:
            return .network("连接 DeepSeek 超时了，请检查网络后重试。")
        case .notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed, .cannotFindHost, .cannotConnectToHost:
            return .network("网络似乎不可用，请检查网络连接。")
        case .cancelled:
            return .cancelled
        default:
            return .network("连接 DeepSeek 失败：\(error.localizedDescription)")
        }
    }

    private static func mapHTTPError(status: Int, body: Data) -> DeepSeekError {
        let message = extractErrorMessage(from: body)
        switch status {
        case 401, 403:
            return .invalidKey
        case 402:
            return .insufficientBalance
        case 429:
            return .rateLimited
        case 400, 404, 422:
            if let message, message.lowercased().contains("model") {
                return .server("模型不可用：\(message)")
            }
            return .server(message.map { "DeepSeek 拒绝了请求：\($0)" } ?? "DeepSeek 拒绝了这次请求（\(status)）。")
        case 500...599:
            return .server("DeepSeek 服务暂时不可用（\(status)），请稍后再试。")
        default:
            return .server(message.map { "DeepSeek 返回错误（\(status)）：\($0)" } ?? "DeepSeek 返回错误（\(status)）。")
        }
    }

    private static func extractErrorMessage(from body: Data) -> String? {
        guard !body.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        if let err = obj["error"] as? [String: Any] {
            if let message = err["message"] as? String { return message }
            if let code = err["code"] as? String { return code }
        }
        if let message = obj["message"] as? String { return message }
        return nil
    }
}
