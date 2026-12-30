import AppKit
import Carbon
import Combine
import SwiftUI

// MARK: - Global hotkey (Carbon)

private func aetherHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return noErr }
    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    manager.fire()
    return noErr
}

final class HotKeyManager {
    var onHotKey: (() -> Void)?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private(set) var isRegistered = false

    @discardableResult
    func register() -> Bool {
        guard !isRegistered else { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            aetherHotKeyHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
        guard installStatus == noErr else {
            Log.warn("global hotkey handler install failed: \(installStatus)")
            return false
        }
        let hotKeyID = EventHotKeyID(signature: OSType(0x41455448), id: 1) // 'AETH'
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(controlKey | optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr else {
            Log.warn("global hotkey register failed: \(registerStatus)")
            if let handlerRef { RemoveEventHandler(handlerRef) }
            handlerRef = nil
            return false
        }
        isRegistered = true
        Log.info("global hotkey registered: ⌃⌥Space")
        return true
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil
        handlerRef = nil
        isRegistered = false
    }

    deinit { unregister() }

    fileprivate func fire() {
        DispatchQueue.main.async { [weak self] in self?.onHotKey?() }
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var settingsStore: SettingsStore!
    private var profileStore: ProfileStore!
    private var state: AppState!
    private var orbController: OrbWindowController!
    private var bubbleController: BubbleWindowController!
    private var panelController: PanelController!
    private var settingsController: SettingsWindowController!
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var hotKeyManager: HotKeyManager?
    private var pendingDeepLinks: [URL] = []

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        settingsStore = SettingsStore()
        profileStore = ProfileStore()
        state = AppState(settingsStore: settingsStore, profileStore: profileStore)

        orbController = OrbWindowController(settings: settingsStore.settings)
        bubbleController = BubbleWindowController()
        bubbleController.orbFrameProvider = { [weak self] in self?.orbController.currentFrame() ?? .zero }

        panelController = PanelController(state: state, store: settingsStore)
        panelController.orbFrameProvider = { [weak self] in self?.orbController.currentFrame() ?? .zero }
        panelController.onOpenSettings = { [weak self] in
            self?.panelController.close()
            self?.showSettings()
        }
        panelController.onVisibilityChanged = { [weak self] open in
            self?.orbController.setMotionPaused(open)
        }

        settingsController = SettingsWindowController(state: state, store: settingsStore, profileStore: profileStore)

        state.orbView = orbController.orbView
        state.onStateChanged = { [weak self] in self?.handleStateChanged() }
        state.onBubbleUpdate = { [weak self] bubble in self?.handleBubbleUpdate(bubble) }
        state.onSettingsChange = { [weak self] settings in self?.applySettings(settings) }

        orbController.onTogglePanel = { [weak self] in self?.panelController.toggle() }
        orbController.onDoubleClick = { [weak self] in self?.state.bargeIn() }
        orbController.onRightClick = { [weak self] event in self?.showContextMenu(event) }
        orbController.onPositionChanged = { [weak self] in self?.bubbleController.reposition() }

        setupStatusItem()
        setupHotKey()

        orbController.panel.orderFrontRegardless()
        applySettings(settingsStore.settings)

        // Bring the app forward once so the macOS microphone / speech permission
        // prompts are visible on first launch.
        NSApp.activate(ignoringOtherApps: true)
        state.bootstrap()
        setupDebugHooks()
        flushPendingDeepLinks()
        refreshStatusItem()
        Log.info("FRIDAY launched; bundle=\(Bundle.main.bundlePath)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        orbController?.saveAnchor()
        hotKeyManager?.unregister()
        state?.shutdown()
    }

    /// Deep links for Shortcuts / terminal / QA:
    ///   friday://settings?tab=knowledge
    ///   friday://panel
    ///   friday://ask?text=...
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if state == nil || settingsController == nil || panelController == nil {
                pendingDeepLinks.append(url)
            } else {
                handleDeepLink(url)
            }
        }
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "friday" else { return }
        guard state != nil, settingsController != nil, panelController != nil else {
            pendingDeepLinks.append(url)
            return
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        let host = (url.host ?? "").lowercased()
        if host == "settings" || url.path.contains("settings") {
            let tab = items.first(where: { $0.name == "tab" })?.value.flatMap { SettingsTab(rawValue: $0) }
            Log.info("deep link: settings tab=\(tab?.rawValue ?? "current")")
            showSettings(tab: tab)
        } else if host == "panel" {
            Log.info("deep link: panel")
            panelController.show()
        } else if host == "ask" {
            if let text = items.first(where: { $0.name == "text" })?.value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Log.info("deep link: ask (\(text.count) chars)")
                panelController.show()
                state.sendTypedMessage(text)
            }
        }
    }

    private func flushPendingDeepLinks() {
        guard !pendingDeepLinks.isEmpty else { return }
        let urls = pendingDeepLinks
        pendingDeepLinks.removeAll()
        DispatchQueue.main.async { [weak self] in
            for url in urls { self?.handleDeepLink(url) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Settings / window plumbing

    private func applySettings(_ settings: AppSettings) {
        orbController.apply(settings: settings)
        bubbleController.setEnabled(settings.showSubtitles)
        bubbleController.update(bubble: state.currentBubble, palette: settings.palette, phase: state.phase)
        refreshStatusItem()
    }

    private func handleStateChanged() {
        refreshStatusItem()
        bubbleController.update(bubble: state.currentBubble, palette: settingsStore.settings.palette, phase: state.phase)
    }

    private func handleBubbleUpdate(_ bubble: BubbleState?) {
        bubbleController.update(bubble: bubble, palette: settingsStore.settings.palette, phase: state.phase)
    }

    private func showSettings(tab: SettingsTab? = nil) {
        panelController.close()
        settingsController.show(tab: tab)
    }

    /// Development / QA hooks, inert unless explicitly enabled via environment.
    private func setupDebugHooks() {
        let env = ProcessInfo.processInfo.environment
        if let message = env["AETHER_DEMO_MESSAGE"], !message.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
                guard let self else { return }
                self.panelController.show()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    self.state.sendTypedMessage(message)
                }
            }
        }
        if env["AETHER_DEMO_SETTINGS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) { [weak self] in
                self?.showSettings(tab: .appearance)
            }
        }
        if env["AETHER_DEMO_PANEL"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.panelController.show()
            }
        }
    }

    // MARK: Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusMenu = NSMenu()
        statusMenu.delegate = self
        statusItem.menu = statusMenu
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("FRIDAY 科研助理")
        }
        refreshStatusItem()
    }

    private func refreshStatusItem() {
        guard let button = statusItem?.button else { return }
        let symbol: String
        switch state.phase {
        case .listening: symbol = "waveform.circle.fill"
        case .thinking: symbol = "sparkles"
        case .speaking: symbol = "speaker.wave.2.fill"
        case .paused: symbol = state.hasPermissionIssue ? "exclamationmark.circle" : "pause.circle"
        }
        let config = NSImage.SymbolConfiguration(pointSize: 14.5, weight: .medium)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "FRIDAY")?.withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image
        button.toolTip = "FRIDAY 科研助理 · \(state.phaseSummary)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        rebuildStatusMenu(menu)
    }

    private func rebuildStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let info = NSMenuItem(title: "FRIDAY 科研助理 · \(state.phaseSummary)", action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        if let manifest = KnowledgeBase.shared.manifest, settingsStore.settings.useKnowledgeBase {
            let kbInfo = NSMenuItem(title: "本地知识库 · \(manifest.chunkCount) 片段已连接", action: nil, keyEquivalent: "")
            kbInfo.isEnabled = false
            menu.addItem(kbInfo)
        }
        menu.addItem(.separator())

        if state.phase == .thinking || state.phase == .speaking {
            menu.addItem(actionItem("打断回答", #selector(bargeInFromMenu)))
        }
        let listenTitle: String
        if state.phase == .thinking || state.phase == .speaking {
            listenTitle = "打断并继续聆听"
        } else if state.listeningEnabled {
            listenTitle = "暂停聆听"
        } else {
            listenTitle = "开始聆听"
        }
        menu.addItem(actionItem(listenTitle, #selector(toggleListeningFromMenu)))

        let voiceItem = actionItem("语音播报", #selector(toggleVoiceReplyFromMenu))
        voiceItem.state = settingsStore.settings.voiceReply ? .on : .off
        menu.addItem(voiceItem)
        let subtitleItem = actionItem("字幕气泡", #selector(toggleSubtitlesFromMenu))
        subtitleItem.state = settingsStore.settings.showSubtitles ? .on : .off
        menu.addItem(subtitleItem)

        if state.hasPermissionIssue {
            menu.addItem(actionItem("打开系统设置授权…", #selector(openPermissionsFromMenu)))
        }

        menu.addItem(.separator())
        menu.addItem(actionItem("打开控制面板", #selector(togglePanelFromMenu)))
        let settingsItem = actionItem("设置…", #selector(openSettingsFromMenu))
        settingsItem.keyEquivalent = ","
        settingsItem.keyEquivalentModifierMask = [.command]
        menu.addItem(settingsItem)
        menu.addItem(actionItem("本地知识库…", #selector(openKnowledgeFromMenu)))
        menu.addItem(actionItem("关于 FRIDAY", #selector(openAboutFromMenu)))

        menu.addItem(.separator())
        let quitItem = actionItem("退出 FRIDAY", #selector(quitFromMenu))
        quitItem.keyEquivalent = "q"
        quitItem.keyEquivalentModifierMask = [.command]
        menu.addItem(quitItem)
    }

    private func showContextMenu(_ event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(actionItem("打开控制面板", #selector(togglePanelFromMenu)))
        menu.addItem(.separator())
        if state.phase == .thinking || state.phase == .speaking {
            menu.addItem(actionItem("打断回答", #selector(bargeInFromMenu)))
        }
        menu.addItem(actionItem(state.listeningEnabled ? "暂停聆听" : "开始聆听", #selector(toggleListeningFromMenu)))
        let voiceItem = actionItem("语音播报", #selector(toggleVoiceReplyFromMenu))
        voiceItem.state = settingsStore.settings.voiceReply ? .on : .off
        menu.addItem(voiceItem)
        if state.hasPermissionIssue {
            menu.addItem(actionItem("打开系统设置授权…", #selector(openPermissionsFromMenu)))
        }
        menu.addItem(.separator())
        menu.addItem(actionItem("设置…", #selector(openSettingsFromMenu)))
        menu.addItem(actionItem("本地知识库…", #selector(openKnowledgeFromMenu)))
        menu.addItem(.separator())
        menu.addItem(actionItem("退出 FRIDAY", #selector(quitFromMenu)))
        NSMenu.popUpContextMenu(menu, with: event, for: orbController.orbView)
    }

    private func actionItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    // MARK: Hotkey

    private func setupHotKey() {
        let manager = HotKeyManager()
        manager.onHotKey = { [weak self] in self?.state.toggleListening() }
        if manager.register() {
            hotKeyManager = manager
        } else {
            Log.warn("continuing without global hotkey")
        }
    }

    // MARK: Menu actions

    @objc private func togglePanelFromMenu() {
        panelController.toggle()
    }

    @objc private func toggleListeningFromMenu() {
        state.toggleListening()
    }

    @objc private func bargeInFromMenu() {
        state.bargeIn()
    }

    @objc private func toggleVoiceReplyFromMenu() {
        settingsStore.settings.voiceReply.toggle()
    }

    @objc private func toggleSubtitlesFromMenu() {
        settingsStore.settings.showSubtitles.toggle()
    }

    @objc private func openPermissionsFromMenu() {
        state.openPermissionSettings()
    }

    @objc private func openSettingsFromMenu() {
        showSettings()
    }

    @objc private func openAboutFromMenu() {
        showSettings(tab: .about)
    }

    @objc private func openKnowledgeFromMenu() {
        showSettings(tab: .knowledge)
    }

    @objc private func quitFromMenu() {
        NSApp.terminate(nil)
    }
}
