import AppKit
import Combine
import SwiftUI
import ZMTranslateCore

@main
struct ZMTranslateEntry {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

/// Custom floating NSPanel that stays visible over fullscreen meetings/videos while remaining unobtrusive.
final class FloatingOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var coordinator: PipelineCoordinator!
    private var overlayPanel: FloatingOverlayPanel!
    private var settingsWindow: NSWindow?
    private var sessionManagerWindow: NSWindow?
    private var startDialogWindow: NSWindow?
    private var voiceprintWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()
    private var savedExpandedFrame: NSRect?

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator = PipelineCoordinator()
        setupMainMenu()
        setupOverlayPanel()
        setupStatusBarItem()
        bindSettingsChanges()
        coordinator.warmUpServerIfPossible()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "ZMTranslate")
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let hideItem = NSMenuItem(title: "隐藏 ZMTranslate", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(hideItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 ZMTranslate", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit Menu — required by AppKit so Cmd+V / Cmd+C / Cmd+X / Cmd+A / Cmd+Z work in TextField & SecureField
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showOverlay()
        return true
    }

    private func setupOverlayPanel() {
        let initialWidth: CGFloat = coordinator.settings.compactMode ? 760 : 540
        let initialHeight: CGFloat = coordinator.settings.compactMode ? 124 : 440

        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let originX = visibleFrame.midX - initialWidth / 2
        let originY = coordinator.settings.compactMode
            ? visibleFrame.minY + 48
            : visibleFrame.midY - initialHeight / 2

        let panel = FloatingOverlayPanel(
            contentRect: NSRect(x: originX, y: originY, width: initialWidth, height: initialHeight),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "ZMTranslate"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.minSize = NSSize(width: 420, height: 108)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        // Hide default traffic-light buttons so our sleek custom header owns the top bar
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let rootView = MainOverlayView(
            coordinator: coordinator,
            onRequestStartRecording: { [weak self] in self?.openStartRecordingDialog() },
            onOpenSessions: { [weak self] tab in self?.openSessionManagerWindow(initialTab: tab) },
            onOpenVoiceprint: { [weak self] in self?.openVoiceprintWindow() },
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onToggleCompact: { [weak self] in self?.toggleCompactMode() },
            onHideOverlay: { [weak self] in self?.overlayPanel.orderOut(nil) }
        )
        panel.contentView = NSHostingView(rootView: rootView)
        overlayPanel = panel

        applyWindowProperties()
        showOverlay()
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "captions.bubble.fill", accessibilityDescription: "ZMTranslate")
            button.toolTip = "ZMTranslate 实时中英翻译"
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "显示 / 隐藏悬浮窗", action: #selector(toggleOverlayVisibility), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "开始 / 停止监听", action: #selector(toggleListeningFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "会话主题与 AI 总结…", action: #selector(openSessionsFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "录入我的声纹…", action: #selector(openVoiceprintFromMenu), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "切换紧凑字幕条", action: #selector(toggleCompactFromMenu), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "设置…", action: #selector(openSettingsFromMenu), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 ZMTranslate", action: #selector(quitApp), keyEquivalent: "q"))

        for menuItem in menu.items {
            menuItem.target = self
        }
        item.menu = menu
        statusItem = item
    }

    private func bindSettingsChanges() {
        coordinator.$settings
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.applyWindowProperties()
            }
            .store(in: &cancellables)
    }

    private func applyWindowProperties() {
        guard let overlayPanel else { return }
        overlayPanel.level = coordinator.settings.alwaysOnTop ? .floating : .normal
        overlayPanel.alphaValue = CGFloat(max(0.45, min(1.0, coordinator.settings.windowOpacity)))
    }

    private func toggleCompactMode() {
        let enteringCompact = !coordinator.settings.compactMode
        coordinator.settings.compactMode = enteringCompact
        coordinator.saveSettings()

        let screenFrame = overlayPanel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if enteringCompact {
            savedExpandedFrame = overlayPanel.frame
            let targetWidth: CGFloat = min(820, max(560, overlayPanel.frame.width))
            let targetHeight: CGFloat = 128
            let x = screenFrame.midX - targetWidth / 2
            let y = screenFrame.minY + 46
            overlayPanel.setFrame(NSRect(x: x, y: y, width: targetWidth, height: targetHeight), display: true, animate: true)
        } else {
            let restored = savedExpandedFrame ?? NSRect(
                x: screenFrame.midX - 270,
                y: screenFrame.midY - 220,
                width: 540,
                height: 440
            )
            overlayPanel.setFrame(restored, display: true, animate: true)
        }
    }

    private func showOverlay() {
        overlayPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 490, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ZMTranslate 设置"
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(
            rootView: SettingsView(
                coordinator: coordinator,
                onOpenVoiceprint: { [weak self] in self?.openVoiceprintWindow() }
            )
        )
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openVoiceprintWindow() {
        if let existing = voiceprintWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ZMTranslate · 我的声纹录入"
        window.minSize = NSSize(width: 480, height: 460)
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(rootView: VoiceprintEnrollmentView(coordinator: coordinator))
        voiceprintWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openStartRecordingDialog() {
        if let existing = startDialogWindow {
            existing.close()
            startDialogWindow = nil
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 430),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "选择录制主题"
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(
            rootView: StartRecordingDialogView(
                coordinator: coordinator,
                onDismiss: { [weak self] in
                    self?.startDialogWindow?.close()
                    self?.startDialogWindow = nil
                }
            )
        )
        startDialogWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openSessionManagerWindow(initialTab: SessionDetailTab = .summary) {
        if let existing = sessionManagerWindow {
            existing.contentView = NSHostingView(
                rootView: SessionManagerView(coordinator: coordinator, initialTab: initialTab)
            )
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 580),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ZMTranslate · 会话主题、参考资料与 AI 总结"
        window.minSize = NSSize(width: 760, height: 500)
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: SessionManagerView(coordinator: coordinator, initialTab: initialTab)
        )
        sessionManagerWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func toggleOverlayVisibility() {
        if overlayPanel.isVisible {
            overlayPanel.orderOut(nil)
        } else {
            showOverlay()
        }
    }

    @objc private func toggleListeningFromMenu() {
        if coordinator.isListening {
            coordinator.stopListening()
        } else {
            openStartRecordingDialog()
        }
    }

    @objc private func openSessionsFromMenu() {
        openSessionManagerWindow()
    }

    @objc private func openVoiceprintFromMenu() {
        openVoiceprintWindow()
    }

    @objc private func toggleCompactFromMenu() {
        toggleCompactMode()
    }

    @objc private func openSettingsFromMenu() {
        openSettingsWindow()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
