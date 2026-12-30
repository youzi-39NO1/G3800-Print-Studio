import SwiftUI
import AppKit
import G3800Core

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    weak var appState: AppState?
    weak var ippServer: LocalIPPServer?
    var openMainWindow: (() -> Void)?
    var pendingURLs: [URL] = []
    private var statusItem: NSStatusItem?
    private var statusInfoItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupMenuBarItem()
        NSApp.activate(ignoringOtherApps: true)

        let cliPDFs = CommandLine.arguments.dropFirst()
            .filter { $0.lowercased().hasSuffix(".pdf") && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        if !cliPDFs.isEmpty {
            pendingURLs.append(contentsOf: cliPDFs)
        }
        flushPendingURLs()
    }

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "printer", accessibilityDescription: "G3800 Print Studio")
            btn.toolTip = "G3800 Print Studio"
        }

        let menu = NSMenu()
        menu.delegate = self

        let openItem = NSMenuItem(title: "打开 G3800 Print Studio", action: #selector(showMainWindow), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let maintItem = NSMenuItem(title: "维护…", action: #selector(openMaintenance), keyEquivalent: "")
        maintItem.target = self
        menu.addItem(maintItem)

        menu.addItem(.separator())

        let infoItem = NSMenuItem(title: "系统打印接管：检测中", action: nil, keyEquivalent: "")
        infoItem.isEnabled = false
        menu.addItem(infoItem)
        statusInfoItem = infoItem

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 G3800 Print Studio", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            guard let state = appState else {
                statusInfoItem?.title = "系统打印接管：待命"
                return
            }
            if !state.ippServerRunning {
                statusInfoItem?.title = "系统打印接管：本地服务未启动"
            } else if state.virtualPrinterInstalled && state.virtualPrinterIsDefault {
                statusInfoItem?.title = "系统打印接管：已启用（默认）"
            } else if state.virtualPrinterInstalled {
                statusInfoItem?.title = "系统打印接管：已启用"
            } else {
                statusInfoItem?.title = "系统打印接管：未安装虚拟打印机"
            }
        }
    }

    @objc func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            if win.isMiniaturized { win.deminiaturize(nil) }
            win.makeKeyAndOrderFront(nil)
        } else if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
            if win.isMiniaturized { win.deminiaturize(nil) }
            win.makeKeyAndOrderFront(nil)
        } else if let open = openMainWindow {
            open()
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    win.makeKeyAndOrderFront(nil)
                }
            }
        } else {
            NSApp.unhide(nil)
        }
    }

    @objc func openMaintenance() {
        Task { @MainActor in
            appState?.selectedTab = .maintenance
            showMainWindow()
        }
    }

    @objc func quitApp() {
        NSApp.terminate(nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingURLs.append(contentsOf: urls)
        flushPendingURLs()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
            return false
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ippServer?.stop()
        CUPSService.cleanupTempDirectory()
    }

    func flushPendingURLs() {
        guard let state = appState, !pendingURLs.isEmpty else { return }
        let batch = pendingURLs
        pendingURLs.removeAll()
        Task { @MainActor in
            state.handleIncomingURLs(batch)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep background IPP listener alive in Menu Bar when virtual duplex printer is installed.
        return false
    }
}

@main
struct G3800PrintStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var appState = AppState()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("G3800 Print Studio", id: "main") {
            ContentView()
                .environmentObject(appState)
                .frame(minWidth: 960, minHeight: 650)
                .onAppear {
                    delegate.appState = appState
                    delegate.ippServer = appState.ippServer
                    delegate.openMainWindow = { openWindow(id: "main") }
                    appState.onBringWindowToFront = { [weak delegate] in
                        delegate?.showMainWindow()
                    }
                    delegate.flushPendingURLs()
                }
        }
        .defaultSize(width: 1140, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .printItem) {}
            CommandMenu("打印机") {
                Button("显示主窗口") {
                    delegate.showMainWindow()
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button("检查打印环境…") {
                    delegate.showMainWindow()
                    appState.showSetupSheet = true
                }
                Button("维护") {
                    appState.selectedTab = .maintenance
                    delegate.showMainWindow()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Button("打开系统打印中心") {
                    CUPSService.shared.openPrintCenter()
                }

                Button("刷新状态") {
                    Task { await appState.refreshPrinters(checkEnv: true) }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}
