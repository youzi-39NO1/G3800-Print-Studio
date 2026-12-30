import Foundation
import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import G3800Core

@MainActor
final class AppState: ObservableObject {
    @Published var selectedTab: AppTab = .duplex
    @Published var printers: [PrinterInfo] = []
    @Published var activeJobs: [PrintJobInfo] = []
    @Published var selectedPrinterQueue: String = "" {
        didSet {
            if oldValue != selectedPrinterQueue {
                lastProbedCapabilitiesQueue = nil
                Task { await refreshSelectedCapabilities(force: true) }
            }
        }
    }
    @Published var selectedCapabilities: PrinterCapabilities = PrinterCapabilities()
    @Published var envCheck: SystemEnvironmentCheck = SystemEnvironmentCheck()
    @Published var didInitialEnvCheck: Bool = false
    @Published var showSetupSheet: Bool = false
    @Published var isRefreshingPrinters: Bool = false

    @Published var toastMessage: String? = nil
    @Published var toastIsError: Bool = false
    @Published var pdfServiceStatus: PDFServiceStatus = .notInstalled
    @Published var ippServerRunning: Bool = false
    @Published var virtualPrinterInstalled: Bool = false
    @Published var virtualPrinterIsDefault: Bool = false

    let duplex = DuplexSession()
    let ippServer = LocalIPPServer()
    var onBringWindowToFront: (() -> Void)?

    private var refreshTimer: Timer?
    private var lastProbedCapabilitiesQueue: String? = nil

    var isPDFServiceInstalled: Bool {
        pdfServiceStatus != .notInstalled
    }

    var selectedPrinter: PrinterInfo? {
        printers.first { $0.queueName == selectedPrinterQueue } ?? printers.first
    }

    init() {
        pdfServiceStatus = CUPSService.shared.checkPDFServiceStatus()
        startVirtualIPPServer()
        Task { await refreshPrinters(checkEnv: true) }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshPrinters(silent: true, checkEnv: false)
            }
        }
    }

    func startVirtualIPPServer() {
        ippServer.onReceiveJob = { [weak self] job in
            Task { @MainActor [weak self] in
                self?.handleIncomingVirtualJob(job)
            }
        }
        ippServerRunning = ippServer.start()
    }

    func handleIncomingVirtualJob(_ job: IncomingVirtualPrintJob) {
        duplex.applyIncomingVirtualJob(job)
        selectedTab = .duplex
        onBringWindowToFront?()
        NSApp.activate(ignoringOtherApps: true)
        showToast("已接收「\(job.jobName)」")
    }

    func refreshPrinters(silent: Bool = false, checkEnv: Bool = false) async {
        if !silent { isRefreshingPrinters = true }
        if checkEnv {
            ArtworkCache.shared.reset()
        }
        let res = await CUPSService.shared.fetchPrinters()
        printers = res.printers
        activeJobs = res.jobs
        pdfServiceStatus = CUPSService.shared.checkPDFServiceStatus()
        let virt = await CUPSService.shared.checkVirtualPrinterStatus()
        virtualPrinterInstalled = virt.installed
        virtualPrinterIsDefault = virt.isDefault
        ippServerRunning = ippServer.running

        if selectedPrinterQueue.isEmpty || !printers.contains(where: { $0.queueName == selectedPrinterQueue }) {
            if let preferred = printers.first(where: { $0.isCanon && $0.isUSB })
                ?? printers.first(where: { $0.isCanon && !$0.state.isPaused })
                ?? printers.first(where: { $0.isCanon })
                ?? printers.first {
                selectedPrinterQueue = preferred.queueName
            } else {
                selectedPrinterQueue = ""
            }
        }
        if checkEnv || selectedPrinterQueue != lastProbedCapabilitiesQueue {
            await refreshSelectedCapabilities(force: checkEnv)
        }

        if checkEnv || !didInitialEnvCheck {
            envCheck = await CUPSService.shared.checkEnvironment(printers: printers)
            pdfServiceStatus = envCheck.pdfServiceStatus
            virtualPrinterInstalled = envCheck.virtualPrinterInstalled
            virtualPrinterIsDefault = envCheck.virtualPrinterIsDefault
            if !didInitialEnvCheck {
                didInitialEnvCheck = true
                if !envCheck.canonRasterDriverInstalled || printers.isEmpty {
                    showSetupSheet = true
                }
            }
        }
        if !silent { isRefreshingPrinters = false }
    }

    func refreshSelectedCapabilities(force: Bool = false) async {
        guard let printer = selectedPrinter else {
            lastProbedCapabilitiesQueue = nil
            selectedCapabilities = .genericFallback
            return
        }
        if !force && lastProbedCapabilitiesQueue == printer.queueName {
            return
        }
        lastProbedCapabilitiesQueue = printer.queueName
        selectedCapabilities = await CUPSService.shared.fetchCapabilities(for: printer)
    }

    func handleIncomingURLs(_ urls: [URL]) {
        if let pdf = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) {
            let suffix = UUID().uuidString.prefix(8)
            let copyURL = CUPSService.appTempDirectory
                .appendingPathComponent("Incoming_\(Int(Date().timeIntervalSince1970))_\(suffix)_\(pdf.lastPathComponent)")
            let targetURL: URL
            if (try? FileManager.default.copyItem(at: pdf, to: copyURL)) != nil {
                targetURL = copyURL
            } else {
                targetURL = pdf
            }
            duplex.loadPDF(targetURL)
            selectedTab = .duplex
            onBringWindowToFront?()
            showToast("已打开「\(pdf.lastPathComponent)」")
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func showToast(_ message: String, isError: Bool = false) {
        toastMessage = message
        toastIsError = isError
        let captured = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            if self?.toastMessage == captured {
                self?.toastMessage = nil
            }
        }
    }

    func installVirtualPrinter(setAsDefault: Bool) async {
        if !ippServer.running {
            startVirtualIPPServer()
        }
        guard ippServer.running else {
            showToast("本地端口 \(ippServer.port) 不可用", isError: true)
            return
        }
        do {
            try await CUPSService.shared.installVirtualDuplexPrinter(port: ippServer.port, setAsDefault: setAsDefault)
            await refreshPrinters(checkEnv: true)
            showToast(setAsDefault ? "系统打印接管已启用" : "虚拟打印机已安装")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func setVirtualPrinterAsDefault() async {
        do {
            try await CUPSService.shared.setSystemDefaultPrinter(LocalIPPServer.virtualQueueName)
            await refreshPrinters(checkEnv: true)
            showToast("已设为默认打印机")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func removeVirtualPrinter() async {
        do {
            let restoreTarget = virtualPrinterIsDefault ? selectedPrinter?.queueName : nil
            try await CUPSService.shared.removeVirtualDuplexPrinter(restoreDefaultTo: restoreTarget)
            await refreshPrinters(checkEnv: true)
            showToast("虚拟打印机已移除")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func resumeSelectedPrinter() async {
        guard let queue = selectedPrinter?.queueName else { return }
        do {
            try await CUPSService.shared.resumePrinter(queue)
            await refreshPrinters()
            showToast("队列已恢复")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func clearSelectedPrinterJobs() async {
        guard let queue = selectedPrinter?.queueName else { return }
        do {
            try await CUPSService.shared.cancelAllJobs(queue)
            await refreshPrinters()
            showToast("队列已清空")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func installOrRepairPDFService() {
        do {
            _ = try CUPSService.shared.installPDFService()
            pdfServiceStatus = CUPSService.shared.checkPDFServiceStatus()
            Task { await refreshPrinters(silent: true, checkEnv: true) }
            showToast("PDF 菜单入口已更新")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - File Dialog Helpers

    static func pickPDFFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择要打印的 PDF 文档"
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func pickImageFiles(multiple: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = multiple ? "选择一张或多张照片" : "选择证件照原图"
        panel.allowedContentTypes = [.image, .jpeg, .png, .heic, .tiff, .bmp]
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func pickSavePDFURL(defaultName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "导出高清排版 PDF"
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = defaultName
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct PDFKitPreview: NSViewRepresentable {
    let url: URL?
    var pageIndex: Int = 0

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePage
        v.displaysPageBreaks = true
        v.backgroundColor = NSColor.underPageBackgroundColor
        v.pageShadowsEnabled = true
        return v
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if let url {
            if nsView.document?.documentURL != url {
                nsView.document = PDFDocument(url: url)
            }
            if let doc = nsView.document, pageIndex >= 0, pageIndex < doc.pageCount,
               let page = doc.page(at: pageIndex) {
                nsView.go(to: page)
            }
        } else {
            nsView.document = nil
        }
    }
}
