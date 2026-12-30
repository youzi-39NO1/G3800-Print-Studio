import SwiftUI
import PDFKit
import AppKit
import UniformTypeIdentifiers
import G3800Core

enum DuplexWorkflowPhase: Equatable {
    case ready
    case submitting(label: String)
    case printingPass1(jobId: String)
    case waitingFlip(pass1URL: URL, pass2URL: URL, plan: DuplexPlan)
    case printingPass2(jobId: String)
    case completed
}

@MainActor
final class DuplexSession: ObservableObject {
    @Published var pdfURL: URL? = nil
    @Published var totalPages: Int = 0
    @Published var previewPageIndex: Int = 0
    @Published var pageRangeText: String = ""
    @Published var binding: DuplexBinding = .longEdge
    @Published var quality: CanonPrintQuality = .standard
    @Published var grayscale: Bool = false
    @Published var fitToA4: Bool = true
    @Published var copies: Int = 1
    @Published var reversePass2: Bool = false

    @Published var phase: DuplexWorkflowPhase = .ready
    @Published var isCalibrationMode: Bool = false
    @Published var errorMessage: String? = nil

    private var activePrintTask: Task<Void, Never>? = nil

    var currentPlan: DuplexPlan? {
        guard totalPages > 0 else { return nil }
        guard let pages = try? PDFRenderEngine.parsePageRange(pageRangeText, totalPages: totalPages),
              !pages.isEmpty else { return nil }
        return PDFRenderEngine.buildDuplexPlan(selectedPages: pages, binding: binding, copies: copies, reversePass2: reversePass2)
    }

    var pageRangeError: String? {
        guard totalPages > 0 else { return nil }
        let trimmed = pageRangeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try PDFRenderEngine.parsePageRange(trimmed, totalPages: totalPages)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var isBusy: Bool {
        switch phase {
        case .submitting, .printingPass1, .printingPass2: return true
        default: return false
        }
    }

    func cancelWorkflow() {
        activePrintTask?.cancel()
        activePrintTask = nil
        phase = .ready
        isCalibrationMode = false
    }

    func applyIncomingVirtualJob(_ job: IncomingVirtualPrintJob) {
        loadPDF(job.pdfURL)
        binding = job.suggestedBinding
        copies = max(1, min(50, job.copies))
    }

    func loadPDF(_ url: URL) {
        cancelWorkflow()
        if let doc = PDFDocument(url: url) {
            if doc.isLocked {
                errorMessage = RenderError.pdfEncrypted.localizedDescription
                pdfURL = nil
                totalPages = 0
                return
            }
            pdfURL = url
            totalPages = doc.pageCount
            previewPageIndex = 0
            pageRangeText = ""
            errorMessage = nil
            phase = .ready
            isCalibrationMode = false
        } else {
            errorMessage = "无法打开「\(url.lastPathComponent)」"
        }
    }

    private func buildDuplexCUPSOptions(appState: AppState) -> [String: String] {
        CUPSService.buildPrintOptions(
            pageSize: appState.selectedCapabilities.a4PageSize,
            capabilities: appState.selectedCapabilities,
            mediaType: .plainPaper,
            quality: quality,
            borderless: false,
            grayscale: grayscale
        )
    }

    func startSingleSidedPrint(appState: AppState) {
        guard !isBusy, let srcURL = pdfURL, let printer = appState.selectedPrinter?.queueName else { return }
        errorMessage = nil

        let pages: [Int]
        do {
            pages = try PDFRenderEngine.parsePageRange(pageRangeText, totalPages: totalPages)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        var expanded: [Int] = []
        for _ in 0..<max(1, copies) { expanded.append(contentsOf: pages) }
        let suffix = UUID().uuidString.prefix(8)
        let outURL = CUPSService.appTempDirectory.appendingPathComponent("single_\(Int(Date().timeIntervalSince1970))_\(suffix).pdf")
        let fit = fitToA4
        let opts = buildDuplexCUPSOptions(appState: appState)
        let shouldResume = appState.selectedPrinter?.state.isPaused == true
        let title = "G3800_Single_\(srcURL.deletingPathExtension().lastPathComponent)"

        isCalibrationMode = false
        phase = .submitting(label: "正在发送单面打印")
        activePrintTask?.cancel()
        activePrintTask = Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try PDFRenderEngine.renderDuplexPassPDF(sourceURL: srcURL, pages: expanded, rotate180: false, fitToA4: fit, to: outURL)
                }.value
                guard !Task.isCancelled else { return }
                if shouldResume {
                    try? await CUPSService.shared.resumePrinter(printer)
                }
                _ = try await CUPSService.shared.submitPrintJob(
                    pdfURL: outURL,
                    printer: printer,
                    jobTitle: title,
                    copies: 1,
                    options: opts
                )
                guard !Task.isCancelled else { return }
                phase = .ready
                activePrintTask = nil
                appState.showToast("已发送到打印机")
                await appState.refreshPrinters(silent: true)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                phase = .ready
                activePrintTask = nil
            }
        }
    }

    func startDuplexPass1(appState: AppState) {
        guard !isBusy, let srcURL = pdfURL, let printer = appState.selectedPrinter?.queueName else { return }
        errorMessage = nil

        let plan: DuplexPlan
        do {
            let pages = try PDFRenderEngine.parsePageRange(pageRangeText, totalPages: totalPages)
            plan = PDFRenderEngine.buildDuplexPlan(selectedPages: pages, binding: binding, copies: copies, reversePass2: reversePass2)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let tmpDir = CUPSService.appTempDirectory
        let stamp = "\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
        let pass1URL = tmpDir.appendingPathComponent("duplex_p1_\(stamp).pdf")
        let pass2URL = tmpDir.appendingPathComponent("duplex_p2_\(stamp).pdf")
        let fit = fitToA4
        let opts = buildDuplexCUPSOptions(appState: appState)
        let shouldResume = appState.selectedPrinter?.state.isPaused == true
        let title = "G3800_Duplex_Side1_\(srcURL.deletingPathExtension().lastPathComponent)"

        isCalibrationMode = false
        phase = .submitting(label: plan.needsSecondPass ? "正在准备正面任务" : "正在准备打印任务")
        activePrintTask?.cancel()
        activePrintTask = Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try PDFRenderEngine.renderDuplexPassPDF(sourceURL: srcURL, pages: plan.pass1Pages, rotate180: false, fitToA4: fit, to: pass1URL)
                    if plan.needsSecondPass {
                        try PDFRenderEngine.renderDuplexPassPDF(sourceURL: srcURL, pages: plan.pass2Pages, rotate180: plan.pass2Rotate180, fitToA4: fit, to: pass2URL)
                    }
                }.value
                guard !Task.isCancelled else { return }
                if shouldResume {
                    try? await CUPSService.shared.resumePrinter(printer)
                }
                let jobId = try await CUPSService.shared.submitPrintJob(
                    pdfURL: pass1URL,
                    printer: printer,
                    jobTitle: title,
                    copies: 1,
                    options: opts
                )
                guard !Task.isCancelled else { return }
                phase = .printingPass1(jobId: jobId)
                let finished = await waitUntilJobDone(jobId: jobId)
                guard finished && !Task.isCancelled else { return }
                activePrintTask = nil
                if plan.needsSecondPass {
                    phase = .waitingFlip(pass1URL: pass1URL, pass2URL: pass2URL, plan: plan)
                    appState.selectedTab = .duplex
                    appState.onBringWindowToFront?()
                    NSSound.beep()
                } else {
                    phase = .completed
                    appState.showToast("打印完成")
                }
                await appState.refreshPrinters(silent: true)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                phase = .ready
                activePrintTask = nil
            }
        }
    }

    func startCalibrationPass1(appState: AppState) {
        guard !isBusy, let printer = appState.selectedPrinter?.queueName else { return }
        errorMessage = nil
        isCalibrationMode = true

        let selectedBinding = binding
        let plan = DuplexPlan(selectedPages: [1, 2], copies: 1, pass1Pages: [1], pass2Pages: [2], pass2Rotate180: selectedBinding == .shortEdge, isolatedTopSheetCount: 0)
        let opts = buildDuplexCUPSOptions(appState: appState)
        let shouldResume = appState.selectedPrinter?.state.isPaused == true

        phase = .submitting(label: "正在准备校准页")
        activePrintTask?.cancel()
        activePrintTask = Task {
            do {
                let pair = try await Task.detached(priority: .userInitiated) {
                    try PDFRenderEngine.generateDuplexCalibrationPDFs(in: CUPSService.appTempDirectory, binding: selectedBinding)
                }.value
                guard !Task.isCancelled else { return }
                if shouldResume {
                    try? await CUPSService.shared.resumePrinter(printer)
                }
                let jobId = try await CUPSService.shared.submitPrintJob(
                    pdfURL: pair.side1,
                    printer: printer,
                    jobTitle: "G3800_Calib_Side1",
                    copies: 1,
                    options: opts
                )
                guard !Task.isCancelled else { return }
                phase = .printingPass1(jobId: jobId)
                let finished = await waitUntilJobDone(jobId: jobId)
                guard finished && !Task.isCancelled else { return }
                activePrintTask = nil
                phase = .waitingFlip(pass1URL: pair.side1, pass2URL: pair.side2, plan: plan)
                appState.selectedTab = .duplex
                appState.onBringWindowToFront?()
                NSSound.beep()
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                phase = .ready
                isCalibrationMode = false
                activePrintTask = nil
            }
        }
    }

    func startDuplexPass2(pass2URL: URL, appState: AppState) {
        guard !isBusy, let printer = appState.selectedPrinter?.queueName else { return }
        errorMessage = nil
        let opts = buildDuplexCUPSOptions(appState: appState)
        let calib = isCalibrationMode
        let shouldResume = appState.selectedPrinter?.state.isPaused == true

        // Immediately dismiss FlipSheet and prevent double-submission.
        phase = .submitting(label: "正在发送背面任务")
        activePrintTask?.cancel()
        activePrintTask = Task {
            do {
                if shouldResume {
                    try? await CUPSService.shared.resumePrinter(printer)
                }
                let jobId = try await CUPSService.shared.submitPrintJob(
                    pdfURL: pass2URL,
                    printer: printer,
                    jobTitle: calib ? "G3800_Calib_Side2" : "G3800_Duplex_Side2",
                    copies: 1,
                    options: opts
                )
                guard !Task.isCancelled else { return }
                phase = .printingPass2(jobId: jobId)
                let finished = await waitUntilJobDone(jobId: jobId)
                guard finished && !Task.isCancelled else { return }
                phase = .completed
                isCalibrationMode = false
                activePrintTask = nil
                appState.showToast("双面打印完成")
                await appState.refreshPrinters(silent: true)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                phase = .ready
                isCalibrationMode = false
                activePrintTask = nil
            }
        }
    }

    private func waitUntilJobDone(jobId: String) async -> Bool {
        for _ in 0..<400 {
            do {
                try await Task.sleep(nanoseconds: 1_500_000_000)
            } catch {
                return false
            }
            if Task.isCancelled { return false }
            let active = await CUPSService.shared.isJobActive(jobId: jobId)
            if Task.isCancelled { return false }
            if !active { return true }
        }
        return !Task.isCancelled
    }
}

struct DuplexView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var session: DuplexSession

    @State private var isDropTargeted: Bool = false

    private var printDisabled: Bool {
        session.pdfURL == nil || session.currentPlan == nil || appState.selectedPrinter == nil || session.isBusy
    }

    private var primaryButtonTitle: String {
        if let plan = session.currentPlan, !plan.needsSecondPass {
            return "打印"
        }
        return "打印正面"
    }

    var body: some View {
        Workspace {
            canvas
        } inspector: {
            inspector
        } footer: {
            footer
        }
        .sheet(isPresented: flipSheetBinding) {
            flipSheet
        }
    }

    // MARK: - Canvas

    private var canvas: some View {
        ZStack(alignment: .bottom) {
            if let url = session.pdfURL {
                PDFKitPreview(url: url, pageIndex: session.previewPageIndex)
                if session.totalPages > 1 {
                    PageNavigator(index: $session.previewPageIndex, count: session.totalPages)
                }
            } else {
                EmptyCanvas(
                    symbol: "doc.on.doc",
                    title: "选择要打印的文档",
                    message: appState.virtualPrinterInstalled
                        ? "将 PDF 拖到此处，或在任意应用中按 ⌘P 并选择「\(LocalIPPServer.virtualDisplayName)」。"
                        : "将 PDF 拖到此处，或点按下方按钮选择文件。",
                    actionTitle: "选择 PDF…",
                    action: {
                        if let u = AppState.pickPDFFile() { session.loadPDF(u) }
                    },
                    isTargeted: isDropTargeted
                )
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { handleDrop($0) }
    }

    // MARK: - Inspector

    private var inspector: some View {
        InspectorForm {
            documentSection
            duplexSection
            qualitySection
            planSection
            advancedSection
            systemPrintSection
        }
    }

    @ViewBuilder
    private var documentSection: some View {
        Section("文档") {
            if let url = session.pdfURL {
                LabeledContent("文件") {
                    Text(url.lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("页数", value: "\(session.totalPages)")
            }
            Button(session.pdfURL == nil ? "选择 PDF…" : "更换文档…") {
                if let u = AppState.pickPDFFile() { session.loadPDF(u) }
            }
        }
    }

    @ViewBuilder
    private var duplexSection: some View {
        Section {
            Picker("装订", selection: $session.binding) {
                Text("长边").tag(DuplexBinding.longEdge)
                Text("短边").tag(DuplexBinding.shortEdge)
            }
            .pickerStyle(.segmented)

            TextField("页码", text: $session.pageRangeText, prompt: Text("全部"))

            LabeledContent("份数") {
                Stepper("\(session.copies)", value: $session.copies, in: 1...50)
            }
        } header: {
            Text("双面")
        } footer: {
            if let rangeErr = session.pageRangeError {
                Text(rangeErr)
                    .foregroundStyle(.red)
            } else {
                Text(session.binding.description)
            }
        }
    }

    @ViewBuilder
    private var qualitySection: some View {
        Section("输出") {
            Picker("质量", selection: $session.quality) {
                ForEach(CanonPrintQuality.allCases) { q in
                    Text(q.displayName).tag(q)
                }
            }
            Toggle("灰度", isOn: $session.grayscale)
            Toggle("缩放至可打印区域", isOn: $session.fitToA4)
        }
    }

    @ViewBuilder
    private var planSection: some View {
        if let plan = session.currentPlan {
            Section {
                LabeledContent("用纸", value: "\(plan.sheetCount) 张")
                LabeledContent("正面", value: formatPageList(plan.pass1Pages))
                if plan.needsSecondPass {
                    LabeledContent("背面", value: formatPageList(plan.pass2Pages))
                }
            } header: {
                Text("顺序")
            } footer: {
                if plan.oddLastPageIsolated && plan.needsSecondPass {
                    Text("正面打完后，先取走最上面 \(plan.isolatedTopSheetCount) 张单面页，再翻转其余纸张。")
                }
            }
        }
    }

    @ViewBuilder
    private var advancedSection: some View {
        Section {
            Toggle("背面倒序", isOn: $session.reversePass2)
        } header: {
            Text("高级")
        } footer: {
            Text("仅在背面页序与预期相反时开启。")
        }
    }

    @ViewBuilder
    private var systemPrintSection: some View {
        Section {
            if appState.virtualPrinterInstalled {
                LabeledContent("系统打印接管", value: appState.virtualPrinterIsDefault ? "已启用 · 默认" : "已启用")
            } else {
                LabeledContent("系统打印接管") {
                    Button("启用") {
                        Task { await appState.installVirtualPrinter(setAsDefault: true) }
                    }
                }
            }
        } footer: {
            Text("启用后，在任意应用中按 ⌘P 打印，文档会转到这里。")
        }
    }

    // MARK: - Footer

    private var statusLine: (text: String, busy: Bool)? {
        switch session.phase {
        case .ready:
            return nil
        case .submitting(let label):
            return (label, true)
        case .printingPass1(let id):
            return (session.isCalibrationMode ? "正在打印校准页正面" : "正在打印正面 · \(id)", true)
        case .waitingFlip:
            return ("等待翻转纸张", false)
        case .printingPass2(let id):
            return ("正在打印背面 · \(id)", true)
        case .completed:
            return ("已完成", false)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = statusLine {
                FooterStatus(text: status.text, busy: status.busy)
            }
            if let err = session.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }

            Button {
                session.startDuplexPass1(appState: appState)
            } label: {
                Text(primaryButtonTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(printDisabled)

            HStack {
                Button("单面打印") {
                    session.startSingleSidedPrint(appState: appState)
                }
                .disabled(printDisabled)

                Spacer()

                Button("双面校准…") {
                    session.startCalibrationPass1(appState: appState)
                }
                .disabled(appState.selectedPrinter == nil || session.isBusy)
                .help("用一张 A4 纸确认翻面方向")
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }

    // MARK: - Flip sheet

    private var flipSheetBinding: Binding<Bool> {
        Binding(
            get: {
                if case .waitingFlip = session.phase { return true }
                return false
            },
            set: { newValue in
                if !newValue, case .waitingFlip = session.phase {
                    session.cancelWorkflow()
                }
            }
        )
    }

    @ViewBuilder
    private var flipSheet: some View {
        if case .waitingFlip(_, let pass2URL, let plan) = session.phase {
            FlipSheet(
                plan: plan,
                isCalibration: session.isCalibrationMode,
                onCancel: {
                    session.cancelWorkflow()
                },
                onContinue: {
                    session.startDuplexPass2(pass2URL: pass2URL, appState: appState)
                }
            )
        }
    }

    // MARK: - Helpers

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.pathExtension.lowercased() == "pdf" else { return }
                Task { @MainActor in
                    session.loadPDF(url)
                }
            }
            return true
        }
        return false
    }

    private func formatPageList(_ pages: [Int]) -> String {
        if pages.count <= 8 {
            return pages.map(String.init).joined(separator: ", ")
        }
        let head = pages.prefix(4).map(String.init).joined(separator: ", ")
        let tail = pages.suffix(2).map(String.init).joined(separator: ", ")
        return "\(head) … \(tail)"
    }
}

// MARK: - Flip sheet

struct FlipSheet: View {
    let plan: DuplexPlan
    let isCalibration: Bool
    let onCancel: () -> Void
    let onContinue: () -> Void

    private var steps: [String] {
        var s: [String] = []
        if plan.oddLastPageIsolated && !isCalibration {
            s.append("取走出纸托盘最上面的 \(plan.isolatedTopSheetCount) 张单面页。")
        }
        s.append("拿起其余纸张，保持打印面朝上、文字正向。")
        s.append("左右翻转纸张，使空白面朝向自己，页面顶端仍然朝上。")
        s.append("放回后部进纸托盘。")
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("翻转纸张")
                    .font(.title2.weight(.semibold))
                Text(isCalibration ? "校准页正面已打印。" : "正面已打印完成。")
                    .foregroundStyle(.secondary)
            }

            FlipDiagram()

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, text in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(i + 1)")
                            .font(.callout.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, alignment: .trailing)
                        Text(text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("打印背面", action: onContinue)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 480)
    }
}

struct FlipDiagram: View {
    var body: some View {
        HStack(spacing: 26) {
            sheet(printed: true, caption: "打印面朝上")
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 16, weight: .light))
                .foregroundStyle(.secondary)
            sheet(printed: false, caption: "空白面朝向自己")
            Image(systemName: "arrow.right")
                .font(.system(size: 14, weight: .light))
                .foregroundStyle(.secondary)
            VStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 30, weight: .ultraLight))
                    .frame(height: 60)
                Text("放入后部托盘")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .underPageBackgroundColor))
        )
    }

    private func sheet(printed: Bool, caption: String) -> some View {
        VStack(spacing: 8) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white)
                    .frame(width: 44, height: 60)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                if printed {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<5, id: \.self) { i in
                            Capsule()
                                .fill(Color.black.opacity(0.22))
                                .frame(width: i == 4 ? 16 : 28, height: 2)
                        }
                    }
                    .padding(.top, 14)
                }
                Image(systemName: "triangle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 4)
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
