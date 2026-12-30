import Foundation
import AppKit

public enum CUPSError: LocalizedError {
    case commandFailed(String)
    case printerNotSelected
    case fileMissing(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let msg): return msg
        case .printerNotSelected: return "尚未选择目标打印机。"
        case .fileMissing(let path): return "找不到文件：\(path)"
        }
    }
}

public final class CUPSService {
    public static let shared = CUPSService()
    public static let canonRasterFilterPath = "/Library/Printers/Canon/BJPrinter/Filters/Raster2CanonIJ/Raster2CanonIJS.bundle"
    public static let canonCommandFilterPath = "/Library/Printers/Canon/BJPrinter/Filters/Command2CanonIJ.bundle"
    public static let canonUtilityPath = "/Library/Printers/Canon/BJPrinter/Utilities/CanonIJPrinterUtility.app"
    public static let pdfServiceName = "G3800 手动双面打印"

    public static var appTempDirectory: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("G3800PrintStudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func cleanupTempDirectory() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("G3800PrintStudio", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    private init() {}

    // MARK: - Shell Runner

    public struct CmdResult {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String
    }

    public func run(_ executable: String, _ arguments: [String]) async -> CmdResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                env["LC_ALL"] = "C"
                env["LANG"] = "C"
                proc.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    // Read stdout and stderr concurrently to avoid 64 KB pipe buffer deadlocks.
                    let group = DispatchGroup()
                    var outData = Data()
                    var errData = Data()
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    group.wait()
                    proc.waitUntilExit()
                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8) ?? ""
                    continuation.resume(returning: CmdResult(exitCode: proc.terminationStatus, stdout: outStr, stderr: errStr))
                } catch {
                    continuation.resume(returning: CmdResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }

    // MARK: - Pure Parsers (Public for Unit Tests)

    public static func parseCUPSKeyValues(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var i = raw.startIndex
        while i < raw.endIndex {
            while i < raw.endIndex && raw[i].isWhitespace { i = raw.index(after: i) }
            guard i < raw.endIndex else { break }

            let keyStart = i
            while i < raw.endIndex && raw[i] != "=" && !raw[i].isWhitespace {
                i = raw.index(after: i)
            }
            let key = String(raw[keyStart..<i])
            if i < raw.endIndex && raw[i] == "=" {
                i = raw.index(after: i)
                var val = ""
                if i < raw.endIndex && (raw[i] == "'" || raw[i] == "\"") {
                    let quote = raw[i]
                    i = raw.index(after: i)
                    let valStart = i
                    while i < raw.endIndex && raw[i] != quote {
                        i = raw.index(after: i)
                    }
                    val = String(raw[valStart..<i])
                    if i < raw.endIndex { i = raw.index(after: i) }
                } else {
                    let valStart = i
                    while i < raw.endIndex && !raw[i].isWhitespace {
                        i = raw.index(after: i)
                    }
                    val = String(raw[valStart..<i])
                }
                if !key.isEmpty { result[key] = val }
            }
        }
        return result
    }

    public static func summarizeCanonReasons(_ reasonsRaw: String) -> String {
        if reasonsRaw.isEmpty || reasonsRaw == "none" { return "" }
        let parts = reasonsRaw.split(separator: ",").map(String.init)
        var summary: [String] = []
        for r in parts {
            if r == "paused" {
                summary.append("队列已暂停")
            } else if r.hasPrefix("com.canon.ijprinter-eid-low-") {
                if r.contains("-out-0-") && r.contains("-low-0-") {
                    summary.append("墨水正常")
                } else if !r.contains("-out-0-") {
                    summary.append("墨水耗尽警告")
                } else {
                    summary.append("低墨量提示")
                }
            } else if r == "com.canon.ijprinter-setting-silent-on" {
                summary.append("静音已开")
            } else if r.hasPrefix("com.canon.ijprinter-setting-auto-power-off-") {
                let mins = r.replacingOccurrences(of: "com.canon.ijprinter-setting-auto-power-off-", with: "")
                if mins != "0" && mins != "off" {
                    summary.append("自动关机 \(mins)分钟")
                }
            } else if !r.hasPrefix("com.canon.ijprinter-") {
                summary.append(r)
            }
        }
        return summary.joined(separator: " · ")
    }

    public static func extractJobId(from lpStdout: String, printer: String) -> String {
        let pattern = NSRegularExpression.escapedPattern(for: printer) + "-\\d+"
        if let regex = try? NSRegularExpression(pattern: pattern),
           let m = regex.firstMatch(in: lpStdout, range: NSRange(lpStdout.startIndex..., in: lpStdout)),
           let range = Range(m.range, in: lpStdout) {
            return String(lpStdout[range])
        }
        return lpStdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parseCapabilities(fromLpoptionsL output: String, isCanonQueue: Bool) -> PrinterCapabilities {
        let hasCNIJMedia = output.contains("CNIJMediaType/")
        let hasCNIJQuality = output.contains("CNIJPrintMode2/") || output.contains("CNIJPrintQuality/")
        let hasMarginType = output.contains("CNIJMarginType/")
        let hasExt = output.contains("CNIJAmountOfExtension/")

        var pageTokens: [String] = []
        for line in output.components(separatedBy: .newlines) {
            if line.hasPrefix("PageSize/") || line.hasPrefix("media/") {
                if let colon = line.firstIndex(of: ":") {
                    let rhs = line[line.index(after: colon)...]
                    pageTokens = rhs.split(whereSeparator: { $0.isWhitespace }).map {
                        $0.hasPrefix("*") ? String($0.dropFirst()) : String($0)
                    }
                }
            }
        }

        let borderless4x6 = pageTokens.first(where: { $0 == "4x6.FullBleed" })
            ?? pageTokens.first(where: { $0.lowercased().contains("4x6") && ($0.lowercased().contains("fullbleed") || $0.lowercased().contains("borderless")) })
            ?? "4x6.FullBleed"
        let regular4x6 = pageTokens.first(where: { $0 == "4x6" })
            ?? pageTokens.first(where: { $0.lowercased().contains("4x6") && !$0.lowercased().contains("fullbleed") && !$0.lowercased().contains("borderless") })
            ?? "4x6"
        let a4 = pageTokens.first(where: { $0 == "A4" })
            ?? pageTokens.first(where: { $0.lowercased() == "iso_a4_210x297mm" })
            ?? "A4"

        let supportsMaint = isCanonQueue && FileManager.default.fileExists(atPath: canonCommandFilterPath)

        return PrinterCapabilities(
            supportsCanonCNIJ: hasCNIJMedia && hasCNIJQuality,
            supportsCanonMaintenance: supportsMaint,
            borderless4x6PageSize: borderless4x6,
            regular4x6PageSize: regular4x6,
            a4PageSize: a4,
            supportsMarginType: hasMarginType,
            supportsExtensionAmount: hasExt
        )
    }

    public static func parseUSBCanonBackendLine(_ output: String) -> DetectedUSBCanonDevice? {
        for line in output.components(separatedBy: .newlines) {
            guard line.lowercased().contains("usb://canon/") else { continue }
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count >= 2 else { continue }
            let uri = String(parts[1])
            var serial = ""
            if let range = uri.range(of: "serial=") {
                serial = String(uri[range.upperBound...])
            }
            var model = "Canon G3000/G3800"
            if let qStart = line.firstIndex(of: "\""),
               let qEnd = line[line.index(after: qStart)...].firstIndex(of: "\"") {
                model = String(line[line.index(after: qStart)..<qEnd])
            }
            return DetectedUSBCanonDevice(uri: uri, modelName: model, serial: serial)
        }
        return nil
    }

    public static func parseDefaultQueue(fromLpstatD output: String, knownQueues: [String]) -> String? {
        let knownSet = Set(knownQueues)
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if let colonIdx = line.lastIndex(where: { $0 == ":" || $0 == "：" }) {
                let candidate = line[line.index(after: colonIdx)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if knownSet.contains(candidate) {
                    return candidate
                }
            }
            if let lastTok = line.split(whereSeparator: { $0.isWhitespace }).last {
                let candidate = String(lastTok)
                if knownSet.contains(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    public static func parseActiveJobIds(fromLpstatO output: String) -> Set<String> {
        var ids: Set<String> = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if let first = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace }).first {
                ids.insert(String(first))
            }
        }
        return ids
    }

    // MARK: - Printer Discovery & Dynamic Capabilities

    public func fetchPrinters() async -> (printers: [PrinterInfo], jobs: [PrintJobInfo]) {
        async let eRes = run("/usr/bin/lpstat", ["-e"])
        async let dRes = run("/usr/bin/lpstat", ["-d"])
        async let oRes = run("/usr/bin/lpstat", ["-W", "not-completed", "-o"])

        let (eOut, dOut, oOut) = await (eRes.stdout, dRes.stdout, oRes.stdout)

        let queueNames = eOut
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let defaultQueue = Self.parseDefaultQueue(fromLpstatD: dOut, knownQueues: queueNames)

        var jobs: [PrintJobInfo] = []
        var jobCountMap: [String: Int] = [:]
        for line in oOut.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 3 else { continue }
            let jobId = String(parts[0])
            guard let dashIdx = jobId.lastIndex(of: "-") else { continue }
            let queue = String(jobId[..<dashIdx])
            let owner = String(parts[1])
            let size = String(parts[2])
            let timeStr = parts.count >= 4 ? String(parts[3]) : ""
            jobs.append(PrintJobInfo(jobId: jobId, queueName: queue, owner: owner, sizeBytes: size, submittedAt: timeStr))
            jobCountMap[queue, default: 0] += 1
        }

        var printers: [PrinterInfo] = []
        for queue in queueNames {
            // CRITICAL: Never list our own virtual IPP printer as a physical print destination (prevents infinite loops!)
            if queue == LocalIPPServer.virtualQueueName { continue }
            let optRes = await run("/usr/bin/lpoptions", ["-p", queue])
            let kv = Self.parseCUPSKeyValues(optRes.stdout)
            let uri = kv["device-uri"] ?? ""
            if uri.contains("127.0.0.1:\(LocalIPPServer.defaultPort)") { continue }
            let stateCode = Int(kv["printer-state"] ?? "") ?? 0
            let reasonsRaw = kv["printer-state-reasons"] ?? ""
            let summary = Self.summarizeCanonReasons(reasonsRaw)

            let state: PrinterConnectionState
            switch stateCode {
            case 3: state = .idle
            case 4: state = .printing(summary.isEmpty ? "正在输出" : summary)
            case 5: state = .paused(summary.isEmpty ? "队列已暂停" : summary)
            default: state = .unknown(summary)
            }

            printers.append(PrinterInfo(
                queueName: queue,
                uri: uri,
                isDefault: (queue == defaultQueue),
                state: state,
                statusMessage: summary,
                activeJobCount: jobCountMap[queue] ?? 0
            ))
        }

        printers.sort { a, b in
            let scoreA = (a.isCanon ? 100 : 0) + (a.isUSB ? 50 : 0) + (!a.state.isPaused ? 20 : 0) + (a.isDefault ? 10 : 0)
            let scoreB = (b.isCanon ? 100 : 0) + (b.isUSB ? 50 : 0) + (!b.state.isPaused ? 20 : 0) + (b.isDefault ? 10 : 0)
            if scoreA != scoreB { return scoreA > scoreB }
            return a.queueName < b.queueName
        }

        return (printers, jobs)
    }

    public func fetchCapabilities(for printer: PrinterInfo) async -> PrinterCapabilities {
        let res = await run("/usr/bin/lpoptions", ["-p", printer.queueName, "-l"])
        guard res.exitCode == 0 else {
            return printer.isCanon ? PrinterCapabilities() : .genericFallback
        }
        return Self.parseCapabilities(fromLpoptionsL: res.stdout, isCanonQueue: printer.isCanon)
    }

    public func checkEnvironment(printers: [PrinterInfo]) async -> SystemEnvironmentCheck {
        let fm = FileManager.default
        let hasRaster = fm.fileExists(atPath: Self.canonRasterFilterPath)
        let hasCmd = fm.fileExists(atPath: Self.canonCommandFilterPath)
        let hasUtil = fm.fileExists(atPath: Self.canonUtilityPath)
        let usbRes = await run("/usr/libexec/cups/backend/usb", [])
        let usbCanon = Self.parseUSBCanonBackendLine(usbRes.stdout)
        let hasCanonQ = printers.contains(where: { $0.isCanon })
        let virtStatus = await checkVirtualPrinterStatus()

        return SystemEnvironmentCheck(
            canonRasterDriverInstalled: hasRaster,
            canonCommandFilterInstalled: hasCmd,
            canonUtilityInstalled: hasUtil,
            detectedUSBCanon: usbCanon,
            hasAnyCanonQueue: hasCanonQ,
            pdfServiceStatus: checkPDFServiceStatus(),
            virtualPrinterInstalled: virtStatus.installed,
            virtualPrinterIsDefault: virtStatus.isDefault,
            appBundlePath: Bundle.main.bundleURL.path
        )
    }

    // MARK: - Zero-Sudo Virtual Duplex IPP Printer Management

    public func checkVirtualPrinterStatus() async -> (installed: Bool, isDefault: Bool) {
        async let eRes = run("/usr/bin/lpstat", ["-e"])
        async let dRes = run("/usr/bin/lpstat", ["-d"])
        let (eOut, dOut) = await (eRes.stdout, dRes.stdout)
        let queues = eOut
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let installed = queues.contains(LocalIPPServer.virtualQueueName)
        let defaultQ = Self.parseDefaultQueue(fromLpstatD: dOut, knownQueues: queues)
        return (installed, defaultQ == LocalIPPServer.virtualQueueName)
    }

    public func installVirtualDuplexPrinter(port: UInt16 = LocalIPPServer.defaultPort, setAsDefault: Bool) async throws {
        let uri = "ipp://127.0.0.1:\(port)/ipp/print"
        let res = await run("/usr/sbin/lpadmin", [
            "-p", LocalIPPServer.virtualQueueName,
            "-E",
            "-v", uri,
            "-m", "everywhere",
            "-D", LocalIPPServer.virtualDisplayName,
            "-L", "G3800 Print Studio 本地双面接管"
        ])
        if res.exitCode != 0 {
            let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CUPSError.commandFailed(err.isEmpty ? "安装虚拟双面打印机失败 (code \(res.exitCode))" : err)
        }
        if setAsDefault {
            try await setSystemDefaultPrinter(LocalIPPServer.virtualQueueName)
        }
    }

    public func removeVirtualDuplexPrinter(restoreDefaultTo physicalQueue: String?) async throws {
        let res = await run("/usr/sbin/lpadmin", ["-x", LocalIPPServer.virtualQueueName])
        if res.exitCode != 0 && !res.stderr.contains("does not exist") && !res.stderr.contains("不存在") {
            throw CUPSError.commandFailed(res.stderr.isEmpty ? "卸载虚拟打印机失败" : res.stderr)
        }
        if let physical = physicalQueue, !physical.isEmpty {
            try? await setSystemDefaultPrinter(physical)
        }
    }

    public func setSystemDefaultPrinter(_ queueName: String) async throws {
        let res = await run("/usr/bin/lpoptions", ["-d", queueName])
        if res.exitCode != 0 {
            throw CUPSError.commandFailed(res.stderr.isEmpty ? "设置默认打印机失败" : res.stderr)
        }
    }

    /// Builds sanitized CUPS options adapted to the selected printer's actual PPD capabilities
    public static func buildPrintOptions(
        pageSize: String,
        capabilities: PrinterCapabilities,
        mediaType: CanonMediaType,
        quality: CanonPrintQuality,
        borderless: Bool,
        extensionAmount: BorderlessExtension = .medium,
        grayscale: Bool = false
    ) -> [String: String] {
        var opts: [String: String] = [
            "PageSize": pageSize,
            "OutputOrder": "Normal"
        ]
        if capabilities.supportsCanonCNIJ {
            opts["CNIJMediaType"] = mediaType.rawValue
            for (k, v) in quality.cupsOptions { opts[k] = v }
            if capabilities.supportsMarginType {
                opts["CNIJMarginType"] = borderless ? "1" : "0"
            }
            if borderless && capabilities.supportsExtensionAmount {
                opts["CNIJAmountOfExtension"] = extensionAmount.rawValue
            }
            if grayscale {
                opts["CNIJGrayScale"] = "1"
                opts["CNIJGrayScaleCheckBox"] = "1"
            }
        } else if grayscale {
            opts["ColorModel"] = "Gray"
        }
        return opts
    }

    // MARK: - Printing & Queue Management

    public func submitPrintJob(
        pdfURL: URL,
        printer: String,
        jobTitle: String,
        copies: Int = 1,
        options: [String: String]
    ) async throws -> String {
        guard FileManager.default.fileExists(atPath: pdfURL.path) else {
            throw CUPSError.fileMissing(pdfURL.path)
        }
        var args: [String] = ["-d", printer, "-t", jobTitle]
        if copies > 1 {
            args += ["-n", "\(copies)"]
        }
        for key in options.keys.sorted() {
            if let val = options[key] {
                args += ["-o", "\(key)=\(val)"]
            }
        }
        args.append(pdfURL.path)

        let res = await run("/usr/bin/lp", args)
        if res.exitCode != 0 {
            let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CUPSError.commandFailed(err.isEmpty ? "lp 命令失败 (code \(res.exitCode))" : err)
        }
        return Self.extractJobId(from: res.stdout, printer: printer)
    }

    public func isJobActive(jobId: String) async -> Bool {
        guard !jobId.isEmpty else { return false }
        let res = await run("/usr/bin/lpstat", ["-W", "not-completed", "-o"])
        return Self.parseActiveJobIds(fromLpstatO: res.stdout).contains(jobId)
    }

    public func resumePrinter(_ queueName: String) async throws {
        let res = await run("/usr/sbin/cupsenable", [queueName])
        if res.exitCode != 0 {
            throw CUPSError.commandFailed(res.stderr.isEmpty ? "恢复队列失败" : res.stderr)
        }
        _ = await run("/usr/sbin/cupsaccept", [queueName])
    }

    public func cancelAllJobs(_ queueName: String) async throws {
        let res = await run("/usr/bin/cancel", ["-a", queueName])
        if res.exitCode != 0 && !res.stderr.contains("No jobs") && !res.stderr.contains("没有") {
            throw CUPSError.commandFailed(res.stderr.isEmpty ? "清空任务失败" : res.stderr)
        }
    }

    public func cancelJob(_ jobId: String) async throws {
        let res = await run("/usr/bin/cancel", [jobId])
        if res.exitCode != 0 {
            throw CUPSError.commandFailed(res.stderr.isEmpty ? "取消任务失败" : res.stderr)
        }
    }

    public func sendCUPSCommand(_ commandLine: String, printer: String, title: String) async throws -> String {
        let tmp = Self.appTempDirectory.appendingPathComponent("cmd_\(UUID().uuidString).cups")
        let body = "#CUPS-COMMAND\n\(commandLine)\n"
        try body.write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let res = await run("/usr/bin/lp", [
            "-d", printer,
            "-t", title,
            "-o", "document-format=application/vnd.cups-command",
            tmp.path
        ])
        if res.exitCode != 0 {
            throw CUPSError.commandFailed(res.stderr.isEmpty ? "发送维护指令失败" : res.stderr)
        }
        return Self.extractJobId(from: res.stdout, printer: printer)
    }

    // MARK: - External Official Utilities & Web Links

    @MainActor
    public func openCanonPrinterUtility() -> Bool {
        let url = URL(fileURLWithPath: Self.canonUtilityPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    @MainActor
    public func openCanonDriverDownloadPage() {
        if let url = URL(string: "https://ij.start.canon/") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public func openSystemPrinterSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public func openPrintCenter() {
        let candidates = [
            "/System/Applications/Utilities/Print Center.app",
            "/System/Library/CoreServices/Applications/Print Center.app"
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
            return
        }
        openSystemPrinterSettings()
    }

    @MainActor
    public func openImageCapture() {
        let url = URL(fileURLWithPath: "/System/Applications/Image Capture.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    @MainActor
    public func openCUPSWebUI() {
        if let url = URL(string: "http://localhost:631/printers/") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - macOS ⌘P -> PDF Services Integration

    public var pdfServicesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/PDF Services")
    }

    public var pdfServiceLinkURL: URL {
        pdfServicesDirectory.appendingPathComponent(Self.pdfServiceName)
    }

    public func checkPDFServiceStatus() -> PDFServiceStatus {
        let fm = FileManager.default
        let linkPath = pdfServiceLinkURL.path
        guard let dest = try? fm.destinationOfSymbolicLink(atPath: linkPath) else {
            return fm.fileExists(atPath: linkPath) ? .installedValid : .notInstalled
        }
        let currentBundle = Bundle.main.bundleURL.path
        if !fm.fileExists(atPath: dest) {
            return .installedStale(targetPath: dest)
        }
        if Bundle.main.bundleURL.pathExtension == "app" && dest != currentBundle {
            return .installedStale(targetPath: dest)
        }
        return .installedValid
    }

    public func isPDFServiceInstalled() -> Bool {
        checkPDFServiceStatus() != .notInstalled
    }

    public func installPDFService() throws -> String {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            throw CUPSError.commandFailed("请从打包后的 G3800 Print Studio.app 运行再安装系统 ⌘P 打印服务。")
        }
        try FileManager.default.createDirectory(at: pdfServicesDirectory, withIntermediateDirectories: true)
        if (try? FileManager.default.attributesOfItem(atPath: pdfServiceLinkURL.path)) != nil {
            try FileManager.default.removeItem(at: pdfServiceLinkURL)
        }
        try FileManager.default.createSymbolicLink(at: pdfServiceLinkURL, withDestinationURL: bundleURL)
        return pdfServiceLinkURL.path
    }

    public func removePDFService() throws {
        if (try? FileManager.default.attributesOfItem(atPath: pdfServiceLinkURL.path)) != nil {
            try FileManager.default.removeItem(at: pdfServiceLinkURL)
        }
    }
}
