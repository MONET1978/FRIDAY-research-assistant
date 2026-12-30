import AppKit
import SwiftUI

struct BubbleView: View {
    let bubble: BubbleState
    let palette: Palette
    let phase: OrbPhase

    private var accent: Color {
        switch bubble.role {
        case .user: return Color(hex: palette.point)
        case .assistant: return Color(hex: palette.highlight)
        case .error: return Color(hex: "#FF8E8E")
        case .system: return Color(hex: palette.glow)
        }
    }

    private var glow: Color {
        bubble.role == .error ? Color(hex: "#FF6B6B") : Color(hex: palette.glow)
    }

    private var title: String {
        switch bubble.role {
        case .user: return "你"
        case .assistant: return "FRIDAY · 科研助理"
        case .error: return "提示"
        case .system: return "FRIDAY"
        }
    }

    private var statusText: String {
        if bubble.streaming {
            return bubble.role == .user ? "聆听中" : "生成中"
        }
        return phase == .speaking ? "正在朗读" : ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
                    .shadow(color: accent.opacity(0.9), radius: 4)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .tracking(1.35)
                    .foregroundStyle(accent.opacity(0.92))
                Spacer(minLength: 12)
                if bubble.streaming {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                        .tint(accent.opacity(0.9))
                } else if !statusText.isEmpty {
                    Text(statusText)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.42))
                }
            }

            Text(bubble.text)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(Color(hex: "#F3F1EC").opacity(0.96))
                .lineSpacing(4)
                .multilineTextAlignment(.leading)
                .lineLimit(bubble.role == .error || bubble.role == .system ? 8 : 7)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if !bubble.sources.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "books.vertical.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text("参考 " + bubble.sources.joined(separator: " · "))
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(accent.opacity(0.62))
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 13)
        .frame(width: 392, alignment: .leading)
        .background(cardBackground)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(LinearGradient(colors: [accent.opacity(0.95), accent.opacity(0.2)], startPoint: .top, endPoint: .bottom))
                .frame(width: 2.5)
                .padding(.vertical, 15)
                .offset(x: 1)
        }
        .padding(14)
        .environment(\.colorScheme, .dark)
    }

    private var cardBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: "#16161E").opacity(0.94), Color(hex: "#09090D").opacity(0.93)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(
                    RadialGradient(
                        colors: [glow.opacity(0.17), Color.clear],
                        center: .topLeading, startRadius: 2, endRadius: 260
                    )
                )
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.22), Color.white.opacity(0.05), Color.white.opacity(0.10)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: Color.black.opacity(0.42), radius: 16, x: 0, y: 9)
    }
}

// MARK: - Bubble window

final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class BubbleWindowController {
    private let panel: BubblePanel
    private var hosting: NSHostingView<BubbleView>?
    private var currentBubble: BubbleState?
    private var palette: Palette = .obsidian
    private var phase: OrbPhase = .paused
    private var enabled = true
    private var lastSize: CGSize = CGSize(width: 420, height: 120)
    private var hideGeneration = 0
    var orbFrameProvider: (() -> NSRect)?

    init() {
        panel = BubblePanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if !enabled {
            hide()
        }
    }

    func update(bubble: BubbleState?, palette: Palette, phase: OrbPhase) {
        self.palette = palette
        self.phase = phase
        currentBubble = bubble
        guard enabled else {
            hide()
            return
        }
        guard let bubble else {
            hide()
            return
        }
        let trimmed = bubble.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hide()
            return
        }
        hideGeneration += 1
        let view = BubbleView(bubble: bubble, palette: palette, phase: phase)
        if let hosting {
            hosting.rootView = view
        } else {
            let h = NSHostingView(rootView: view)
            h.wantsLayer = true
            h.layer?.backgroundColor = NSColor.clear.cgColor
            panel.contentView = h
            hosting = h
        }
        guard let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        var size = hosting.fittingSize
        if size.width < 100 || size.height < 40 { size = CGSize(width: 420, height: 120) }
        size.width = ceil(size.width)
        size.height = ceil(size.height)
        lastSize = size
        panel.setFrame(frameFor(size: size), display: true)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    /// Repositions the bubble while still visible (orb drift or drag).
    func reposition() {
        guard panel.isVisible else { return }
        panel.setFrame(frameFor(size: lastSize), display: true)
    }

    private func hide() {
        hideGeneration += 1
        guard panel.isVisible else { return }
        let gen = hideGeneration
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.hideGeneration == gen else { return }
            self.panel.orderOut(nil)
        })
    }

    private func frameFor(size: CGSize) -> NSRect {
        let orb = orbFrameProvider?() ?? NSRect(x: 0, y: 0, width: 248, height: 248)
        let screen = NSScreen.screens.first { $0.frame.intersects(orb) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = orb.midX - size.width / 2
        var y = orb.maxY - 6
        if y + size.height > visible.maxY - 8 {
            // Not enough room above the orb: place the bubble below it.
            y = orb.minY - size.height + 6
        }
        if y < visible.minY + 8 { y = visible.minY + 8 }
        x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
        return NSRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }
}
