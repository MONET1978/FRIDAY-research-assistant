import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared small components

struct SettingsCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.042))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.075), lineWidth: 1)
                )
        )
    }
}

struct SettingsSectionTitle: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 18, height: 18)
                    .padding(.top, 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#F4F1EC"))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.2))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct ModelOption: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let badge: String
}

private let modelOptions: [ModelOption] = [
    ModelOption(id: "deepseek-flash", title: "DeepSeek Flash", subtitle: "低延迟，适合实时语音对话", badge: "推荐"),
    ModelOption(id: "deepseek-v4-pro", title: "DeepSeek V4 Pro", subtitle: "更深的推理，适合复杂问题", badge: "深度")
]

private struct CustomVoiceDraft: Equatable {
    var name: String
    var folderPath: String
    var kindChoice: CustomVoiceKindChoice
    var speakerId: Int
    var language: String
    var inspection: VoiceModelInspection
}

// MARK: - Settings view

struct SettingsView: View {
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var state: AppState
    @EnvironmentObject var profileStore: ProfileStore

    @State private var tab: SettingsTab = .assistant
    @State private var apiKeyDraft = ""
    @State private var apiKeyNotice: String?
    @State private var profileDraft = UserProfile()
    @State private var memoryDraft = ""
    @State private var profileNotice: String?
    @State private var showImporter = false
    @State private var kbTestQuery = ""
    @State private var kbTestHits: [KnowledgeHit] = []
    @State private var kbSearchNote: String?
    @State private var customDraft: CustomVoiceDraft?
    @State private var previewMessage: String?
    @State private var isPreviewing = false
    @ObservedObject private var knowledge = KnowledgeBase.shared

    private var settings: AppSettings { store.settings }
    private var palette: Palette { settings.palette }
    private var accent: Color { Color(hex: palette.point) }
    private var glow: Color { Color(hex: palette.glow) }

    private var importTypes: [UTType] {
        var types: [UTType] = [.zip, .json, .plainText]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        return types
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
                .overlay(Color.white.opacity(0.07))
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 860, height: 610)
        .background(settingsBackground)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .onAppear {
            syncProfileDraft()
            if let requested = state.requestedSettingsTab {
                tab = requested
                state.requestedSettingsTab = nil
            }
        }
        .onChange(of: state.requestedSettingsTab) { _, requested in
            if let requested {
                tab = requested
                state.requestedSettingsTab = nil
            }
        }
        .onChange(of: profileStore.profile) { _, newProfile in
            profileDraft = newProfile
            memoryDraft = newProfile.memorySummary.joined(separator: "\n\n")
        }
        .onChange(of: state.importMessage) { _, message in
            if let message { profileNotice = message }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: importTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    profileNotice = nil
                    state.beginImport(from: url)
                }
            case .failure(let error):
                profileNotice = "无法读取文件：\(error.localizedDescription)"
            }
        }
    }

    // MARK: Background + sidebar

    private var settingsBackground: some View {
        ZStack {
            Color(hex: "#08080B")
            RadialGradient(colors: [glow.opacity(0.11), .clear], center: .topTrailing, startRadius: 10, endRadius: 520)
            RadialGradient(colors: [accent.opacity(0.06), .clear], center: .bottomLeading, startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                OrbGlyph(palette: palette, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("FRIDAY")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(hex: "#F7F4EE"))
                    Text("科研助理 · v\(appVersion)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.40))
                }
            }
            .padding(.top, 50)
            .padding(.horizontal, 20)
            .padding(.bottom, 26)

            VStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { item in
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { tab = item }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 18)
                                .foregroundStyle(tab == item ? accent : Color.white.opacity(0.46))
                            Text(item.title)
                                .font(.system(size: 13, weight: tab == item ? .semibold : .regular))
                                .foregroundStyle(tab == item ? Color(hex: "#F7F4EE") : Color.white.opacity(0.62))
                            Spacer()
                            if tab == item {
                                Circle()
                                    .fill(accent)
                                    .frame(width: 4, height: 4)
                                    .shadow(color: accent.opacity(0.9), radius: 3)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(tab == item ? Color.white.opacity(0.075) : Color.clear)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(tab == item ? Color.white.opacity(0.09) : Color.clear, lineWidth: 1)
                                )
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 12)

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(phaseColor)
                        .frame(width: 6, height: 6)
                        .shadow(color: phaseColor.opacity(0.8), radius: 3)
                    Text(state.phaseSummary)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.74))
                    Spacer()
                }
                HStack(spacing: 6) {
                    Image(systemName: state.apiKeyPresent ? "key.fill" : "key.slash")
                        .font(.system(size: 9.5))
                        .foregroundStyle(state.apiKeyPresent ? accent.opacity(0.85) : Color.white.opacity(0.35))
                    Text(state.apiKeyPresent ? state.connectionStatus.label : "未配置 API Key")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .lineLimit(1)
                }
                Text("⌃⌥Space 开始 / 暂停聆听")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.26))
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.white.opacity(0.035))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 18)
        }
        .frame(width: 196)
        .background(Color(hex: "#0A0A0F").opacity(0.62))
    }

    private var phaseColor: Color {
        switch state.phase {
        case .listening: return Color(hex: "#7CE7B0")
        case .thinking: return Color(hex: "#FFD37A")
        case .speaking: return Color(hex: "#8EC5FF")
        case .paused: return Color.white.opacity(0.35)
        }
    }

    private var content: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch tab {
                    case .assistant: assistantTab
                    case .voice: voiceTab
                    case .knowledge: knowledgeTab
                    case .appearance: appearanceTab
                    case .profile: profileTab
                    case .about: aboutTab
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 44)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func pageHeader(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundStyle(Color(hex: "#F8F5EF"))
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 2)
    }

    // MARK: Assistant tab

    private var assistantTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            pageHeader("助手", "连接 DeepSeek，调好聆听与说话的方式。所有设置都会立即生效。")

            SettingsCard {
                SettingsSectionTitle(
                    title: "DeepSeek API",
                    subtitle: "对话直接发送到 api.deepseek.com。Key 只保存在本机 macOS 钥匙串，不会写入日志。",
                    symbol: "key.horizontal"
                )
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.35))
                    SecureField(state.apiKeyPresent ? "已保存，输入新 Key 可替换" : "sk-…", text: $apiKeyDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Color(hex: "#F4F2ED"))
                    if state.apiKeyPresent {
                        Button {
                            state.removeAPIKey()
                            apiKeyDraft = ""
                            apiKeyNotice = "已从钥匙串移除 API Key。"
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.42))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help("移除已保存的 API Key")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(0.30))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                )

                HStack(spacing: 10) {
                    Button(action: saveOrTestKey) {
                        HStack(spacing: 6) {
                            if state.connectionStatus == .testing {
                                ProgressView().progressViewStyle(.circular).controlSize(.mini).tint(Color.black.opacity(0.7))
                            }
                            Text(state.connectionStatus == .testing ? "测试中…" : (apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.apiKeyPresent ? "测试连接" : "保存并测试"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(Color(hex: "#0A0A0E"))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(accent))
                    }
                    .buttonStyle(.plain)
                    .disabled(state.connectionStatus == .testing || (apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !state.apiKeyPresent))

                    connectionBadge
                    Spacer(minLength: 4)
                    if state.apiKeyPresent {
                        Text("来源：\(state.apiKeySource.label)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.white.opacity(0.35))
                            .lineLimit(1)
                    }
                }

                if let detail = state.connectionStatus.detail {
                    Text(detail)
                        .font(.system(size: 11.2))
                        .foregroundStyle(state.connectionStatus.isConnected ? Color.white.opacity(0.50) : Color(hex: "#FFA6A6"))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice = apiKeyNotice, !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 11.2))
                        .foregroundStyle(Color.white.opacity(0.46))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsCard {
                SettingsSectionTitle(title: "对话模型", subtitle: "实时语音推荐 Flash；需要深度分析时再切到 V4 Pro。", symbol: "cpu")
                HStack(spacing: 10) {
                    ForEach(modelOptions) { option in
                        Button {
                            store.settings.model = option.id
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                ZStack {
                                    Circle()
                                        .strokeBorder(settings.model == option.id ? accent : Color.white.opacity(0.22), lineWidth: 1.5)
                                        .frame(width: 14, height: 14)
                                    if settings.model == option.id {
                                        Circle().fill(accent).frame(width: 7, height: 7)
                                    }
                                }
                                .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(option.title)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(Color(hex: "#F4F1EC"))
                                        Text(option.badge)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(accent.opacity(0.9))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(accent.opacity(0.12)))
                                    }
                                    Text(option.subtitle)
                                        .font(.system(size: 10.8))
                                        .foregroundStyle(Color.white.opacity(0.42))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(settings.model == option.id ? accent.opacity(0.085) : Color.white.opacity(0.03))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(settings.model == option.id ? accent.opacity(0.45) : Color.white.opacity(0.07), lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            SettingsCard {
                SettingsSectionTitle(title: "回应方式", subtitle: "语音回复会被朗读，也会同时显示为字幕气泡。", symbol: "waveform.badge.mic")

                Picker("", selection: $store.settings.responseStyle) {
                    ForEach(ResponseStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .tint(accent)
                Text(settings.responseStyle.hint)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.40))

                Divider().overlay(Color.white.opacity(0.06))

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("声音与朗读")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color(hex: "#EFECE6"))
                        Text(voiceSummaryLine)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.40))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button {
                        tab = .voice
                    } label: {
                        HStack(spacing: 4) {
                            Text("声音设置")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }

                Divider().overlay(Color.white.opacity(0.06))

                settingToggle(title: "显示字幕气泡", subtitle: "圆球上方显示实时转写与回答。", isOn: $store.settings.showSubtitles)
                settingToggle(title: "持续聆听", subtitle: "启动时自动聆听，并在每次回答结束后继续聆听。", isOn: $store.settings.autoListen)

                Divider().overlay(Color.white.opacity(0.06))

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("识别语言")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color(hex: "#EFECE6"))
                        Text("选择你主要对我说话的语言。")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.40))
                    }
                    Spacer(minLength: 8)
                    Picker("", selection: $store.settings.recognitionLocale) {
                        Text("中文普通话").tag("zh-CN")
                        Text("English").tag("en-US")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 188)
                    .tint(accent)
                }
                settingToggle(title: "优先本机识别（离线）", subtitle: "默认使用 Apple 在线语音识别，对中英混说和科研术语更准确；开启后改用本机模型（音频不离开这台 Mac，但准确率通常较低）。下次开始聆听时生效。", isOn: $store.settings.onDeviceRecognition)
                settingToggle(
                    title: "精准转写（Whisper 本地大模型）",
                    subtitle: WhisperASRClient.shared.available
                        ? "Apple 识别负责实时显示与句子结束检测；检测到你说完后，用内置 Whisper large-v3-turbo（Metal 加速）在本机重新转写，提升中英文混说、科研术语与标点断句准确率，约多等 1–2 秒。"
                        : "未检测到内置 Whisper 模型资源（\(WhisperASRClient.shared.detail)），将只使用 Apple 语音识别。",
                    isOn: $store.settings.preciseASR
                )
            }
        }
    }

    private var neuralSubtitle: String {
        let resolved = NeuralTTSClient.shared.resolveActiveModel(for: settings)
        if let model = resolved.model {
            return "当前 \(model.sourceLabel)（\(model.engineLabel)），在本机离线推理；失败时自动回退到系统声音。"
        }
        return "当前模型不可用：\(resolved.error ?? "未知原因")。将回退到系统声音。"
    }

    private var neuralVoiceNote: String {
        if settings.useCustomVoice, let custom = settings.customVoice {
            let kind = custom.kind == "kokoro" ? "Kokoro" : "VITS / Piper / MeloTTS"
            return "自定义模型“\(custom.name)”（\(kind)，说话人 \(custom.speakerId)）在本机离线运行，朗读文本不会离开这台 Mac。可在下方“自定义语音模型”卡片测试或更换模型。"
        }
        return "内置声音由 Kokoro v1.1-zh（103 个中英音色中精选的沉稳女声/男声）与 MeloTTS（44.1 kHz 女声）在本机推理，朗读文本不会离开这台 Mac。默认“沉稳女声 · Kokoro”自然偏低，语速已按模型校准；可用上方“语速 / 音高”继续微调，并点击“试听当前声音”。每句合成约 0.5–4 秒（机器繁忙时更久），后续句子会在播放期间继续合成。关闭后回退到系统声音 Tingting / Moira。"
    }

    private var voiceSummaryLine: String {
        if !settings.voiceReply { return "语音播报已关闭，只显示字幕。" }
        let resolved = NeuralTTSClient.shared.resolveActiveModel(for: settings)
        let engine: String
        if settings.neuralVoice, let model = resolved.model {
            engine = model.sourceLabel
        } else if settings.neuralVoice {
            engine = "系统语音（模型不可用）"
        } else {
            engine = "系统语音"
        }
        return "\(engine) · 语速\(voiceRateLabel) · 音高\(voicePitchLabel)"
    }

    private var activeSpeedMappingText: String {
        let resolved = NeuralTTSClient.shared.resolveActiveModel(for: settings)
        guard let model = resolved.model else { return "—" }
        return String(format: "%.2f", model.speed(forRate: Float(settings.voiceRate)))
    }

    private var activeEngineLabel: String {
        let resolved = NeuralTTSClient.shared.resolveActiveModel(for: settings)
        return resolved.model?.engineLabel ?? "无可用模型"
    }

    private var voiceRateLabel: String {
        let rate = settings.voiceRate
        if rate < 0.42 { return "很慢" }
        if rate < 0.48 { return "偏慢" }
        if rate <= 0.54 { return "沉稳" }
        if rate <= 0.57 { return "略快" }
        return "偏快"
    }

    private var voicePitchLabel: String {
        let semitones = Double(settings.voicePitchCents) / 100.0
        if settings.voicePitchCents == 0 { return "原声" }
        return String(format: "%.1f 半音", semitones)
    }

    private var connectionBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(connectionColor)
                .frame(width: 6, height: 6)
            Text(state.connectionStatus.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(connectionColor.opacity(0.95))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(connectionColor.opacity(0.10)))
        .overlay(Capsule().strokeBorder(connectionColor.opacity(0.22), lineWidth: 1))
    }

    private var connectionColor: Color {
        switch state.connectionStatus {
        case .connected: return Color(hex: "#7CE7B0")
        case .failed, .missingKey: return Color(hex: "#FF9B9B")
        case .testing: return Color(hex: "#FFD37A")
        case .unknown: return Color.white.opacity(0.5)
        }
    }

    private func settingToggle(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(hex: "#EFECE6"))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.40))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(accent)
        }
    }

    private func saveOrTestKey() {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if state.apiKeyPresent {
                apiKeyNotice = "正在用已保存的 Key 测试连接…"
                state.refreshConnectionStatus(silent: false)
            } else {
                apiKeyNotice = "请先输入 DeepSeek API Key。"
            }
            return
        }
        if state.updateAPIKey(trimmed) {
            apiKeyDraft = ""
            apiKeyNotice = "已保存到 macOS 钥匙串，正在测试连接…"
        } else {
            apiKeyNotice = "保存失败，请检查钥匙串访问权限后重试。"
        }
    }

    // MARK: Voice tab

    private func primaryPill(title: String, icon: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color(hex: "#0A0A0E"))
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .background(Capsule().fill(accent))
        }
        .buttonStyle(.plain)
    }

    private func secondaryPill(title: String, icon: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Color.white.opacity(0.78))
            .padding(.horizontal, 13)
            .padding(.vertical, 7.5)
            .background(Capsule().fill(Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }

    private func styledDraftField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(Color(hex: "#F4F2ED"))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
            )
    }

    private func draftFieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color(hex: "#EFECE6"))
            .frame(width: 72, alignment: .leading)
    }

    private var voiceTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            pageHeader("声音", "选择内置或自定义语音模型，调整语速与音高；所有设置都会立即生效。")

            SettingsCard {
                SettingsSectionTitle(
                    title: "朗读与音色",
                    subtitle: "默认“沉稳女声 · Kokoro”，自然偏低、语速按模型校准；内置 4 个声音预设，可试听并微调。",
                    symbol: "waveform"
                )
                settingToggle(title: "语音播报", subtitle: "朗读 FRIDAY 的回答；关闭后只显示字幕。", isOn: $store.settings.voiceReply)
                if settings.voiceReply {
                    settingToggle(title: "本地神经语音", subtitle: neuralSubtitle, isOn: $store.settings.neuralVoice)
                    if settings.neuralVoice {
                        voiceModelSelector
                        voiceTuningSliders
                        settingToggle(title: "温暖音色（均衡器）", subtitle: "轻微提升低频、削减高频，让声音更沉稳耐听；关闭则使用模型原声。", isOn: $store.settings.warmEQ)
                        Text(neuralVoiceNote)
                            .font(.system(size: 10.8))
                            .foregroundStyle(Color.white.opacity(0.36))
                            .lineSpacing(2.4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider().overlay(Color.white.opacity(0.06))
                HStack(spacing: 10) {
                    primaryPill(title: isPreviewing ? "正在合成…" : "试听当前声音", icon: "play.fill") {
                        previewCurrentVoice()
                    }
                    .disabled(isPreviewing)
                    .opacity(isPreviewing ? 0.6 : 1)
                    if customDraft == nil, let previewMessage {
                        Text(previewMessage)
                            .font(.system(size: 10.8))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }

            SettingsCard {
                SettingsSectionTitle(
                    title: "自定义语音模型",
                    subtitle: "导入 sherpa-onnx 兼容的离线 TTS 模型文件夹：VITS / MeloTTS / Piper / Kokoro。文件会自动识别，无需手动填写路径。",
                    symbol: "square.and.arrow.down.on.square"
                )
                if let draft = customDraft {
                    customDraftEditor(draft)
                } else {
                    if let custom = settings.customVoice {
                        savedCustomModelView(custom)
                    } else {
                        Text("还没有自定义模型。可以从下面的下载页获取兼容模型（例如更低沉的中文女声、男声或其他语言），解压后选择包含 model.onnx、tokens.txt 等文件的文件夹即可导入。")
                            .font(.system(size: 11.2))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        secondaryPill(title: "选择模型文件夹…", icon: "folder") {
                            pickCustomModelFolder()
                        }
                        secondaryPill(title: "下载更多兼容模型…", icon: "arrow.down.circle") {
                            openModelDownloads()
                        }
                    }
                }
            }

            SettingsCard {
                SettingsSectionTitle(
                    title: "系统语音回退",
                    subtitle: "不使用神经语音，或模型不可用时，FRIDAY 会用 macOS 系统声音朗读。",
                    symbol: "speaker.wave.2"
                )
                Text("中文：Tingting（婷婷）· 英文：Moira（en-IE 爱尔兰口音）")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(hex: "#EFECE6"))
                Text("系统声音不需要模型文件，但音色较旧、没有音高调节。为了更自然沉稳的声音，建议平时保持本地神经语音开启。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.40))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var builtinVoicePicker: some View {
        let presets = NeuralTTSClient.shared.builtinPresets
        let activeModelID = NeuralTTSClient.shared.resolveActiveModel(for: settings).model?.id
        if presets.isEmpty {
            Text("内置模型不可用：\(NeuralTTSClient.shared.detail)")
                .font(.system(size: 11))
                .foregroundStyle(Color(hex: "#FF9B9B"))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(presets) { resolved in
                    let selected = resolved.model.id == activeModelID
                    Button {
                        store.settings.builtinVoiceID = resolved.preset.id
                        store.settings.useCustomVoice = false
                        store.settings.neuralVoice = true
                        previewMessage = nil
                    } label: {
                        HStack(alignment: .top, spacing: 9) {
                            ZStack {
                                Circle()
                                    .strokeBorder(selected ? accent : Color.white.opacity(0.22), lineWidth: 1.5)
                                    .frame(width: 14, height: 14)
                                if selected {
                                    Circle().fill(accent).frame(width: 7, height: 7)
                                }
                            }
                            .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(resolved.preset.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Color(hex: "#F4F1EC"))
                                    if resolved.preset.id == "kokoro-calm-female" {
                                        Text("推荐")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(accent.opacity(0.9))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(accent.opacity(0.12)))
                                    }
                                }
                                Text(resolved.preset.detail)
                                    .font(.system(size: 10.8))
                                    .foregroundStyle(Color.white.opacity(0.42))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(selected ? accent.opacity(0.085) : Color.white.opacity(0.03))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(selected ? accent.opacity(0.45) : Color.white.opacity(0.07), lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var customModelStatusView: some View {
        let resolved = NeuralTTSClient.shared.resolveActiveModel(for: settings)
        if let model = resolved.model {
            HStack(spacing: 6) {
                Circle().fill(Color(hex: "#7CE7B0")).frame(width: 6, height: 6)
                Text("当前：\(model.sourceLabel) · \(model.kind.displayName) · 说话人 \(model.speakerId)")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: "#FF9B9B"))
                    .padding(.top, 1)
                Text("自定义模型不可用：\(resolved.error ?? "未知错误")。会回退到系统语音。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#FF9B9B"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var voiceModelSelector: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker("", selection: Binding(
                get: { settings.useCustomVoice ? "custom" : "builtin" },
                set: { value in
                    store.settings.useCustomVoice = (value == "custom")
                    if value == "custom" { store.settings.neuralVoice = true }
                    previewMessage = nil
                }
            )) {
                Text("内置声音").tag("builtin")
                Text(settings.customVoice.map { "自定义：\($0.name)" } ?? "自定义模型（未导入）").tag("custom")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .tint(accent)

            if settings.useCustomVoice {
                customModelStatusView
            } else {
                builtinVoicePicker
            }
        }
    }

    private var voiceTuningSliders: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Text("语速")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(hex: "#EFECE6"))
                    .frame(width: 56, alignment: .leading)
                Slider(value: $store.settings.voiceRate, in: 0.38...0.60, step: 0.01)
                    .tint(accent)
                Text(voiceRateLabel)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(accent.opacity(0.9))
                    .frame(width: 42, alignment: .trailing)
            }
            HStack(spacing: 12) {
                Text("音高")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(hex: "#EFECE6"))
                    .frame(width: 56, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { Double(store.settings.voicePitchCents) },
                        set: { store.settings.voicePitchCents = Int($0) }
                    ),
                    in: -500...0,
                    step: 25
                )
                .tint(accent)
                Text(voicePitchLabel)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(accent.opacity(0.9))
                    .frame(width: 66, alignment: .trailing)
            }
            HStack {
                Text("实际语速映射：\(activeSpeedMappingText)×（\(activeEngineLabel)）· 音高 \(voicePitchLabel)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.34))
                Spacer()
            }
        }
    }

    private func customDraftEditor(_ draft: CustomVoiceDraft) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Text(draft.folderPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.42))
                    .lineLimit(2)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                secondaryPill(title: "更换文件夹…", icon: "folder") {
                    pickCustomModelFolder()
                }
            }

            HStack(spacing: 10) {
                draftFieldLabel("名称")
                styledDraftField("模型名称", text: Binding(
                    get: { customDraft?.name ?? draft.name },
                    set: { value in updateDraft { $0.name = value } }
                ))
                .frame(width: 230)
            }
            HStack(spacing: 10) {
                draftFieldLabel("模型类型")
                Picker("", selection: Binding(
                    get: { customDraft?.kindChoice ?? draft.kindChoice },
                    set: { changeDraftKind($0) }
                )) {
                    ForEach(CustomVoiceKindChoice.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 210)
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                draftFieldLabel("说话人")
                styledDraftField("0", text: Binding(
                    get: { String(customDraft?.speakerId ?? draft.speakerId) },
                    set: { value in
                        let digits = value.filter { $0.isNumber }
                        updateDraft { $0.speakerId = Int(digits) ?? 0 }
                    }
                ))
                .frame(width: 64)
                Text("Kokoro 多声音模型用；VITS 通常为 0")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.36))
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                draftFieldLabel("语言")
                styledDraftField("zh / en（Kokoro 可选）", text: Binding(
                    get: { customDraft?.language ?? draft.language },
                    set: { value in updateDraft { $0.language = value } }
                ))
                .frame(width: 130)
                Text("留空或 auto 由模型自行判断")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.36))
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 5) {
                if let error = draft.inspection.error {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: "#FF9B9B"))
                            .padding(.top, 1)
                        Text("无法导入：\(error)")
                            .font(.system(size: 11.2))
                            .foregroundStyle(Color(hex: "#FF9B9B"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: "#7CE7B0"))
                        Text("文件识别完成，可以测试或保存")
                            .font(.system(size: 11.2))
                            .foregroundStyle(Color(hex: "#7CE7B0"))
                    }
                }
                ForEach(Array(draft.inspection.summaryLines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(draft.inspection.notes.enumerated()), id: \.offset) { _, note in
                    Text("• \(note)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.38))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.28))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
            )

            HStack(spacing: 10) {
                primaryPill(title: isPreviewing ? "正在合成…" : "测试声音", icon: "play.fill") {
                    previewDraftModel()
                }
                .disabled(!draft.inspection.isValid || isPreviewing)
                .opacity((!draft.inspection.isValid || isPreviewing) ? 0.5 : 1)
                secondaryPill(title: "保存并使用", icon: "checkmark") {
                    saveCustomDraft()
                }
                .disabled(!draft.inspection.isValid)
                .opacity(draft.inspection.isValid ? 1 : 0.5)
                secondaryPill(title: "取消") {
                    customDraft = nil
                    previewMessage = nil
                }
                Spacer(minLength: 0)
            }
            if let previewMessage {
                Text(previewMessage)
                    .font(.system(size: 10.8))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func savedCustomModelView(_ custom: CustomVoiceModel) -> some View {
        let inspection = NeuralTTSClient.inspect(
            folderPath: custom.folderPath,
            preferredKind: VoiceModelKind(rawValue: custom.kind)
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(custom.name.isEmpty ? "自定义模型" : custom.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(hex: "#F4F1EC"))
                        Text(inspection.isValid ? "可用" : "不可用")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(inspection.isValid ? Color(hex: "#7CE7B0") : Color(hex: "#FF9B9B"))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill((inspection.isValid ? Color(hex: "#7CE7B0") : Color(hex: "#FF9B9B")).opacity(0.12)))
                    }
                    Text("\(inspection.kind?.displayName ?? custom.kind) · 说话人 \(custom.speakerId)\(custom.language.isEmpty ? "" : " · 语言 \(custom.language)")")
                        .font(.system(size: 10.8))
                        .foregroundStyle(Color.white.opacity(0.45))
                    Text(custom.folderPath)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.32))
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            if let error = inspection.error {
                Text("模型不可用：\(error)")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#FF9B9B"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                secondaryPill(title: "测试声音", icon: "play.fill") {
                    previewSavedCustomModel(custom)
                }
                .disabled(!inspection.isValid || isPreviewing)
                .opacity((!inspection.isValid || isPreviewing) ? 0.5 : 1)
                secondaryPill(title: "重新选择…", icon: "folder") {
                    pickCustomModelFolder()
                }
                secondaryPill(title: "移除", icon: "trash") {
                    removeCustomModel()
                }
                Spacer(minLength: 0)
            }
            if !settings.useCustomVoice {
                Text("提示：当前朗读仍使用内置 MeloTTS，可在上方“本地神经语音”里把模型切换为这个自定义模型。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.36))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func updateDraft(_ transform: (inout CustomVoiceDraft) -> Void) {
        guard var draft = customDraft else { return }
        transform(&draft)
        customDraft = draft
    }

    private func changeDraftKind(_ choice: CustomVoiceKindChoice) {
        guard var draft = customDraft else { return }
        draft.kindChoice = choice
        draft.inspection = NeuralTTSClient.inspect(folderPath: draft.folderPath, preferredKind: choice.preferredKind)
        customDraft = draft
        previewMessage = nil
    }

    private func pickCustomModelFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择模型"
        panel.message = "选择包含 model.onnx、tokens.txt 等文件的 sherpa-onnx TTS 模型文件夹"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        VoicePreviewPlayer.shared.stop()
        let inspection = NeuralTTSClient.inspect(folderPath: url.path, preferredKind: nil)
        customDraft = CustomVoiceDraft(
            name: url.lastPathComponent,
            folderPath: url.path,
            kindChoice: .auto,
            speakerId: 0,
            language: "",
            inspection: inspection
        )
        previewMessage = nil
    }

    private func saveCustomDraft() {
        guard let draft = customDraft, draft.inspection.isValid else { return }
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = CustomVoiceModel(
            name: trimmedName.isEmpty ? URL(fileURLWithPath: draft.folderPath).lastPathComponent : trimmedName,
            kind: draft.inspection.kind?.rawValue ?? (draft.kindChoice.preferredKind?.rawValue ?? "vits"),
            folderPath: draft.folderPath,
            speakerId: max(0, draft.speakerId),
            language: draft.language.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        store.settings.customVoice = model
        store.settings.useCustomVoice = true
        store.settings.neuralVoice = true
        customDraft = nil
        previewMessage = "已保存自定义模型“\(model.name)”，下一句朗读生效。"
    }

    private func removeCustomModel() {
        VoicePreviewPlayer.shared.stop()
        store.settings.customVoice = nil
        store.settings.useCustomVoice = false
        customDraft = nil
        previewMessage = "已移除自定义模型，恢复使用内置 MeloTTS。"
    }

    private func openModelDownloads() {
        if let url = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/tag/tts-models") {
            NSWorkspace.shared.open(url)
        }
    }

    private func previewCurrentVoice() {
        let resolved = NeuralTTSClient.shared.resolveActiveModel(for: settings)
        guard let model = resolved.model else {
            previewMessage = resolved.error ?? "没有可用的语音模型。"
            return
        }
        previewModel(model, label: "当前声音")
    }

    private func previewDraftModel() {
        guard let draft = customDraft, draft.inspection.isValid,
              let model = draft.inspection.makeActiveModel(
                name: draft.name.isEmpty ? "自定义模型" : draft.name,
                speakerId: draft.speakerId,
                language: draft.language,
                isBuiltin: false
              ) else {
            previewMessage = "模型文件不完整，无法试听。"
            return
        }
        previewModel(model, label: "自定义模型")
    }

    private func previewSavedCustomModel(_ custom: CustomVoiceModel) {
        let inspection = NeuralTTSClient.inspect(
            folderPath: custom.folderPath,
            preferredKind: VoiceModelKind(rawValue: custom.kind)
        )
        guard inspection.isValid,
              let model = inspection.makeActiveModel(
                name: custom.name,
                speakerId: custom.speakerId,
                language: custom.language,
                isBuiltin: false
              ) else {
            previewMessage = "模型文件不完整，无法试听。"
            return
        }
        previewModel(model, label: custom.name)
    }

    private func previewModel(_ model: ActiveVoiceModel, label: String) {
        guard !isPreviewing else { return }
        isPreviewing = true
        previewMessage = "\(label)：正在合成试听…"
        let speed = model.speed(forRate: Float(settings.voiceRate))
        let pitch = Float(settings.voicePitchCents)
        let text = "你好，我是 FRIDAY。这是我的声音试听：冷静、沉稳，随时准备帮你推进研究。"
        Task {
            let dir = AppPaths.supportDirectory.appendingPathComponent("NeuralTTS/preview", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let out = dir.appendingPathComponent("preview-\(UUID().uuidString).wav")
            let result = await NeuralTTSClient.shared.synthesize(text: text, speed: speed, model: model, to: out)
            switch result {
            case .failure(let error):
                try? FileManager.default.removeItem(at: out)
                await MainActor.run {
                    previewMessage = "合成失败：\(error.localizedDescription)"
                    isPreviewing = false
                }
            case .success:
                await MainActor.run {
                    previewMessage = "\(label)：正在播放试听…"
                }
                let played = await VoicePreviewPlayer.shared.play(url: out, pitchCents: pitch, warmEQ: settings.warmEQ)
                try? FileManager.default.removeItem(at: out)
                await MainActor.run {
                    previewMessage = played ? "\(label)：试听完成。" : "试听播放失败。"
                    isPreviewing = false
                }
            }
        }
    }

    // MARK: Knowledge tab

    private var knowledgeTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            pageHeader("本地知识库", "来自你的 HighLight、机器学习与 my_research 工作区。文件原文只留在本机；回答时仅把检索到的片段发给 DeepSeek 作为参考。")
            knowledgeStatusCard
            knowledgeSettingsCard
            knowledgeRootsCard
            knowledgeSearchCard
        }
    }

    private var knowledgeStatusCard: some View {
        SettingsCard {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle().fill(kbStatusColor.opacity(0.14)).frame(width: 38, height: 38)
                    Image(systemName: kbStatusSymbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(kbStatusColor)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(kbStatusTitle)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Color(hex: "#F4F1EC"))
                        if knowledge.isBuilding {
                            ProgressView().progressViewStyle(.circular).controlSize(.mini).tint(accent)
                        }
                    }
                    Text(kbStatusDetail)
                        .font(.system(size: 11.4))
                        .foregroundStyle(Color.white.opacity(0.46))
                        .lineSpacing(2.4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let manifest = knowledge.manifest, !knowledge.isBuilding {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("\(manifest.documentCount) 文档")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color(hex: "#ECEAE4"))
                        Text("\(manifest.chunkCount) 片段")
                            .font(.system(size: 11, design: .rounded))
                            .foregroundStyle(accent.opacity(0.88))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.045)))
                }
            }

            if knowledge.isBuilding, let progress = knowledge.buildProgress {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: max(0, min(1, progress.fraction)))
                        .progressViewStyle(.linear)
                        .tint(accent)
                    Text(progress.detail)
                        .font(.system(size: 10.8))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .lineLimit(1)
                }
            }

            if let error = knowledge.lastBuildError ?? (knowledge.isLoaded ? nil : knowledge.loadError) {
                Text(error)
                    .font(.system(size: 11.2))
                    .foregroundStyle(Color(hex: "#FFA6A6"))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    knowledge.rebuildInBackground()
                } label: {
                    HStack(spacing: 6) {
                        if knowledge.isBuilding {
                            ProgressView().progressViewStyle(.circular).controlSize(.mini).tint(Color.black.opacity(0.7))
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        Text(knowledge.isBuilding ? "正在重建…" : "重建 / 更新知识库")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color(hex: "#0A0A0E"))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7.5)
                    .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
                .disabled(knowledge.isBuilding)

                Button {
                    revealKnowledgeFolder()
                } label: {
                    Label("在访达中显示", systemImage: "folder")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.74))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7.5)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
                if let manifest = knowledge.manifest {
                    Text("构建于 \(formatKBDate(manifest.builtAtDate)) · \(kbSizeLabel)")
                        .font(.system(size: 10.4))
                        .foregroundStyle(Color.white.opacity(0.32))
                        .lineLimit(1)
                }
            }

            Text("重建在后台重新扫描三个工作区并更新语义索引，期间仍可继续对话。原始数据表、图片、GeoTIFF、模型权重、YOLO 标签和超大扫描书会被自动跳过。索引位置：\(AppPaths.knowledgeDirectory.path)")
                .font(.system(size: 10.8))
                .foregroundStyle(Color.white.opacity(0.34))
                .lineSpacing(2.4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var knowledgeSettingsCard: some View {
        SettingsCard {
            SettingsSectionTitle(title: "检索设置", subtitle: "每次回答前在本地检索最相关的片段，并注入为参考上下文。", symbol: "slider.horizontal.3")
            settingToggle(title: "回答时使用本地知识库", subtitle: "关闭后 FRIDAY 只使用你的档案与对话上下文，不检索本地资料。", isOn: $store.settings.useKnowledgeBase)
            HStack(spacing: 12) {
                Text("参考片段数")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(hex: "#EFECE6"))
                    .frame(width: 84, alignment: .leading)
                Slider(value: Binding(
                    get: { Double(store.settings.knowledgeTopK) },
                    set: { store.settings.knowledgeTopK = Int($0) }
                ), in: 2...8, step: 1)
                .tint(accent)
                Text("\(store.settings.knowledgeTopK) 条")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(accent.opacity(0.9))
                    .frame(width: 46, alignment: .trailing)
                    .monospacedDigit()
            }
            Text("检索方式：Apple NaturalLanguage 本机语义向量（中文 \(knowledge.manifest?.zhDimension ?? 512) 维 + English \(knowledge.manifest?.enDimension ?? 512) 维，取较高相似度）叠加关键词加权。检索全程不联网，只有被选中的片段会随问题进入 DeepSeek 请求。")
                .font(.system(size: 10.8))
                .foregroundStyle(Color.white.opacity(0.35))
                .lineSpacing(2.4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var knowledgeRootsCard: some View {
        SettingsCard {
            SettingsSectionTitle(title: "工作区", subtitle: "索引来源；核心目录在片段总数上限内优先保留。", symbol: "folder")
            ForEach(knowledge.manifest?.roots ?? KnowledgeRoots.defaults(), id: \.id) { root in
                let exists = FileManager.default.fileExists(atPath: root.path)
                HStack(spacing: 10) {
                    Image(systemName: exists ? "folder.fill" : "folder.badge.questionmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(exists ? accent.opacity(0.85) : Color(hex: "#FFA6A6"))
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(root.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#F1EEE8"))
                            Text(rootPriorityLabel(root.priority))
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(accent.opacity(0.9))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(accent.opacity(0.12)))
                        }
                        Text(root.path)
                            .font(.system(size: 10.2, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.36))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text(exists ? "可访问" : "未找到")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(exists ? Color.white.opacity(0.40) : Color(hex: "#FFA6A6"))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.white.opacity(0.028))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.055), lineWidth: 1))
                )
            }
            Text("收录的文本类型：Markdown、txt、Python、小型 JSON/CSV、PDF 论文、docx/doc/HTML 等。扫描版书籍与超大数据文件请在研究时直接打开原文件。")
                .font(.system(size: 10.8))
                .foregroundStyle(Color.white.opacity(0.34))
                .lineSpacing(2.4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var knowledgeSearchCard: some View {
        SettingsCard {
            SettingsSectionTitle(title: "测试检索", subtitle: "输入一个研究问题，看看当前索引会召回哪些片段；只在本机测试，不会发送给 DeepSeek。", symbol: "magnifyingglass")
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.35))
                    TextField("例如：空间分块交叉验证怎么设计？", text: $kbTestQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(hex: "#F4F2ED"))
                        .onSubmit(runKBTest)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(fieldBackground)
                Button(action: runKBTest) {
                    Text("检索")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0A0A0E"))
                        .padding(.horizontal, 15)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
            }
            if let note = kbSearchNote {
                Text(note)
                    .font(.system(size: 11.2))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !kbTestHits.isEmpty {
                VStack(spacing: 8) {
                    ForEach(kbTestHits.indices, id: \.self) { index in
                        let hit = kbTestHits[index]
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("\(index + 1)")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(Color(hex: "#0A0A0E"))
                                    .frame(width: 17, height: 17)
                                    .background(Circle().fill(accent))
                                Text(hit.chunk.relPath)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color(hex: "#EFECE6"))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(String(format: "%.2f", hit.score))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(accent.opacity(0.85))
                            }
                            Text(hit.snippet)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.48))
                                .lineSpacing(2.2)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.white.opacity(0.03))
                                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
                        )
                    }
                }
            }
        }
    }

    private var kbStatusTitle: String {
        if knowledge.isBuilding { return "正在重建本地知识库" }
        if knowledge.isLoaded { return "已连接本地知识库" }
        return "尚未构建本地知识库"
    }

    private var kbStatusDetail: String {
        if knowledge.isBuilding {
            return knowledge.buildProgress?.detail ?? "准备扫描工作区…"
        }
        if knowledge.isLoaded, let manifest = knowledge.manifest {
            return "已加载 \(manifest.chunkCount) 个片段，覆盖 \(manifest.documentCount) 个文档、\(manifest.roots.count) 个工作区；使用本机语义向量 + 关键词混合检索。"
        }
        return knowledge.lastBuildError ?? knowledge.loadError ?? "还没有可用索引。点击下方按钮从工作区构建。"
    }

    private var kbStatusColor: Color {
        if knowledge.isBuilding { return Color(hex: "#FFD37A") }
        if knowledge.isLoaded { return Color(hex: "#7CE7B0") }
        return Color(hex: "#FFA6A6")
    }

    private var kbStatusSymbol: String {
        if knowledge.isBuilding { return "arrow.triangle.2.circlepath" }
        if knowledge.isLoaded { return "checkmark.seal.fill" }
        return "exclamationmark.triangle.fill"
    }

    private var kbSizeLabel: String {
        guard let dir = knowledge.indexDirectory else { return "—" }
        let names = ["manifest.json", "chunks.json", "vectors.f32"]
        let total = names.reduce(Int64(0)) { sum, name in
            let path = dir.appendingPathComponent(name).path
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
        if total <= 0 { return "—" }
        return String(format: "%.1f MB", Double(total) / 1_048_576.0)
    }

    private func formatKBDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter.string(from: date)
    }

    private func rootPriorityLabel(_ priority: Float) -> String {
        if priority >= 1.2 { return "核心" }
        if priority >= 1.1 { return "重点" }
        return "工作区"
    }

    private func revealKnowledgeFolder() {
        let url = knowledge.indexDirectory ?? AppPaths.knowledgeDirectory
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(AppPaths.supportDirectory)
        }
    }

    private func runKBTest() {
        let query = kbTestQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            kbSearchNote = "请输入一个想测试的研究问题。"
            kbTestHits = []
            return
        }
        guard knowledge.isLoaded else {
            kbSearchNote = knowledge.loadError ?? "知识库尚未加载。"
            kbTestHits = []
            return
        }
        let hits = knowledge.search(query: query, topK: 5)
        kbTestHits = hits
        if hits.isEmpty {
            kbSearchNote = "没有命中；试试更具体的关键词，或点击上方按钮重建知识库。"
        } else {
            kbSearchNote = "命中 \(hits.count) 条 · 本地检索耗时 \(String(format: "%.3f", knowledge.lastSearchTiming)) 秒"
        }
    }

    // MARK: Appearance tab

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            pageHeader("外观", "一群动态光点汇成的圆球。默认是 FRIDAY 暖琥珀光；也可以一键切回玄墨纯黑，或调成属于你的颜色。")

            SettingsCard {
                HStack(spacing: 18) {
                    OrbPreviewView(palette: palette, glowStrength: settings.glowStrength, particleCount: settings.particleCount)
                        .frame(width: 148, height: 148)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(
                                    RadialGradient(colors: [Color(hex: "#1A1B22"), Color(hex: "#08080B")], center: .center, startRadius: 8, endRadius: 120)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
                        )
                    VStack(alignment: .leading, spacing: 8) {
                        Text("当前主题")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .tracking(1.2)
                            .foregroundStyle(Color.white.opacity(0.38))
                        HStack(spacing: 8) {
                            Text(palette.name)
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .foregroundStyle(Color(hex: "#F8F5EF"))
                            if palette.id == "friday" {
                                Text("默认")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(accent.opacity(0.13)))
                            }
                        }
                        HStack(spacing: 6) {
                            swatch(palette.body, label: "球体")
                            swatch(palette.point, label: "光点")
                            swatch(palette.highlight, label: "高光")
                            swatch(palette.glow, label: "辉光")
                        }
                        Text("把鼠标移到圆球上，光点会向四周散开；说话时它会随着你的声音呼吸。")
                            .font(.system(size: 11.2))
                            .foregroundStyle(Color.white.opacity(0.42))
                            .lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }

            SettingsCard {
                SettingsSectionTitle(title: "主题", subtitle: "点选一个预设，或在下面自由调色。", symbol: "paintpalette")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach(Palette.presets) { preset in
                        themeTile(preset)
                    }
                    themeTile(Palette(
                        id: "custom",
                        name: "自定义",
                        body: palette.body,
                        point: palette.point,
                        highlight: palette.highlight,
                        glow: palette.glow
                    ), custom: true)
                }

                Divider().overlay(Color.white.opacity(0.06))

                VStack(spacing: 9) {
                    colorRow(title: "球体底色", keyPath: \.body, hex: palette.body)
                    colorRow(title: "光点颜色", keyPath: \.point, hex: palette.point)
                    colorRow(title: "辉光颜色", keyPath: \.glow, hex: palette.glow)
                }
                Text("高光会随光点颜色自动提亮；想要纯黑质感，保持深色球体与银白光点即可。")
                    .font(.system(size: 10.8))
                    .foregroundStyle(Color.white.opacity(0.35))
            }

            SettingsCard {
                SettingsSectionTitle(title: "形态与动效", subtitle: "调整大小、密度与漂浮动效。", symbol: "circle.hexagongrid")
                sliderRow(title: "球体大小", value: $store.settings.orbSize, range: 180...340, step: 2, display: "\(Int(settings.orbSize)) pt")
                sliderRow(title: "光点密度", value: Binding(
                    get: { Double(store.settings.particleCount) },
                    set: { store.settings.particleCount = Int($0) }
                ), range: 700...2800, step: 50, display: "\(settings.particleCount) 点")
                sliderRow(title: "辉光强度", value: $store.settings.glowStrength, range: 0.45...1.6, step: 0.01, display: "\(Int(round(settings.glowStrength * 100)))%")
                Divider().overlay(Color.white.opacity(0.06))
                settingToggle(title: "桌面漂浮", subtitle: "圆球会在桌面上缓慢地上下漂浮；打开控制面板时暂停。", isOn: $store.settings.floatingMotion)
                settingToggle(title: "保持在最前", subtitle: "始终显示在其他窗口之上，方便随时看到它。", isOn: $store.settings.alwaysOnTop)
                HStack {
                    Spacer()
                    Button("恢复默认外观") {
                        store.settings.palette = .friday
                        store.settings.particleCount = 1500
                        store.settings.orbSize = 248
                        store.settings.glowStrength = 1.0
                        store.settings.floatingMotion = true
                        store.settings.alwaysOnTop = true
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(accent.opacity(0.9))
                }
            }
        }
    }

    private func swatch(_ hex: String, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8))
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(Color.white.opacity(0.40))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.05)))
    }

    private func themeTile(_ item: Palette, custom: Bool = false) -> some View {
        let selected = settings.palette.id == item.id
        return Button {
            if custom {
                var current = store.settings.palette
                current.id = "custom"
                current.name = "自定义"
                store.settings.palette = current
            } else {
                store.selectPreset(item.id)
            }
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(colors: [Color(hex: item.glow).opacity(0.65), Color(hex: item.body)], center: .topLeading, startRadius: 1, endRadius: 24)
                        )
                    Circle()
                        .fill(Color(hex: item.highlight))
                        .frame(width: 4, height: 4)
                        .offset(x: -7, y: -8)
                    Circle()
                        .fill(Color(hex: item.point))
                        .frame(width: 3, height: 3)
                        .offset(x: 9, y: 3)
                    Circle()
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: "#F2EFE9"))
                    Text(selected ? "当前使用" : "主题")
                        .font(.system(size: 9.5))
                        .foregroundStyle(selected ? accent.opacity(0.95) : Color.white.opacity(0.32))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selected ? accent.opacity(0.09) : Color.white.opacity(0.028))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(selected ? accent.opacity(0.55) : Color.white.opacity(0.07), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func colorRow(title: String, keyPath: WritableKeyPath<Palette, String>, hex: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color(hex: "#EFECE6"))
                .frame(width: 76, alignment: .leading)
            ColorPicker("", selection: colorBinding(keyPath), supportsOpacity: false)
                .labelsHidden()
            Text(hex.uppercased())
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.38))
            Spacer()
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(hex: hex))
                .frame(width: 84, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        }
    }

    private func colorBinding(_ keyPath: WritableKeyPath<Palette, String>) -> Binding<Color> {
        Binding(
            get: { Color(hex: store.settings.palette[keyPath: keyPath]) },
            set: { newValue in
                var palette = store.settings.palette
                palette[keyPath: keyPath] = newValue.hexString()
                palette.id = "custom"
                palette.name = "自定义"
                palette.highlight = mixHex(palette.point, "#FFFFFF", 0.70)
                store.settings.palette = palette
            }
        )
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, display: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color(hex: "#EFECE6"))
                .frame(width: 76, alignment: .leading)
            Slider(value: value, in: range, step: step)
                .tint(accent)
            Text(display)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(accent.opacity(0.9))
                .frame(width: 62, alignment: .trailing)
                .monospacedDigit()
        }
    }

    // MARK: Profile tab

    private var profileTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            pageHeader("个人档案", "来自你的 ChatGPT Classic 记忆摘要与个性化设置。FRIDAY 用它来更懂你。")

            sourceBanner

            SettingsCard {
                SettingsSectionTitle(title: "基本信息", subtitle: "修改后点击“保存档案”，下一次回答立即生效。", symbol: "person.text.rectangle")
                VStack(alignment: .leading, spacing: 6) {
                    Text("昵称")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.42))
                    TextField("你的昵称", text: $profileDraft.name)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Color(hex: "#F4F2ED"))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(fieldBackground)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("身份与研究方向")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.42))
                    TextField("例如：硕士生 · 生态遥感与 GeoAI", text: $profileDraft.occupation, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Color(hex: "#F4F2ED"))
                        .lineLimit(2...4)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(fieldBackground)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("补充说明")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.42))
                    TextField("可选：希望 FRIDAY 额外记住的背景", text: $profileDraft.details, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Color(hex: "#F4F2ED"))
                        .lineLimit(1...3)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(fieldBackground)
                }
            }

            SettingsCard {
                SettingsSectionTitle(title: "长期记忆摘要", subtitle: "每段之间用空行分隔。这些内容会作为背景随对话发送给 DeepSeek。", symbol: "brain.head.profile")
                TextEditor(text: $memoryDraft)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(hex: "#EFECE6"))
                    .lineSpacing(4)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 212)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.black.opacity(0.30))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.075), lineWidth: 1))
                    )
                HStack(spacing: 10) {
                    Button(action: saveProfile) {
                        Text("保存档案")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(hex: "#0A0A0E"))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7.5)
                            .background(Capsule().fill(accent))
                    }
                    .buttonStyle(.plain)

                    Button {
                        syncProfileDraft()
                        profileNotice = "已还原为上次保存的内容。"
                    } label: {
                        Text("还原修改")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7.5)
                            .background(Capsule().fill(Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        showImporter = true
                    } label: {
                        HStack(spacing: 6) {
                            if state.isPerformingImport {
                                ProgressView().progressViewStyle(.circular).controlSize(.mini)
                            } else {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(state.isPerformingImport ? "正在导入…" : "导入 ChatGPT 导出包…")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Color.white.opacity(0.78))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7.5)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isPerformingImport)

                    Spacer(minLength: 0)
                }
                if let notice = profileNotice, !notice.isEmpty {
                    Text(notice)
                        .font(.system(size: 11.2))
                        .foregroundStyle(profileNotice?.contains("失败") == true || profileNotice?.contains("没有") == true ? Color(hex: "#FFB0A8") : Color.white.opacity(0.48))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("支持 ChatGPT 官方导出 .zip、user.json、FRIDAY 档案 .json 或 .txt。官方导出包不含“已保存记忆”，所以带对话时 FRIDAY 会用 DeepSeek 自动提炼一份新的摘要。")
                    .font(.system(size: 10.8))
                    .foregroundStyle(Color.white.opacity(0.34))
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color.black.opacity(0.30))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.075), lineWidth: 1))
    }

    private var sourceBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(accent.opacity(0.12)).frame(width: 34, height: 34)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(profileStore.profile.source.method.contains("导出包") ? "已从 ChatGPT 导出包同步" : "已从 ChatGPT Classic 同步")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color(hex: "#F3F0EA"))
                    Text(syncDateLabel)
                        .font(.system(size: 10.5, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.38))
                }
                Text(profileStore.profile.source.method.isEmpty ? "ChatGPT Classic 设置 → 记忆 → 记忆摘要；设置 → 个性化" : profileStore.profile.source.method)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text("档案只保存在本机；对话时必要的摘要会作为系统提示发送给 DeepSeek。读取过程没有修改 ChatGPT Classic 的任何设置。")
                    .font(.system(size: 10.8))
                    .foregroundStyle(Color.white.opacity(0.34))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(accent.opacity(0.065))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(accent.opacity(0.20), lineWidth: 1))
        )
    }

    private var syncDateLabel: String {
        let raw = profileStore.profile.source.syncedAt
        guard !raw.isEmpty else { return "" }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "yyyy年M月d日"
            return f.string(from: date)
        }
        return String(raw.prefix(10))
    }

    private func syncProfileDraft() {
        let profile = profileStore.profile
        profileDraft = profile
        memoryDraft = profile.memorySummary.joined(separator: "\n\n")
    }

    private func saveProfile() {
        var updated = profileDraft
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.occupation = updated.occupation.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.details = updated.details.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.memorySummary = memoryDraft
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { line in
                let cleaned = line.replacingOccurrences(of: #"^\d+[\.、\)]\s*"#, with: "", options: .regularExpression)
                return cleaned.replacingOccurrences(of: #"^[\-\*•·]\s*"#, with: "", options: .regularExpression)
            }
        if updated.source.method.isEmpty {
            updated.source.method = "ChatGPT Classic 设置 → 记忆 → 记忆摘要"
        }
        updated.source.syncedAt = ISO8601DateFormatter().string(from: Date())
        profileStore.update(updated)
        profileDraft = updated
        profileNotice = "已保存档案。下一次回答会使用更新后的内容。"
    }

    // MARK: About tab

    private var aboutTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 10) {
                OrbGlyph(palette: palette, size: 92)
                Text("FRIDAY")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(hex: "#F8F5EF"))
                Text("常驻桌面的 FRIDAY 科研助理")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.50))
                Text("v\(appVersion) · macOS 14+ · Apple Silicon")
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.30))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)

            SettingsCard {
                SettingsSectionTitle(title: "它能做什么", symbol: "sparkles")
                aboutLine("waveform", "持续聆听与精准转写：Apple Speech 实时显示与断句，内置 Whisper large-v3-turbo 在本机（Metal）重新识别中英文混说、科研术语与标点，再交给 DeepSeek。")
                aboutLine("bolt.horizontal.circle", "流式回应：回答边生成边显示字幕，并按句朗读，尽量缩短等待。")
                aboutLine("books.vertical", "本地科研知识库：从 HighLight、机器学习与 my_research 提取文档，用本机语义向量 + 关键词检索，回答时自动引用来源。")
                aboutLine("person.wave.2", "FRIDAY 形象与声音：默认使用 Kokoro v1.1-zh 本地神经语音的“沉稳女声”预设（另含沉稳男声、低沉男声与 MeloTTS 女声，全部离线）；支持在“声音”页试听、微调语速/音高/温暖均衡器，并导入 sherpa-onnx 兼容的自定义模型（VITS / Piper / MeloTTS / Kokoro）；未启用或引擎不可用时回退到系统声音 Tingting / Moira。")
                aboutLine("circle.circle", "动态光点球：桌面漂浮、声波呼吸、鼠标靠近时散开；FRIDAY 暖琥珀默认主题可自由调色。")
                aboutLine("person.crop.circle", "懂你的背景：已从 ChatGPT Classic 读取记忆摘要与表达偏好；支持导入官方导出包更新。")
                aboutLine("lock.shield", "本地优先：档案与密钥只存本机；密钥在 macOS 钥匙串中，不写入日志。")
            }

            SettingsCard {
                SettingsSectionTitle(title: "快捷键与手势", symbol: "keyboard")
                aboutLine("keyboard", "⌃⌥Space：开始 / 暂停聆听；回答过程中按下可打断。")
                aboutLine("cursorarrow.click", "单击圆球：打开控制面板；拖动：移动位置。")
                aboutLine("cursorarrow.click.2", "双击圆球：打断当前回答并继续聆听。")
                aboutLine("cursorarrow", "右键圆球：暂停、打断、设置或退出；菜单栏图标也有同样入口。")
            }

            SettingsCard {
                SettingsSectionTitle(title: "隐私", symbol: "hand.raised")
                Text("FRIDAY 不会长期保存你的语音。语音识别分两步：Apple Speech 负责实时显示与句子结束检测（默认在线识别；开启“优先本机识别（离线）”后音频留在本机）；开启“精准转写”时，当前这句话的音频会短暂写入本机临时目录，由内置 Whisper large-v3-turbo 在本机（Metal）重新识别，完成后立即删除临时文件，不上传。对话文本、必要的个人档案摘要，以及本地知识库检索命中的片段会发送到 DeepSeek API 生成回答。朗读默认在本机由 Kokoro / MeloTTS 神经语音合成；导入的自定义语音模型同样在本机推理。知识库原始文件不会上传，索引保存在本机；DeepSeek API Key 保存在 macOS 登录钥匙串，日志中只记录事件与字符数，不记录密钥、语音或对话正文。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsCard {
                SettingsSectionTitle(title: "开源灵感与致谢", subtitle: "以下项目的公开思路启发了 FRIDAY 的交互与视觉；本应用为原创 Swift / Metal 实现，未直接复制其代码。", symbol: "heart")
                creditRow("Galaxy Shader Orbs", "mattjss/Galaxy_Shader_Orbs", "粒子球在聚合与散开之间变形、接近鼠标时产生排斥与辉光。", "https://github.com/mattjss/Galaxy_Shader_Orbs")
                creditRow("Particle Universe · 5000", "Ran-git-hub/particle-sphere-3d", "Fibonacci 球面分布、加色混合、声波驱动粒子的参数化思路。", "https://github.com/Ran-git-hub/particle-sphere-3d")
                creditRow("Poke Desktop", "hummusonrails/poke-desktop", "原生 macOS 菜单栏 + SFSpeechRecognizer + 系统语音的语音助手架构参考。", "https://github.com/hummusonrails/poke-desktop")
                creditRow("VoiceInk", "Beingpax/VoiceInk", "开源 macOS 语音输入应用，对本地语音工作流与权限引导的参考。", "https://github.com/Beingpax/VoiceInk")
                creditRow("Whisper · whisper.cpp", "ggml-org/whisper.cpp", "开源 MIT 本地语音识别（large-v3-turbo，Metal 加速）；FRIDAY 的精准转写用它在句子结束后重新识别中英文与标点。", "https://github.com/ggml-org/whisper.cpp")
                creditRow("Kokoro", "hexgrad/Kokoro-82M-v1.1-zh", "开源 Apache-2.0 中英神经语音模型，提供 103 个音色；FRIDAY 默认的沉稳女声/男声预设来自它。", "https://huggingface.co/hexgrad/Kokoro-82M-v1.1-zh")
                creditRow("MeloTTS", "myshell-ai/MeloTTS", "开源多语言神经语音模型（MIT），内置的温暖女声由它在 sherpa-onnx 上推理。", "https://github.com/myshell-ai/MeloTTS")
                creditRow("sherpa-onnx", "k2-fsa/sherpa-onnx", "开源本地语音推理框架（Apache-2.0），以自带二进制方式驱动 MeloTTS，无需联网。", "https://github.com/k2-fsa/sherpa-onnx")
            }

            HStack(spacing: 12) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.logURL])
                } label: {
                    Label("打开日志", systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.70))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.white.opacity(0.065)))
                }
                .buttonStyle(.plain)
                Button {
                    NSWorkspace.shared.open(AppPaths.supportDirectory)
                } label: {
                    Label("打开配置文件夹", systemImage: "folder")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.70))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.white.opacity(0.065)))
                }
                .buttonStyle(.plain)
                Spacer()
                Text("用 Swift、Metal、Speech、NaturalLanguage 与 DeepSeek 构建")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.28))
            }
        }
    }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.3.0"
    }

    private func aboutLine(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(accent.opacity(0.88))
                .frame(width: 18, height: 16)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.62))
                .lineSpacing(2.8)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func creditRow(_ name: String, _ repo: String, _ note: String, _ urlString: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(accent.opacity(0.75)).frame(width: 5, height: 5).padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let url = URL(string: urlString) {
                        Link(name, destination: url)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accent.opacity(0.95))
                    } else {
                        Text(name).font(.system(size: 12, weight: .semibold))
                    }
                    Text(repo)
                        .font(.system(size: 10.2, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.32))
                }
                Text(note)
                    .font(.system(size: 11.2))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .lineSpacing(2.2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Settings window controller

final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let state: AppState

    init(state: AppState, store: SettingsStore, profileStore: ProfileStore) {
        self.state = state
        let root = SettingsView()
            .environmentObject(state)
            .environmentObject(store)
            .environmentObject(profileStore)
        let hosting = NSHostingController(rootView: root)
        window = NSWindow(contentViewController: hosting)
        super.init()
        window.title = "FRIDAY 设置"
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.031, green: 0.031, blue: 0.043, alpha: 1.0)
        window.hasShadow = true
        window.delegate = self
        window.setContentSize(NSSize(width: 860, height: 610))
        window.center()
        window.collectionBehavior = [.managed, .fullScreenAuxiliary]
    }

    func show(tab: SettingsTab? = nil) {
        if let tab { state.requestedSettingsTab = tab }
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        Log.info("settings window closed")
    }
}
