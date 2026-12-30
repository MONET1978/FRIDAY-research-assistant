import AppKit
import QuartzCore

final class OrbPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class OrbWindowController {
    let panel: OrbPanel
    let orbView: OrbMetalView

    var onTogglePanel: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onPositionChanged: (() -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?

    private var anchor: NSPoint
    private var motionTimer: Timer?
    private var motionStart = CACurrentMediaTime()
    private var motionPaused = false
    private var isDragging = false
    private var settings: AppSettings

    private static let motionInterval: TimeInterval = 1.0 / 24.0

    init(settings: AppSettings) {
        self.settings = settings
        let size = CGFloat(settings.orbSize)
        let initialFrame = NSRect(x: 0, y: 0, width: size, height: size)
        panel = OrbPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        orbView = OrbMetalView(frame: initialFrame)
        orbView.autoresizingMask = [.width, .height]

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.level = settings.alwaysOnTop ? .floating : .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.acceptsMouseMovedEvents = true
        panel.isRestorable = false
        panel.contentView = orbView

        anchor = Self.restoreAnchor(size: size) ?? Self.defaultAnchor(size: size)
        anchor = clampOrigin(anchor, size: CGSize(width: size, height: size))
        panel.setFrameOrigin(anchor)

        orbView.onClick = { [weak self] in self?.onTogglePanel?() }
        orbView.onDoubleClick = { [weak self] in self?.onDoubleClick?() }
        orbView.onRightClick = { [weak self] event in self?.onRightClick?(event) }
        orbView.onDragBegan = { [weak self] in
            guard let self else { return }
            self.isDragging = true
            self.onDragStateChanged?(true)
        }
        orbView.onDragMoved = { [weak self] origin in
            guard let self else { return }
            self.anchor = origin
            self.onPositionChanged?()
        }
        orbView.onDragEnded = { [weak self] origin in
            guard let self else { return }
            self.isDragging = false
            let clamped = self.clampOrigin(origin, size: self.panel.frame.size)
            self.panel.setFrameOrigin(clamped)
            self.anchor = clamped
            self.saveAnchor()
            self.motionStart = CACurrentMediaTime()
            self.onDragStateChanged?(false)
            self.onPositionChanged?()
        }
        if settings.floatingMotion {
            startMotion(resetPhase: false)
        }
    }

    deinit {
        motionTimer?.invalidate()
    }

    func currentFrame() -> NSRect {
        panel.frame
    }

    // MARK: Settings

    func apply(settings newSettings: AppSettings) {
        let old = settings
        settings = newSettings

        if abs(CGFloat(newSettings.orbSize) - panel.frame.size.width) > 0.5 && !isDragging {
            resizeOrb(to: CGFloat(newSettings.orbSize))
        }
        panel.level = newSettings.alwaysOnTop ? .floating : .normal
        if newSettings.floatingMotion {
            if old.floatingMotion == false || motionPaused {
                // Start only when motion should actually run.
                if !motionPaused { startMotion(resetPhase: true) }
            }
        } else {
            stopMotion()
            snapToAnchor()
        }
        if newSettings.alwaysOnTop == false && !motionPaused && newSettings.floatingMotion {
            startMotion(resetPhase: false)
        }
    }

    func setMotionPaused(_ paused: Bool) {
        guard motionPaused != paused else { return }
        motionPaused = paused
        if paused {
            stopMotion()
            snapToAnchor()
        } else if settings.floatingMotion {
            snapToAnchor()
            motionStart = CACurrentMediaTime()
            startMotion(resetPhase: false)
        }
    }

    private func resizeOrb(to newSize: CGFloat) {
        let oldFrame = panel.frame
        let center = NSPoint(x: oldFrame.midX, y: oldFrame.midY)
        let size = NSSize(width: newSize, height: newSize)
        let origin = clampOrigin(NSPoint(x: center.x - newSize / 2, y: center.y - newSize / 2), size: size)
        anchor = origin
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        saveAnchor()
        onPositionChanged?()
    }

    // MARK: Motion

    private func startMotion(resetPhase: Bool) {
        if resetPhase { motionStart = CACurrentMediaTime() }
        guard motionTimer == nil else { return }
        let timer = Timer(timeInterval: Self.motionInterval, repeats: true) { [weak self] _ in
            self?.tickMotion()
        }
        RunLoop.main.add(timer, forMode: .common)
        motionTimer = timer
    }

    private func stopMotion() {
        motionTimer?.invalidate()
        motionTimer = nil
    }

    private func tickMotion() {
        guard !isDragging, !motionPaused, settings.floatingMotion else { return }
        let t = CACurrentMediaTime() - motionStart
        let dx = CGFloat(sin(t * 0.52)) * 5.0
        let dy = CGFloat(sin(t * 0.37 + 1.1)) * 3.8
        let desired = clampOrigin(NSPoint(x: anchor.x + dx, y: anchor.y + dy), size: panel.frame.size)
        let current = panel.frame.origin
        if abs(desired.x - current.x) > 0.15 || abs(desired.y - current.y) > 0.15 {
            panel.setFrameOrigin(desired)
            onPositionChanged?()
        }
    }

    private func snapToAnchor() {
        guard !isDragging else { return }
        let target = clampOrigin(anchor, size: panel.frame.size)
        if abs(panel.frame.origin.x - target.x) > 0.1 || abs(panel.frame.origin.y - target.y) > 0.1 {
            panel.setFrameOrigin(target)
            onPositionChanged?()
        }
    }

    // MARK: Geometry

    private func clampOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let proposed = NSRect(origin: origin, size: size)
        var bestScreen: NSScreen?
        var bestArea: CGFloat = -1
        for screen in NSScreen.screens {
            let intersection = screen.frame.intersection(proposed)
            let area = intersection.isNull ? 0 : intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestScreen = screen
            }
        }
        let screen = (bestArea > 0 ? bestScreen : nil) ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return origin }
        let minX = visible.minX + 2
        let maxX = max(minX, visible.maxX - size.width - 2)
        let minY = visible.minY + 2
        let maxY = max(minY, visible.maxY - size.height - 2)
        return NSPoint(x: round(max(minX, min(origin.x, maxX))), y: round(max(minY, min(origin.y, maxY))))
    }

    private static func defaultAnchor(size: CGFloat) -> NSPoint {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: visible.maxX - size - 46, y: visible.minY + 100)
    }

    private static func restoreAnchor(size: CGFloat) -> NSPoint? {
        guard let raw = UserDefaults.standard.string(forKey: AppPaths.windowDefaultsKey) else { return nil }
        let parts = raw.split(separator: ",")
        guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else { return nil }
        return NSPoint(x: x, y: y)
    }

    func saveAnchor() {
        UserDefaults.standard.set("\(anchor.x),\(anchor.y)", forKey: AppPaths.windowDefaultsKey)
    }
}
