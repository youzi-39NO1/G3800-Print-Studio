import SwiftUI
import AppKit
import G3800Core

enum MaintenanceSubTab: String, CaseIterable, Identifiable {
    case cleaning = "清洁"
    case testAlign = "检测"
    case powerSilent = "设置"
    case queueSystem = "系统"

    var id: String { rawValue }
}

enum CleaningInkGroup: String, CaseIterable, Identifiable {
    case all = "CIJUtilityCleaning_All"
    case black = "CIJUtilityCleaning_Group1"
    case color = "CIJUtilityCleaning_Group2"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部颜色"
        case .black: return "黑色"
        case .color: return "彩色"
        }
    }
}

enum SilentModeOption: String, CaseIterable, Identifiable {
    case off = "CIJUtilitySettingOff"
    case alwaysOn = "CIJUtilitySettingOn"
    case scheduled = "CIJUtilitySettingTime"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "关闭"
        case .alwaysOn: return "始终开启"
        case .scheduled: return "按时段"
        }
    }
}

struct PendingMaintenanceAction: Identifiable {
    let id = UUID()
    let title: String
    let confirmButton: String
    let isDestructive: Bool
    let guideMessage: String
    let cupsCommandLine: String
    let jobTitle: String
}

struct MaintenanceLogEntry: Identifiable {
    let id = UUID()
    let timeText: String
    let title: String
    let printer: String
    let detail: String
    let isError: Bool
}

struct MaintenanceView: View {
    @EnvironmentObject var appState: AppState

    @State private var subTab: MaintenanceSubTab = .cleaning
    @State private var inkGroup: CleaningInkGroup = .all

    @State private var silentOption: SilentModeOption = .off
    @State private var silentStart: Date = Calendar.current.date(bySettingHour: 22, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var silentEnd: Date = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date()) ?? Date()

    @State private var pendingAction: PendingMaintenanceAction? = nil
    @State private var runningActionTitle: String? = nil
    @State private var runningJobId: String? = nil
    @State private var logs: [MaintenanceLogEntry] = []

    private var targetQueueName: String {
        appState.selectedPrinter?.shortName ?? "未选择"
    }

    private var actionsDisabled: Bool {
        appState.selectedPrinter == nil || runningActionTitle != nil
    }

    private var canonActionsDisabled: Bool {
        actionsDisabled || !appState.selectedCapabilities.supportsCanonMaintenance
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $subTab) {
                ForEach(MaintenanceSubTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 320)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)

            Divider()

            Form {
                runningSection
                unsupportedSection

                switch subTab {
                case .cleaning: cleaningSections
                case .testAlign: testSections
                case .powerSilent: settingsSections
                case .queueSystem: systemSections
                }

                logSection
            }
            .formStyle(.grouped)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .alert(item: $pendingAction) { action in
            Alert(
                title: Text(action.title),
                message: Text(action.guideMessage),
                primaryButton: action.isDestructive
                    ? .destructive(Text(action.confirmButton)) { executeAction(action) }
                    : .default(Text(action.confirmButton)) { executeAction(action) },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    // MARK: - Status sections

    @ViewBuilder
    private var runningSection: some View {
        if let running = runningActionTitle {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在执行：\(running)")
                    Spacer()
                    if let jid = runningJobId {
                        Text(jid)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("执行期间请勿关闭打印机电源或断开连接。")
            }
        }
    }

    @ViewBuilder
    private var unsupportedSection: some View {
        if !appState.selectedCapabilities.supportsCanonMaintenance && subTab != .queueSystem {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前打印机不支持这些维护功能")
                        Text("请在工具栏中选择佳能 G3800 / G3000，或检查打印环境。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("检查…") { appState.showSetupSheet = true }
                }
            }
        }
    }

    @ViewBuilder
    private var logSection: some View {
        if !logs.isEmpty {
            Section("记录") {
                ForEach(logs.prefix(8)) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(entry.timeText)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text("\(entry.title) · \(entry.detail)")
                            .foregroundStyle(entry.isError ? Color.red : Color.primary)
                            .lineLimit(2)
                        Spacer()
                    }
                    .font(.caption)
                }
            }
        }
    }

    // MARK: - Cleaning

    @ViewBuilder
    private var cleaningSections: some View {
        Section {
            Picker("墨水组", selection: $inkGroup) {
                ForEach(CleaningInkGroup.allCases) { g in
                    Text(g.label).tag(g)
                }
            }
            actionRow(.canon(.cleaning), "清洗", "清除打印结果中的污迹和多余线条。", button: "清洗") {
                pendingAction = PendingMaintenanceAction(
                    title: "执行清洗？",
                    confirmButton: "清洗",
                    isDestructive: false,
                    guideMessage: "打印机：\(targetQueueName)\n墨水组：\(inkGroup.label)\n\n约需 1 分钟，期间请勿打开机盖。",
                    cupsCommandLine: "CIJUtilityCleaning CIJUtilityCleaningGroupType=\(inkGroup.rawValue)",
                    jobTitle: "G3800_Cleaning"
                )
            }
            actionRow(.canon(.deepCleaning), "深度清洗", "普通清洗无效时使用，耗墨较多。", button: "深度清洗") {
                pendingAction = PendingMaintenanceAction(
                    title: "执行深度清洗？",
                    confirmButton: "深度清洗",
                    isDestructive: true,
                    guideMessage: "打印机：\(targetQueueName)\n墨水组：\(inkGroup.label)\n\n深度清洗比普通清洗耗墨更多。建议在普通清洗一两次仍无改善时使用，完成后再打印喷嘴检查图案确认效果。",
                    cupsCommandLine: "CIJUtilityDeepCleaning CIJUtilityCleaningGroupType=\(inkGroup.rawValue)",
                    jobTitle: "G3800_DeepCleaning"
                )
            }
            actionRow(.canon(.systemCleaning), "系统清洗", "大量冲洗墨路，用于长期停用后的严重堵塞。", button: "系统清洗") {
                pendingAction = PendingMaintenanceAction(
                    title: "执行系统清洗？",
                    confirmButton: "系统清洗",
                    isDestructive: true,
                    guideMessage: "打印机：\(targetQueueName)\n墨水组：\(inkGroup.label)\n\n系统清洗会消耗大量墨水并占用废墨吸收垫寿命。请确认墨仓液面高于下限线。约需 3 至 5 分钟。",
                    cupsCommandLine: "CIJUtilitySystemCleaning CIJUtilityCleaningGroupType=\(inkGroup.rawValue)",
                    jobTitle: "G3800_SystemCleaning"
                )
            }
        } header: {
            Text("打印头")
        } footer: {
            Text("不确定是否需要清洗时，先打印喷嘴检查图案。")
        }

        Section("进纸") {
            actionRow(.canon(.platen), "底板清洁", "避免纸张背面在打印过程中弄脏。需要一张 A4 普通纸。", button: "清洁") {
                pendingAction = PendingMaintenanceAction(
                    title: "底板清洁",
                    confirmButton: "开始",
                    isDestructive: false,
                    guideMessage: "1. 取出后部托盘中的纸张。\n2. 将一张 A4 普通纸横向对折后展开。\n3. 折痕凸起一侧朝下，放入后部托盘。\n4. 拉出出纸托盘。",
                    cupsCommandLine: "CIJUtilityPlatenCleaning",
                    jobTitle: "G3800_PlatenCleaning"
                )
            }
            actionRow(.canon(.roller), "滚轴清洁", "改善进纸打滑、歪斜或多张同进。", button: "清洁") {
                pendingAction = PendingMaintenanceAction(
                    title: "滚轴清洁",
                    confirmButton: "开始",
                    isDestructive: false,
                    guideMessage: "请先取出后部托盘中的所有纸张。滚轴将空转约 1 分钟。",
                    cupsCommandLine: "CIJUtilityRollerCleaning CIJUtilityFeederType=CIJUtilityFeeder_General",
                    jobTitle: "G3800_RollerCleaning"
                )
            }
        }
    }

    // MARK: - Test & alignment

    @ViewBuilder
    private var testSections: some View {
        Section("检测") {
            actionRow(.canon(.nozzleCheck), "喷嘴检查", "打印测试图案，查看各颜色是否有断线。需要一张 A4 普通纸。", button: "打印") {
                pendingAction = PendingMaintenanceAction(
                    title: "打印喷嘴检查图案？",
                    confirmButton: "打印",
                    isDestructive: false,
                    guideMessage: "请在后部托盘放入一张 A4 普通纸。",
                    cupsCommandLine: "PrintSelfTestPage",
                    jobTitle: "G3800_NozzleCheck"
                )
            }
            actionRow(.canon(.inkLevel), "连接检测", "向打印机发送状态查询，不耗纸墨。", button: "检测") {
                executeAction(PendingMaintenanceAction(
                    title: "连接检测",
                    confirmButton: "",
                    isDestructive: false,
                    guideMessage: "",
                    cupsCommandLine: "CIJUtilityUpdatePrinterStatus",
                    jobTitle: "G3800_StatusCheck"
                ))
            }
            nozzleReferenceRow
        }

        Section("校准") {
            actionRow(.canon(.alignment), "打印头对齐", "竖线不直、颜色错位或文字重影时使用。需要一张 A4 普通纸。", button: "对齐") {
                pendingAction = PendingMaintenanceAction(
                    title: "执行打印头对齐？",
                    confirmButton: "开始",
                    isDestructive: false,
                    guideMessage: "请在后部托盘放入一张 A4 普通纸。",
                    cupsCommandLine: "CIJUtilityHeadAlignment",
                    jobTitle: "G3800_HeadAlignment"
                )
            }
            actionRow(.canon(.alignment), "打印对齐值", "打印当前保存的打印头对齐参数。", button: "打印") {
                pendingAction = PendingMaintenanceAction(
                    title: "打印当前对齐值？",
                    confirmButton: "打印",
                    isDestructive: false,
                    guideMessage: "请在后部托盘放入一张 A4 普通纸。",
                    cupsCommandLine: "CIJUtilityHeadAlignmentCheck",
                    jobTitle: "G3800_HeadAlignmentCheck"
                )
            }
        }
    }

    // MARK: - Settings

    @ViewBuilder
    private var settingsSections: some View {
        Section {
            Picker("静音模式", selection: $silentOption) {
                ForEach(SilentModeOption.allCases) { opt in
                    Text(opt.label).tag(opt)
                }
            }
            if silentOption == .scheduled {
                DatePicker("开始", selection: $silentStart, displayedComponents: .hourAndMinute)
                DatePicker("结束", selection: $silentEnd, displayedComponents: .hourAndMinute)
            }
            HStack {
                Spacer()
                Button("应用") { applySilentMode() }
                    .disabled(canonActionsDisabled)
            }
        } header: {
            Text("静音")
        } footer: {
            Text("静音模式会降低打印速度，以减少进纸与字车噪音。")
        }

        Section("电源") {
            actionRow(.canon(.powerOff), "关闭打印机", "打印头归位后关闭电源，需手动按电源键重新开启。", button: "关闭", role: .destructive) {
                pendingAction = PendingMaintenanceAction(
                    title: "关闭打印机？",
                    confirmButton: "关闭",
                    isDestructive: true,
                    guideMessage: "\(targetQueueName) 将在打印头归位后关闭电源。",
                    cupsCommandLine: "CIJUtilityPowerOff",
                    jobTitle: "G3800_PowerOff"
                )
            }
        }
    }

    // MARK: - System

    @ViewBuilder
    private var systemSections: some View {
        Section {
            HStack(alignment: .center, spacing: 14) {
                IconTile(source: .printer, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("虚拟双面打印机")
                    Text(virtualPrinterDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if appState.virtualPrinterInstalled {
                    if !appState.virtualPrinterIsDefault {
                        Button("设为默认") {
                            Task { await appState.setVirtualPrinterAsDefault() }
                        }
                    }
                    Button("移除") {
                        Task { await appState.removeVirtualPrinter() }
                    }
                } else {
                    Button("安装") {
                        Task { await appState.installVirtualPrinter(setAsDefault: true) }
                    }
                }
            }
            .padding(.vertical, 2)

            HStack(alignment: .center, spacing: 14) {
                IconTile(source: .symbol("doc.richtext"), size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PDF 菜单入口")
                    Text("在打印对话框左下角的 PDF 菜单中提供本工具。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if appState.pdfServiceStatus == .installedValid {
                    Button("移除") {
                        do {
                            try CUPSService.shared.removePDFService()
                            appState.pdfServiceStatus = CUPSService.shared.checkPDFServiceStatus()
                            appState.showToast("PDF 菜单入口已移除")
                            Task { await appState.refreshPrinters(silent: true, checkEnv: true) }
                        } catch {
                            appState.showToast(error.localizedDescription, isError: true)
                        }
                    }
                } else {
                    Button(appState.isPDFServiceInstalled ? "更新" : "安装") {
                        appState.installOrRepairPDFService()
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("系统打印")
        } footer: {
            Text("虚拟打印机运行于本机，不会把文档发送到网络。关闭窗口后，本工具会留在菜单栏继续接收打印任务。")
        }

        Section("打印队列") {
            if appState.printers.isEmpty {
                Text("没有可用的打印机")
                    .foregroundStyle(.secondary)
            }
            ForEach(appState.printers) { p in
                HStack(spacing: 10) {
                    IconTile(source: p.isCanon ? .printer : .symbol("printer"), size: 32)
                        .overlay(alignment: .bottomTrailing) {
                            StatusDot(state: p.state)
                                .overlay(Circle().strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 1.5))
                                .offset(x: 2, y: 2)
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.shortName)
                        Text(queueDetail(p))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if p.queueName == appState.selectedPrinterQueue {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("使用") { appState.selectedPrinterQueue = p.queueName }
                    }
                    if p.state.isPaused {
                        Button("恢复") {
                            Task {
                                do {
                                    try await CUPSService.shared.resumePrinter(p.queueName)
                                    appState.showToast("队列已恢复")
                                    await appState.refreshPrinters()
                                } catch {
                                    appState.showToast(error.localizedDescription, isError: true)
                                }
                            }
                        }
                    }
                    if p.activeJobCount > 0 {
                        Button("清空") {
                            Task {
                                do {
                                    try await CUPSService.shared.cancelAllJobs(p.queueName)
                                    appState.showToast("队列已清空")
                                    await appState.refreshPrinters()
                                } catch {
                                    appState.showToast(error.localizedDescription, isError: true)
                                }
                            }
                        }
                    }
                }
                .controlSize(.small)
            }
        }

        if !appState.activeJobs.isEmpty {
            Section("待处理任务") {
                ForEach(appState.activeJobs) { job in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.jobId)
                                .font(.callout.monospaced())
                            Text(job.submittedAt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("取消") {
                            Task {
                                do {
                                    try await CUPSService.shared.cancelJob(job.jobId)
                                    appState.showToast("任务已取消")
                                    await appState.refreshPrinters()
                                } catch {
                                    appState.showToast(error.localizedDescription, isError: true)
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }

        Section("工具") {
            toolRow(.app(path: "/System/Applications/Image Capture.app", fallback: "scanner"), "图像捕捉", "扫描文稿与照片") { CUPSService.shared.openImageCapture() }
            toolRow(.app(path: printCenterPath, fallback: "list.bullet.rectangle"), "打印中心", "查看系统打印队列") { CUPSService.shared.openPrintCenter() }
            toolRow(.symbol("globe"), "CUPS 管理页", "localhost:631") { CUPSService.shared.openCUPSWebUI() }
            toolRow(.app(path: CUPSService.canonUtilityPath, fallback: "wrench.and.screwdriver"), "佳能实用工具", "佳能原厂维护程序") {
                if !CUPSService.shared.openCanonPrinterUtility() {
                    appState.showToast("未找到佳能实用工具", isError: true)
                }
            }
        }
    }

    private var printCenterPath: String {
        let candidates = [
            "/System/Applications/Utilities/Print Center.app",
            "/System/Library/CoreServices/Applications/Print Center.app"
        ]
        return candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) ?? candidates[0]
    }

    @ViewBuilder
    private var nozzleReferenceRow: some View {
        if let ok = CanonArt.nozzleSampleOK.image, let ng = CanonArt.nozzleSampleNG.image {
            VStack(alignment: .leading, spacing: 10) {
                Text("对照检查结果")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 18) {
                    nozzleSample(ok, title: "正常", detail: "线条完整，无需清洗。")
                    nozzleSample(ng, title: "需要清洗", detail: "出现缺线或白色横纹。")
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func nozzleSample(_ image: NSImage, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 200)
                .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            Text(title)
                .font(.callout)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var virtualPrinterDetail: String {
        if appState.virtualPrinterInstalled {
            return appState.virtualPrinterIsDefault
                ? "已启用，并设为默认打印机。"
                : "已启用。在打印对话框中选择「\(LocalIPPServer.virtualDisplayName)」。"
        }
        return "在任意应用中按 ⌘P 打印时，转到本工具进行双面打印。"
    }

    private func queueDetail(_ p: PrinterInfo) -> String {
        var parts = [p.connectionLabel, p.state.label]
        if !p.statusMessage.isEmpty { parts.append(p.statusMessage) }
        if p.activeJobCount > 0 { parts.append("\(p.activeJobCount) 个任务") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Rows

    private func actionRow(
        _ icon: IconSource,
        _ title: String,
        _ detail: String,
        button: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            IconTile(source: icon, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(button, role: role, action: action)
                .disabled(canonActionsDisabled)
        }
        .padding(.vertical, 2)
    }

    private func toolRow(_ icon: IconSource, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            IconTile(source: icon, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("打开", action: action)
        }
    }

    // MARK: - Execution

    private func applySilentMode() {
        var cmd = "CIJUtilitySetSilentMode CIJUtilitySetSilentSetting=\(silentOption.rawValue)"
        if silentOption == .scheduled {
            let df = DateFormatter()
            df.dateFormat = "HHmm"
            cmd += " CIJUtilitySilentStartTime=\(df.string(from: silentStart)) CIJUtilitySilentEndTime=\(df.string(from: silentEnd))"
        }
        executeAction(PendingMaintenanceAction(
            title: "静音模式",
            confirmButton: "",
            isDestructive: false,
            guideMessage: "",
            cupsCommandLine: cmd,
            jobTitle: "G3800_SilentMode"
        ))
    }

    private func executeAction(_ action: PendingMaintenanceAction) {
        guard let queue = appState.selectedPrinter?.queueName else {
            appState.showToast("请先选择打印机", isError: true)
            return
        }
        guard appState.selectedCapabilities.supportsCanonMaintenance else {
            appState.showToast("当前打印机不支持佳能维护指令", isError: true)
            return
        }
        guard runningActionTitle == nil else { return }
        runningActionTitle = action.title.replacingOccurrences(of: "？", with: "").replacingOccurrences(of: "执行", with: "")
        runningJobId = nil
        let displayTitle = runningActionTitle ?? action.title

        Task {
            defer {
                runningActionTitle = nil
                runningJobId = nil
            }
            do {
                if appState.selectedPrinter?.state.isPaused == true {
                    try? await CUPSService.shared.resumePrinter(queue)
                }
                let jobId = try await CUPSService.shared.sendCUPSCommand(
                    action.cupsCommandLine,
                    printer: queue,
                    title: action.jobTitle
                )
                runningJobId = jobId
                for _ in 0..<240 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    let active = await CUPSService.shared.isJobActive(jobId: jobId)
                    if !active { break }
                }
                appendLog(title: displayTitle, printer: queue, detail: "已完成", isError: false)
                appState.showToast("\(displayTitle)已完成")
                await appState.refreshPrinters(silent: true)
            } catch {
                appendLog(title: displayTitle, printer: queue, detail: error.localizedDescription, isError: true)
                appState.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func appendLog(title: String, printer: String, detail: String, isError: Bool) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        logs.insert(
            MaintenanceLogEntry(timeText: df.string(from: Date()), title: title, printer: printer, detail: detail, isError: isError),
            at: 0
        )
    }
}
