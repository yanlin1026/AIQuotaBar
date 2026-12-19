import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitor = QuotaMonitor()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var observation: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.imagePosition = .imageOnly
        popover.behavior = .transient
        let controller = NSHostingController(rootView: Dashboard(monitor: monitor) { [weak self] in
            self?.showSettings()
        })
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        monitor.start()
        observation = monitor.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.updateTitle()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake),
            name: NSWorkspace.didWakeNotification, object: nil)
        updateTitle()
        if monitor.active.isEmpty { showSettings() }
    }

    private func installEditMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "平台设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "退出 AIQuotaBar", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        let editItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "编辑")
        for (title, selector, key) in [
            ("剪切", #selector(NSText.cut(_:)), "x"),
            ("复制", #selector(NSText.copy(_:)), "c"),
            ("粘贴", #selector(NSText.paste(_:)), "v"),
            ("全选", #selector(NSText.selectAll(_:)), "a")
        ] {
            editMenu.addItem(NSMenuItem(title: title, action: selector, keyEquivalent: key))
        }
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    @objc private func wake() { monitor.refreshAll() }

    private func updateTitle() {
        let remaining = monitor.remaining
        var descriptions: [String] = []
        let images = monitor.displayed.compactMap { platform -> NSImage? in
            guard let state = monitor.states[platform] else { return nil }
            let snapshot = state.snapshot
            let values = snapshot?.billing?.summary ?? snapshot?.windows.map {
                "\($0.title)\(remaining ? "剩余" : "已用") \($0.text(remaining: remaining))"
            }.joined(separator: " · ") ?? ""
            var label = "\(platform.name)  \(values)"
            if let message = state.message { label += "  \(message)" }
            else if state.refreshing { label += "  正在刷新" }
            descriptions.append(label)
            let rows = snapshot?.billing?.statusRows(remaining: remaining)
            return StatusBarLabel.image(badge: platform.badge,
                top: rows?.0 ?? snapshot?.primary?.text(remaining: remaining) ?? "—",
                bottom: rows?.1 ?? snapshot?.secondary?.text(remaining: remaining) ?? "—",
                warning: state.message != nil || snapshot?.billing?.highSpend == true, compact: monitor.compact)
        }
        let description = descriptions.isEmpty ? "点击连接订阅平台" : descriptions.joined(separator: "\n")
        statusItem.button?.image = StatusBarLabel.combined(images, compact: monitor.compact)
        statusItem.button?.toolTip = description
        statusItem.button?.setAccessibilityLabel(description)
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard !monitor.active.isEmpty, let button = statusItem.button else { showSettings(); return }
        monitor.refresh(.claude)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @objc private func showSettings() {
        popover.performClose(nil)
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: PlatformSettings(monitor: monitor))
            let window = NSWindow(contentViewController: controller)
            window.title = "AIQuotaBar · 平台设置"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // 释放设置视图，避免下次打开时保留未提交的密钥。
        settingsWindow = nil
    }
}
