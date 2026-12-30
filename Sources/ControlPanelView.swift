import AppKit
import SwiftUI

extension Notification.Name {
    static let fridayFocusComposer = Notification.Name("com.brinley.friday.focusComposer")
}

// MARK: - Small orb glyph used across the UI

struct OrbGlyph: View {
    let palette: Palette
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(hex: palette.glow).opacity(0.24),
                            Color(hex: palette.body).opacity(0.98),
                            Color.black.opacity(0.98)
                        ],
                        center: UnitPoint(x: 0.42, y: 0.36),
                        startRadius: 0,
                        endRadius: size * 0.58
                    )
                )
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [Color(hex: palette.highlight).opacity(0.55), Color(hex: palette.point).opacity(0.12), Color(hex: palette.glow).opacity(0.38)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: max(0.8, size * 0.035)
                )
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(hex: palette.highlight).opacity(0.35), Color.clear],
                        center: UnitPoint(x: 0.35, y: 0.28),
                        startRadius: 0, endRadius: size * 0.36
                    )
                )
                .padding(size * 0.16)
            Canvas { context, canvasSize in
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let radius = canvasSize.width * 0.42
                let pointColor = Color(hex: palette.point)
                let highlight = Color(hex: palette.highlight)
                let glow = Color(hex: palette.glow)
                for i in 0..<34 {
                    let f = Double(i)
                    let theta = f * 2.39996323
                    let y = 1 - 2 * (f + 0.5) / 34.0
                    let r = sqrt(max(0, 1 - y * y))
                    let x = cos(theta) * r
                    let z = sin(theta) * r
                    let front = (y + 1) / 2
                    let px = center.x + CGFloat(x) * radius * 0.92
                    let py = center.y - CGFloat(y) * radius * 0.92
                    let dot = max(1.0, size * (0.018 + 0.022 * front))
                    let rect = CGRect(x: px - dot / 2, y: py - dot / 2, width: dot, height: dot)
                    let color = (i % 3 == 0 ? highlight : (i % 5 == 0 ? glow : pointColor)).opacity(0.35 + 0.55 * front)
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                    _ = z
                }
                // A thin tilted ring of brighter motes.
                for i in 0..<10 {
                    let a = Double(i) / 10.0 * .pi * 2 + 0.4
                    let rx = radius * 1.04
                    let ry = radius * 0.30
                    let px = center.x + CGFloat(cos(a) * rx)
                    let py = center.y + CGFloat(sin(a) * ry) + radius * 0.05
                    let dot = max(1.3, size * 0.027)
                    let rect = CGRect(x: px - dot / 2, y: py - dot / 2, width: dot, height: dot)
                    context.fill(Path(ellipseIn: rect), with: .color(glow.opacity(0.72)))
                }
            }
            .padding(size * 0.02)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Level bars

struct LevelBars: View {
    let level: Float
    let active: Bool
    let accent: Color

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(0..<5, id: \.self) { index in
                let pattern: [Float] = [0.55, 0.95, 0.72, 1.0, 0.6]
                let base: Float = active ? 3.0 : 2.5
                let maxExtra: Float = active ? 12.0 : 0
                let height = base + maxExtra * max(0.05, level) * pattern[index]
                Capsule()
                    .fill(accent.opacity(active ? 0.9 : 0.35))
                    .frame(width: 2.6, height: CGFloat(height))
            }
        }
        .frame(width: 22, height: 16)
        .animation(.easeOut(duration: 0.10), value: level)
        .animation(.easeOut(duration: 0.2), value: active)
    }
}

// MARK: - Transcript rows

private struct PanelMessageRow: View {
    let item: TranscriptItem
    let accent: Color
    let palette: Palette

    var body: some View {
        switch item.role {
        case .user:
            HStack {
                Spacer(minLength: 44)
                Text(item.text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color(hex: "#F2F0EB"))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(Color(hex: palette.point).opacity(0.16))
                            .overlay(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .strokeBorder(Color(hex: palette.point).opacity(0.22), lineWidth: 1)
                            )
                    )
            }

        case .assistant:
            HStack(alignment: .top, spacing: 9) {
                OrbGlyph(palette: palette, size: 22)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.isStreaming && item.text == "正在思考…" ? "正在思考…" : item.text)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color(hex: "#F2F0EB").opacity(0.95))
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if item.isStreaming && item.text != "正在思考…" {
                        Text("生成中…")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.white.opacity(0.35))
                    }
                    if !item.sources.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "books.vertical.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(item.sources.joined(separator: " · "))
                                .font(.system(size: 10, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundStyle(accent.opacity(0.72))
                        .padding(.top, 1)
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color.white.opacity(0.045))
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
            )

        case .error:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: "#FF8E8E"))
                    .padding(.top, 2)
                Text(item.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(hex: "#FFD9D9"))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(hex: "#FF5E5E").opacity(0.11))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color(hex: "#FF8E8E").opacity(0.22), lineWidth: 1)
                    )
            )

        case .system:
            Text(item.text)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
        }
    }
}

// MARK: - Main panel view

struct ControlPanelView: View {
    @ObservedObject var state: AppState
    @ObservedObject var store: SettingsStore
    @ObservedObject private var knowledge = KnowledgeBase.shared
    var onOpenSettings: () -> Void
    var onClose: () -> Void

    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    private var palette: Palette { store.settings.palette }
    private var accent: Color { Color(hex: palette.point) }
    private var glow: Color { Color(hex: palette.glow) }
    private var dark: Color { Color(hex: palette.body) }

    private var primaryActionTitle: String {
        switch state.phase {
        case .thinking, .speaking: return "打断"
        case .listening: return "暂停聆听"
        case .paused: return "开始聆听"
        }
    }

    private var primaryActionSymbol: String {
        switch state.phase {
        case .thinking, .speaking: return "stop.fill"
        case .listening: return "pause.fill"
        case .paused: return "mic.fill"
        }
    }

    var body: some View {
        ZStack {
            panelBackground
            VStack(spacing: 0) {
                header
                if state.hasPermissionIssue && state.permissionNotice != nil {
                    permissionBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 2)
                        .padding(.bottom, 8)
                }
                transcriptArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                composer
            }
        }
        .frame(width: 372, height: 524)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.20), Color.white.opacity(0.055), accent.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1
                )
        )
        .padding(12)
        .onExitCommand(perform: onClose)
        .onAppear {
            focusComposer(after: 0.20)
            focusComposer(after: 0.65)
        }
        .onReceive(NotificationCenter.default.publisher(for: .fridayFocusComposer)) { _ in
            focusComposer(after: 0.05)
        }
        .onChange(of: inputFocused) { _, focused in
            Log.info("composer focus=\(focused)")
        }
    }

    private func focusComposer(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            inputFocused = true
        }
    }

    private var panelBackground: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: "#111117"), Color(hex: "#08080C")], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [glow.opacity(0.16), .clear], center: .topTrailing, startRadius: 10, endRadius: 340)
            RadialGradient(colors: [accent.opacity(0.07), .clear], center: .bottomLeading, startRadius: 10, endRadius: 300)
        }
        .shadow(color: .black.opacity(0.55), radius: 22, x: 0, y: 12)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                OrbGlyph(palette: palette, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("FRIDAY")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(hex: "#F6F3ED"))
                    Text(panelSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.42))
                }
                Spacer()
                statusPill
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("收起面板（Esc）")
            }
            HStack(spacing: 8) {
                controlButton(title: primaryActionTitle, symbol: primaryActionSymbol, prominent: true) {
                    switch state.phase {
                    case .thinking, .speaking: state.bargeIn()
                    case .listening: state.setListeningEnabled(false)
                    case .paused: state.setListeningEnabled(true)
                    }
                }
                controlButton(title: "设置", symbol: "slider.horizontal.3", prominent: false) {
                    onOpenSettings()
                }
                Spacer(minLength: 0)
                LevelBars(level: state.microphoneLevel, active: state.phase == .listening, accent: accent)
                    .padding(.trailing, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
                .shadow(color: statusColor.opacity(0.8), radius: 3)
            Text(state.phaseSummary)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.72))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.065)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var statusColor: Color {
        switch state.phase {
        case .listening: return Color(hex: "#7CE7B0")
        case .thinking: return Color(hex: "#FFD37A")
        case .speaking: return Color(hex: "#8EC5FF")
        case .paused: return Color.white.opacity(0.38)
        }
    }

    private var panelSubtitle: String {
        if store.settings.useKnowledgeBase, knowledge.isLoaded {
            return "科研助理 · 知识库 \((knowledge.manifest?.chunkCount ?? 0)) 片段"
        }
        return "科研助理 · 桌面语音伙伴"
    }

    private func controlButton(title: String, symbol: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(prominent ? Color(hex: "#0B0B0F") : Color.white.opacity(0.80))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(prominent ? accent : Color.white.opacity(0.075))
                    .overlay(Capsule().strokeBorder(prominent ? Color.clear : Color.white.opacity(0.10), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    private var permissionBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: "#FFD37A"))
                .padding(.top, 1)
            Text(state.permissionNotice ?? "需要授予麦克风与语音识别权限。")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(hex: "#F3E7CE"))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("授权") { state.openPermissionSettings() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(hex: "#FFD37A").opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(hex: "#FFD37A").opacity(0.22), lineWidth: 1))
        )
    }

    private var transcriptArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if state.transcript.isEmpty {
                        emptyState
                    } else {
                        ForEach(state.transcript) { item in
                            PanelMessageRow(item: item, accent: accent, palette: palette)
                                .id(item.id)
                        }
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.hidden)
            .onChange(of: state.transcript) { _, _ in
                DispatchQueue.main.async {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            OrbGlyph(palette: palette, size: 74)
                .padding(.top, 18)
            Text("FRIDAY 在，听你说。")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color(hex: "#F2EFE9").opacity(0.9))
            Text("直接开口，或在这里输入研究、文献、实验的问题。\n回答会参考你的本地知识库，并以字幕和语音呈现。")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.42))
                .multilineTextAlignment(.center)
                .lineSpacing(3)
            VStack(spacing: 7) {
                suggestion("帮我梳理欧亚草地制图目前最该推进的实验")
                suggestion("在本地知识库里找一下空间分块交叉验证的做法")
                suggestion("根据我的研究计划，给今天列三个可执行任务")
            }
            .padding(.top, 4)
        }
        .padding(.bottom, 8)
    }

    private func suggestion(_ text: String) -> some View {
        Button {
            state.sendTypedMessage(text)
        } label: {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.72))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.055)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var composer: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "text.cursor")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.35))
                    TextField("问研究、文献、实验或日程…", text: $draft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Color(hex: "#F4F2ED"))
                        .focused($inputFocused)
                        .onSubmit(sendDraft)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.065))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                )
                Button(action: sendDraft) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(canSend ? Color(hex: "#0B0B0F") : Color.white.opacity(0.35))
                        .frame(width: 36, height: 36)
                        .background(
                            Circle()
                                .fill(canSend ? accent : Color.white.opacity(0.07))
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
            HStack {
                Text("⌃⌥Space 开始 / 暂停聆听 · 双击圆球打断回答")
                    .font(.system(size: 9.8))
                    .foregroundStyle(Color.white.opacity(0.28))
                Spacer()
                Text(store.settings.model.replacingOccurrences(of: "deepseek-", with: "DeepSeek "))
                    .font(.system(size: 9.8, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.30))
            }
            .padding(.horizontal, 2)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(
            LinearGradient(colors: [Color.clear, Color.black.opacity(0.22)], startPoint: .top, endPoint: .bottom)
        )
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        state.sendTypedMessage(text)
        inputFocused = true
    }
}

// MARK: - Panel controller

final class ControlPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class PanelController: NSObject, NSWindowDelegate {
    private let panel: ControlPanel
    private let state: AppState
    private let store: SettingsStore
    private var hosting: NSHostingView<ControlPanelView>?
    private(set) var isOpen = false

    var onOpenSettings: (() -> Void)?
    var orbFrameProvider: (() -> NSRect)?
    var onVisibilityChanged: ((Bool) -> Void)?

    init(state: AppState, store: SettingsStore) {
        self.state = state
        self.store = store
        panel = ControlPanel(
            contentRect: NSRect(x: 0, y: 0, width: 396, height: 548),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.delegate = self
    }

    func toggle() {
        if isOpen { close() } else { show() }
    }

    func show() {
        guard !isOpen else {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        if hosting == nil {
            let view = ControlPanelView(
                state: state,
                store: store,
                onOpenSettings: { [weak self] in
                    self?.onOpenSettings?()
                },
                onClose: { [weak self] in self?.close() }
            )
            let h = NSHostingView(rootView: view)
            h.wantsLayer = true
            h.layer?.backgroundColor = NSColor.clear.cgColor
            panel.contentView = h
            hosting = h
        }
        let size = NSSize(width: 396, height: 548)
        panel.setContentSize(size)
        let origin = originFor(size: size)
        panel.setFrameOrigin(origin)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        isOpen = true
        state.setPanelOpen(true)
        onVisibilityChanged?(true)
        if let hosting { panel.makeFirstResponder(hosting) }
        Log.info("control panel opened (key=\(panel.isKeyWindow))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NotificationCenter.default.post(name: .fridayFocusComposer, object: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            NotificationCenter.default.post(name: .fridayFocusComposer, object: nil)
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        panel.orderOut(nil)
        state.setPanelOpen(false)
        onVisibilityChanged?(false)
        Log.info("control panel closed")
    }

    private func originFor(size: NSSize) -> NSPoint {
        let orb = orbFrameProvider?() ?? NSRect(x: 0, y: 0, width: 248, height: 248)
        let screen = NSScreen.screens.first { $0.frame.intersects(orb) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = orb.minX - size.width + 22
        if x < visible.minX + 8 {
            x = orb.maxX - 22
        }
        x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
        var y = orb.midY - size.height * 0.58
        y = max(visible.minY + 8, min(y, visible.maxY - size.height - 8))
        return NSPoint(x: round(x), y: round(y))
    }
}
