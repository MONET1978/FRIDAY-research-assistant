import AppKit
import Foundation
import SwiftUI

// MARK: - Orb state

enum OrbPhase: String, Codable, Equatable {
    case paused
    case listening
    case thinking
    case speaking

    var label: String {
        switch self {
        case .paused: return "已暂停"
        case .listening: return "正在聆听"
        case .thinking: return "正在思考"
        case .speaking: return "正在回应"
        }
    }

    var symbol: String {
        switch self {
        case .paused: return "pause.fill"
        case .listening: return "waveform"
        case .thinking: return "sparkles"
        case .speaking: return "speaker.wave.2.fill"
        }
    }
}

// MARK: - Colour helpers

extension NSColor {
    convenience init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        if value.count == 3 {
            value = value.map { "\($0)\($0)" }.joined()
        }
        guard value.count == 6, let rgb = UInt64(value, radix: 16) else { return nil }
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    var hexRGB: String {
        guard let c = usingColorSpace(.sRGB) else { return "#FFFFFF" }
        let r = Int(round(max(0, min(1, c.redComponent)) * 255))
        let g = Int(round(max(0, min(1, c.greenComponent)) * 255))
        let b = Int(round(max(0, min(1, c.blueComponent)) * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

extension Color {
    init(hex: String) {
        self.init(nsColor: NSColor(hex: hex) ?? .white)
    }

    func hexString() -> String {
        NSColor(self).hexRGB
    }
}

func mixHex(_ a: String, _ b: String, _ t: Double) -> String {
    guard let ca = NSColor(hex: a), let cb = NSColor(hex: b),
          let fa = ca.usingColorSpace(.sRGB), let fb = cb.usingColorSpace(.sRGB) else { return a }
    let clamped = max(0, min(1, t))
    let r = Int(round((fa.redComponent * (1 - clamped) + fb.redComponent * clamped) * 255))
    let g = Int(round((fa.greenComponent * (1 - clamped) + fb.greenComponent * clamped) * 255))
    let bl = Int(round((fa.blueComponent * (1 - clamped) + fb.blueComponent * clamped) * 255))
    return String(format: "#%02X%02X%02X", r, g, bl)
}

// MARK: - Palettes

struct Palette: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var body: String       // solid orb body colour
    var point: String      // main particle colour
    var highlight: String  // hot highlights
    var glow: String       // halo / rings

    static let friday = Palette(
        id: "friday",
        name: "FRIDAY",
        body: "#080506",
        point: "#FFC27A",
        highlight: "#FFF4E2",
        glow: "#FF5A36"
    )

    static let obsidian = Palette(
        id: "obsidian",
        name: "玄墨",
        body: "#07070A",
        point: "#B9BDC9",
        highlight: "#F4F1EA",
        glow: "#7D88B8"
    )

    static let presets: [Palette] = [
        .friday,
        .obsidian,
        Palette(id: "nebula", name: "星云", body: "#0B0616", point: "#B794FF", highlight: "#F2E6FF", glow: "#FF6AD5"),
        Palette(id: "aurora", name: "极光", body: "#03110F", point: "#5EF2C4", highlight: "#E8FFF7", glow: "#3D8BFF"),
        Palette(id: "ember", name: "熔金", body: "#120804", point: "#FFB35C", highlight: "#FFF1D6", glow: "#FF5A36"),
        Palette(id: "crimson", name: "绯红", body: "#140508", point: "#FF6B7A", highlight: "#FFE3E6", glow: "#FF2E63"),
        Palette(id: "glacier", name: "冰蓝", body: "#041018", point: "#8ED8FF", highlight: "#F0FBFF", glow: "#4C7DFF"),
        Palette(id: "moonlight", name: "月白", body: "#0B0B0D", point: "#ECE7DA", highlight: "#FFFFFF", glow: "#C9B58C")
    ]

    static var custom: Palette {
        Palette(id: "custom", name: "自定义", body: "#07070A", point: "#B9BDC9", highlight: "#F4F1EA", glow: "#7D88B8")
    }

    static func preset(id: String) -> Palette? {
        presets.first { $0.id == id }
    }

    /// When the user edits one of the custom colours, keep highlight in sync with point.
    mutating func markCustom(changed keyPath: WritableKeyPath<Palette, String>) {
        id = "custom"
        name = "自定义"
        highlight = mixHex(point, "#FFFFFF", 0.70)
    }
}

// MARK: - Response style

enum ResponseStyle: String, Codable, CaseIterable, Identifiable {
    case concise
    case balanced
    case detailed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .concise: return "简短口语"
        case .balanced: return "平衡"
        case .detailed: return "详细解释"
        }
    }

    var hint: String {
        switch self {
        case .concise: return "1–3 句，像面对面聊天"
        case .balanced: return "先给结论，再补充关键点"
        case .detailed: return "允许展开，但仍保持口语化"
        }
    }

    var promptDirective: String {
        switch self {
        case .concise:
            return "默认用 1 到 3 句口语化的话直接回应，通常不超过 80 个汉字；只有用户明确要求展开时才详细说。"
        case .balanced:
            return "先用一两句话给出结论，再补充少量关键理由或步骤；总体保持口语化，避免长篇大论和 Markdown 排版。"
        case .detailed:
            return "可以展开解释，但要用自然的口语分段表达，避免 Markdown 标题、表格和代码块；除非用户要求，否则控制在 4 到 6 句以内。"
        }
    }
}

// MARK: - Settings

/// A user-imported sherpa-onnx TTS model folder. `kind` is "vits" or "kokoro";
/// individual files inside the folder are auto-detected at runtime.
struct CustomVoiceModel: Codable, Equatable {
    var name: String = "自定义语音"
    var kind: String = "vits"
    var folderPath: String = ""
    var speakerId: Int = 0
    var language: String = "zh"
}

struct AppSettings: Codable, Equatable {
    var model: String = "deepseek-flash"
    var voiceReply: Bool = true
    var neuralVoice: Bool = true
    var chineseVoice: String = "zh-CN-XiaoxiaoNeural"
    var englishVoice: String = "en-IE-EmilyNeural"
    /// Negative values lower the neural voice pitch (cents; -100 = -1 semitone).
    var voicePitchCents: Int = -100
    /// Version of the voice defaults, used to migrate older saved settings once.
    var voiceProfileVersion: Int = 3
    var builtinVoiceID: String = "kokoro-calm-female"
    var customVoice: CustomVoiceModel? = nil
    var useCustomVoice: Bool = false
    var warmEQ: Bool = true
    var voiceRate: Double = 0.51
    var responseStyle: ResponseStyle = .concise
    var maxTokens: Int = 700
    var autoListen: Bool = true
    var recognitionLocale: String = "zh-CN"
    var onDeviceRecognition: Bool = false
    var recognitionProfileVersion: Int = 2
    var preciseASR: Bool = true
    var palette: Palette = .friday
    var useKnowledgeBase: Bool = true
    var knowledgeTopK: Int = 5
    var particleCount: Int = 1500
    var orbSize: Double = 248
    var glowStrength: Double = 1.0
    var floatingMotion: Bool = true
    var alwaysOnTop: Bool = true
    var showSubtitles: Bool = true

    init() {}

    enum CodingKeys: String, CodingKey {
        case model, voiceReply, neuralVoice, chineseVoice, englishVoice, voicePitchCents, voiceProfileVersion, builtinVoiceID, customVoice, useCustomVoice, warmEQ, voiceRate, responseStyle, maxTokens, autoListen
        case recognitionLocale, onDeviceRecognition, recognitionProfileVersion, preciseASR, palette, useKnowledgeBase, knowledgeTopK, particleCount, orbSize
        case glowStrength, floatingMotion, alwaysOnTop, showSubtitles
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        voiceReply = try c.decodeIfPresent(Bool.self, forKey: .voiceReply) ?? d.voiceReply
        neuralVoice = try c.decodeIfPresent(Bool.self, forKey: .neuralVoice) ?? d.neuralVoice
        chineseVoice = try c.decodeIfPresent(String.self, forKey: .chineseVoice) ?? d.chineseVoice
        englishVoice = try c.decodeIfPresent(String.self, forKey: .englishVoice) ?? d.englishVoice
        voicePitchCents = try c.decodeIfPresent(Int.self, forKey: .voicePitchCents) ?? d.voicePitchCents
        voiceProfileVersion = try c.decodeIfPresent(Int.self, forKey: .voiceProfileVersion) ?? 1
        builtinVoiceID = try c.decodeIfPresent(String.self, forKey: .builtinVoiceID) ?? d.builtinVoiceID
        customVoice = try c.decodeIfPresent(CustomVoiceModel.self, forKey: .customVoice)
        useCustomVoice = try c.decodeIfPresent(Bool.self, forKey: .useCustomVoice) ?? d.useCustomVoice
        warmEQ = try c.decodeIfPresent(Bool.self, forKey: .warmEQ) ?? d.warmEQ
        voiceRate = try c.decodeIfPresent(Double.self, forKey: .voiceRate) ?? d.voiceRate
        responseStyle = try c.decodeIfPresent(ResponseStyle.self, forKey: .responseStyle) ?? d.responseStyle
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? d.maxTokens
        autoListen = try c.decodeIfPresent(Bool.self, forKey: .autoListen) ?? d.autoListen
        recognitionLocale = try c.decodeIfPresent(String.self, forKey: .recognitionLocale) ?? d.recognitionLocale
        onDeviceRecognition = try c.decodeIfPresent(Bool.self, forKey: .onDeviceRecognition) ?? d.onDeviceRecognition
        recognitionProfileVersion = try c.decodeIfPresent(Int.self, forKey: .recognitionProfileVersion) ?? 1
        preciseASR = try c.decodeIfPresent(Bool.self, forKey: .preciseASR) ?? d.preciseASR
        palette = try c.decodeIfPresent(Palette.self, forKey: .palette) ?? d.palette
        useKnowledgeBase = try c.decodeIfPresent(Bool.self, forKey: .useKnowledgeBase) ?? d.useKnowledgeBase
        knowledgeTopK = try c.decodeIfPresent(Int.self, forKey: .knowledgeTopK) ?? d.knowledgeTopK
        particleCount = try c.decodeIfPresent(Int.self, forKey: .particleCount) ?? d.particleCount
        orbSize = try c.decodeIfPresent(Double.self, forKey: .orbSize) ?? d.orbSize
        glowStrength = try c.decodeIfPresent(Double.self, forKey: .glowStrength) ?? d.glowStrength
        floatingMotion = try c.decodeIfPresent(Bool.self, forKey: .floatingMotion) ?? d.floatingMotion
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? d.alwaysOnTop
        showSubtitles = try c.decodeIfPresent(Bool.self, forKey: .showSubtitles) ?? d.showSubtitles
        voiceRate = max(0.35, min(0.62, voiceRate))
        particleCount = max(600, min(3000, particleCount))
        orbSize = max(180, min(360, orbSize))
        glowStrength = max(0.45, min(1.6, glowStrength))
        knowledgeTopK = max(2, min(8, knowledgeTopK))
        // v2 defaults: calmer pace and a lower, steadier voice. Only migrate
        // users who still had the old v1 default pitch/speed so manual
        // customisation is preserved.
        if voiceProfileVersion < 2 {
            if voicePitchCents == -200, abs(voiceRate - 0.51) < 0.001 {
                voicePitchCents = -300
            }
            voiceProfileVersion = 2
        }
        // v3 defaults: switch the default built-in voice to Kokoro's calm
        // lower-pitched female voice, which already sits ~1.5 semitones lower
        // than MeloTTS, so the extra -3 semitone shift is no longer needed.
        if voiceProfileVersion < 3 {
            if voicePitchCents == -300, abs(voiceRate - 0.51) < 0.001 {
                voicePitchCents = -100
            }
            voiceProfileVersion = 3
        }
        // v2 ASR defaults: Apple's server-side recognizer is noticeably more
        // accurate for mixed Chinese/English and technical vocabulary. Users
        // who want fully on-device recognition can still enable it in settings.
        if recognitionProfileVersion < 2 {
            if onDeviceRecognition {
                onDeviceRecognition = false
            }
            recognitionProfileVersion = 2
        }
    }

    var apiModelOptions: [(id: String, title: String, subtitle: String)] {
        [
            ("deepseek-flash", "DeepSeek Flash", "低延迟，适合实时语音对话"),
            ("deepseek-v4-pro", "DeepSeek V4 Pro", "更深的推理，适合复杂问题")
        ]
    }
}

// MARK: - User profile (imported from ChatGPT Classic)

struct ProfileStyle: Codable, Equatable {
    var base: String = "专业可靠"
    var warmth: String = "减弱"
    var enthusiasm: String = "减弱"
    var headersAndLists: String = "减弱"
    var emoji: String = "减弱"
    var customInstructions: String = ""
}

struct ProfileSource: Codable, Equatable {
    var app: String = "ChatGPT Classic"
    var bundleId: String = "com.openai.chat"
    var method: String = ""
    var syncedAt: String = ""
}

struct UserProfile: Codable, Equatable {
    var schema: Int = 1
    var name: String = ""
    var occupation: String = ""
    var details: String = ""
    var memorySummary: [String] = []
    var style: ProfileStyle = ProfileStyle()
    var source: ProfileSource = ProfileSource()
    var notes: String = ""
}

// MARK: - Chat

struct ChatMessage: Codable, Equatable {
    var role: String
    var content: String
}

enum TranscriptRole: String, Equatable {
    case user
    case assistant
    case system
    case error
}

struct TranscriptItem: Identifiable, Equatable {
    let id: UUID
    var role: TranscriptRole
    var text: String
    var isStreaming: Bool = false
    var sources: [String] = []
    var date: Date = Date()

    init(id: UUID = UUID(), role: TranscriptRole, text: String, isStreaming: Bool = false, sources: [String] = [], date: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.isStreaming = isStreaming
        self.sources = sources
        self.date = date
    }
}

// MARK: - Settings tabs

enum SettingsTab: String, CaseIterable, Identifiable {
    case assistant
    case voice
    case knowledge
    case appearance
    case profile
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .assistant: return "助手"
        case .voice: return "声音"
        case .knowledge: return "知识库"
        case .appearance: return "外观"
        case .profile: return "个人档案"
        case .about: return "关于"
        }
    }

    var symbol: String {
        switch self {
        case .assistant: return "bubble.left.and.waveform"
        case .voice: return "waveform"
        case .knowledge: return "books.vertical"
        case .appearance: return "sparkles"
        case .profile: return "person.crop.circle"
        case .about: return "info.circle"
        }
    }
}
