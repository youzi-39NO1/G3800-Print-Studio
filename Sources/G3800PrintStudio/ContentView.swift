import SwiftUI
import G3800Core

struct ContentView: View {
    @EnvironmentObject var appState: AppState

    private let printTabs: [AppTab] = [.duplex, .photo4x6, .collageA4, .idPhoto]

    private var sidebarSelection: Binding<AppTab?> {
        Binding(
            get: { appState.selectedTab },
            set: { if let v = $0 { appState.selectedTab = v } }
        )
    }

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                Section("打印") {
                    ForEach(printTabs) { tab in
                        Label(tab.rawValue, systemImage: tab.icon)
                            .tag(tab)
                    }
                }
                Section("设备") {
                    Label(AppTab.maintenance.rawValue, systemImage: AppTab.maintenance.icon)
                        .tag(AppTab.maintenance)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) {
                deviceFooter
            }
        } detail: {
            detail
                .navigationTitle(appState.selectedTab.rawValue)
                .navigationSubtitle(subtitle)
                .toolbar { toolbarContent }
        }
        .sheet(isPresented: $appState.showSetupSheet) {
            SetupAssistantView()
                .environmentObject(appState)
        }
    }

    // MARK: - Detail

    private var detail: some View {
        VStack(spacing: 0) {
            if let notice = environmentNotice {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                    Text(notice.text)
                        .font(.callout)
                    Spacer()
                    Button(notice.actionTitle) {
                        notice.action()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }

            Group {
                switch appState.selectedTab {
                case .duplex: DuplexView(session: appState.duplex)
                case .photo4x6: Photo4x6View()
                case .collageA4: CollageA4View()
                case .idPhoto: IDPhotoView()
                case .maintenance: MaintenanceView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottom) {
            if let msg = appState.toastMessage {
                ToastView(message: msg, isError: appState.toastIsError)
                    .padding(.bottom, 24)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: appState.toastMessage)
    }

    private struct Notice {
        let text: String
        let actionTitle: String
        let action: () -> Void
    }

    private var environmentNotice: Notice? {
        guard appState.didInitialEnvCheck else { return nil }
        let env = appState.envCheck
        if !env.canonRasterDriverInstalled {
            return Notice(text: "未检测到佳能打印驱动", actionTitle: "查看") { appState.showSetupSheet = true }
        }
        if !env.hasAnyCanonQueue {
            return Notice(text: "尚未添加佳能打印机", actionTitle: "查看") { appState.showSetupSheet = true }
        }
        if case .installedStale = appState.pdfServiceStatus {
            return Notice(text: "应用位置已变更，PDF 菜单入口需要更新", actionTitle: "更新") {
                appState.installOrRepairPDFService()
            }
        }
        return nil
    }

    private var subtitle: String {
        guard let p = appState.selectedPrinter else { return "未连接打印机" }
        var parts = [p.connectionLabel, p.state.label]
        if p.activeJobCount > 0 { parts.append("\(p.activeJobCount) 个任务") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let p = appState.selectedPrinter, p.state.isPaused {
                Button("恢复队列") {
                    Task { await appState.resumeSelectedPrinter() }
                }
            }

            if !appState.printers.isEmpty {
                Picker("打印机", selection: $appState.selectedPrinterQueue) {
                    ForEach(appState.printers) { p in
                        Text(p.shortName).tag(p.queueName)
                    }
                }
                .frame(width: 200)
                .help("目标打印机")
            }

            Menu {
                Button("刷新状态") {
                    Task { await appState.refreshPrinters(checkEnv: true) }
                }
                if let p = appState.selectedPrinter, p.activeJobCount > 0 {
                    Button("清空队列（\(p.activeJobCount)）") {
                        Task { await appState.clearSelectedPrinterJobs() }
                    }
                }
                Divider()
                Button("检查打印环境…") {
                    appState.showSetupSheet = true
                }
            } label: {
                Label("更多", systemImage: "ellipsis.circle")
            }
        }
    }

    // MARK: - Sidebar footer

    @ViewBuilder
    private var deviceFooter: some View {
        if let p = appState.selectedPrinter {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                    .padding(.bottom, 10)
                HStack(spacing: 10) {
                    IconTile(source: p.isCanon ? .printer : .symbol("printer"), size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.shortName)
                            .font(.callout)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            StatusDot(state: p.state)
                            Text("\(p.connectionLabel) · \(p.state.label)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }
}
