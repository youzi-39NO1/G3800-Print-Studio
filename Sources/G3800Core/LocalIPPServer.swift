import Foundation
import Darwin

public struct IncomingVirtualPrintJob: Equatable {
    public let pdfURL: URL
    public let jobName: String
    public let sides: String        // "one-sided", "two-sided-long-edge", "two-sided-short-edge"
    public let copies: Int

    public init(pdfURL: URL, jobName: String, sides: String, copies: Int) {
        self.pdfURL = pdfURL
        self.jobName = jobName
        self.sides = sides
        self.copies = copies
    }

    public var suggestedBinding: DuplexBinding {
        sides == "two-sided-short-edge" ? .shortEdge : .longEdge
    }

    public var requestedSingleSided: Bool {
        sides == "one-sided"
    }
}

/// Pure-Swift local RFC 8010/8011 IPP/2.0 server listening strictly on 127.0.0.1.
/// Receives vector PDFs directly from macOS CUPS (`⌘P -> Print`) with zero sudo and zero raster loss.
public final class LocalIPPServer {
    public static let defaultPort: UInt16 = 16318
    public static let virtualQueueName = "G3800_Duplex_Virtual"
    public static let virtualDisplayName = "G3800 双面打印"
    public static let printerUUID = "urn:uuid:63800001-d09e-4800-a001-000000003800"
    private static let maxRequestBodyBytes = 256 * 1024 * 1024
    private static let maxRetainedJobMeta = 200

    public let port: UInt16
    public var onReceiveJob: ((IncomingVirtualPrintJob) -> Void)?

    private var serverFD: Int32 = -1
    private var isRunning = false
    private let lock = NSLock()
    private var nextJobId: Int32 = 1

    private struct JobMeta {
        var jobName: String
        var sides: String
        var copies: Int
        var completed: Bool
    }
    private var jobs: [Int32: JobMeta] = [:]

    public var printerURI: String {
        "ipp://127.0.0.1:\(port)/ipp/print"
    }

    public init(port: UInt16 = LocalIPPServer.defaultPort) {
        self.port = port
    }

    deinit {
        stop()
    }

    public var running: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning
    }

    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if isRunning {
            lock.unlock()
            return true
        }
        lock.unlock()

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            Darwin.close(fd)
            return false
        }
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            return false
        }

        lock.lock()
        serverFD = fd
        isRunning = true
        lock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.acceptLoop(fd: fd)
        }
        return true
    }

    public func stop() {
        lock.lock()
        let fd = serverFD
        serverFD = -1
        isRunning = false
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func acceptLoop(fd: Int32) {
        while running {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(fd, $0, &clientLen)
                }
            }
            if clientFD < 0 {
                if !running { break }
                continue
            }
            var yes: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 60, tv_usec: 0)
            setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    // MARK: - HTTP + IPP Connection Handler

    private func readSome(fd: Int32) -> Data? {
        var buf = [UInt8](repeating: 0, count: 65536)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        if n <= 0 { return nil }
        return Data(buf[0..<n])
    }

    private func sendAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer {
            Darwin.shutdown(fd, SHUT_WR)
            Darwin.close(fd)
        }

        var buffer = Data()
        let headerSep = Data("\r\n\r\n".utf8)
        while buffer.range(of: headerSep) == nil {
            guard let chunk = readSome(fd: fd) else { return }
            buffer.append(chunk)
            if buffer.count > 1_048_576 { return }
        }

        guard let sepRange = buffer.range(of: headerSep) else { return }
        let headerData = buffer[..<sepRange.lowerBound]
        var rest = Data(buffer[sepRange.upperBound...])

        guard let headerStr = String(data: headerData, encoding: .isoLatin1) else { return }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        if requestLine.hasPrefix("GET ") {
            let html = "<html><body><h3>G3800 Print Studio Virtual IPP Printer</h3><p>Status: Online</p></body></html>"
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            sendAll(fd: fd, data: Data(resp.utf8))
            return
        }

        if headers["expect"]?.lowercased() == "100-continue" {
            sendAll(fd: fd, data: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }

        let body: Data
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            guard let chunked = readChunkedBody(fd: fd, initial: rest) else {
                sendHTTPStatus(fd: fd, code: 400, reason: "Bad Request")
                return
            }
            body = chunked
        } else {
            guard let clen = Int(headers["content-length"] ?? "0"), clen >= 0 else {
                sendHTTPStatus(fd: fd, code: 400, reason: "Bad Request")
                return
            }
            guard clen <= Self.maxRequestBodyBytes else {
                sendHTTPStatus(fd: fd, code: 413, reason: "Payload Too Large")
                return
            }
            while rest.count < clen {
                guard let chunk = readSome(fd: fd) else {
                    sendHTTPStatus(fd: fd, code: 400, reason: "Bad Request")
                    return
                }
                rest.append(chunk)
            }
            body = rest.count > clen ? Data(rest.prefix(clen)) : rest
        }

        guard body.count >= 8 else {
            sendHTTPStatus(fd: fd, code: 400, reason: "Bad Request")
            return
        }
        let ippResp = processIPPRequest(body)
        let httpHeader = "HTTP/1.1 200 OK\r\nContent-Type: application/ipp\r\nContent-Length: \(ippResp.count)\r\nConnection: close\r\n\r\n"
        var out = Data(httpHeader.utf8)
        out.append(ippResp)
        sendAll(fd: fd, data: out)
    }

    private func sendHTTPStatus(fd: Int32, code: Int, reason: String) {
        let resp = "HTTP/1.1 \(code) \(reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        sendAll(fd: fd, data: Data(resp.utf8))
    }

    private func readChunkedBody(fd: Int32, initial: Data) -> Data? {
        var data = initial
        var out = Data()
        let crlf = Data("\r\n".utf8)
        let doubleCrlf = Data("\r\n\r\n".utf8)
        while true {
            while data.range(of: crlf) == nil {
                guard let chunk = readSome(fd: fd) else { return nil }
                data.append(chunk)
                if data.count > 65536 { return nil }
            }
            guard let nl = data.range(of: crlf) else { return nil }
            let sizeStr = String(data: data[..<nl.lowerBound], encoding: .ascii) ?? ""
            let hexPart = sizeStr.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            data.removeSubrange(..<nl.upperBound)
            guard !hexPart.isEmpty, let chunkSize = Int(hexPart, radix: 16), chunkSize >= 0 else {
                return nil
            }
            if chunkSize == 0 {
                // Drain final CRLF or optional HTTP trailers so close() does not send TCP RST.
                while !data.starts(with: crlf) && data.range(of: doubleCrlf) == nil {
                    guard let chunk = readSome(fd: fd) else { break }
                    data.append(chunk)
                    if data.count > 65536 { break }
                }
                return out
            }
            guard out.count + chunkSize <= Self.maxRequestBodyBytes else { return nil }
            while data.count < chunkSize + 2 {
                guard let chunk = readSome(fd: fd) else { return nil }
                data.append(chunk)
            }
            out.append(data.prefix(chunkSize))
            data.removeSubrange(..<(chunkSize + 2))
        }
    }

    public static func isValidPDFData(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let prefix = data.prefix(1024)
        return prefix.range(of: Data("%PDF-".utf8)) != nil
    }

    // MARK: - IPP Binary Parser & Responder (RFC 8010 / 8011)

    private struct ParsedIPP {
        let verMajor: UInt8
        let verMinor: UInt8
        let operationId: UInt16
        let requestId: UInt32
        let stringAttrs: [String: String]
        let intAttrs: [String: Int32]
        let payload: Data
    }

    private func parseIPP(_ data: Data) -> ParsedIPP? {
        guard data.count >= 8 else { return nil }
        let bytes = [UInt8](data)
        let verMajor = bytes[0]
        let verMinor = bytes[1]
        let opId = (UInt16(bytes[2]) << 8) | UInt16(bytes[3])
        let reqId = (UInt32(bytes[4]) << 24) | (UInt32(bytes[5]) << 16) | (UInt32(bytes[6]) << 8) | UInt32(bytes[7])

        var strAttrs: [String: String] = [:]
        var intAttrs: [String: Int32] = [:]
        var pos = 8
        var lastName = ""

        while pos < bytes.count {
            let tag = bytes[pos]
            pos += 1
            if tag == 0x03 { break } // end-of-attributes-tag
            if tag < 0x10 { continue } // group delimiter tag

            guard pos + 2 <= bytes.count else { break }
            let nameLen = Int((UInt16(bytes[pos]) << 8) | UInt16(bytes[pos + 1]))
            pos += 2
            guard pos + nameLen <= bytes.count else { break }
            let name: String
            if nameLen > 0 {
                name = String(bytes: bytes[pos..<(pos + nameLen)], encoding: .utf8) ?? ""
                lastName = name
            } else {
                name = lastName
            }
            pos += nameLen

            guard pos + 2 <= bytes.count else { break }
            let valLen = Int((UInt16(bytes[pos]) << 8) | UInt16(bytes[pos + 1]))
            pos += 2
            guard pos + valLen <= bytes.count else { break }
            let valSlice = bytes[pos..<(pos + valLen)]
            pos += valLen

            if (tag == 0x21 || tag == 0x23) && valLen == 4 {
                let v = (Int32(valSlice[valSlice.startIndex]) << 24)
                    | (Int32(valSlice[valSlice.startIndex + 1]) << 16)
                    | (Int32(valSlice[valSlice.startIndex + 2]) << 8)
                    | Int32(valSlice[valSlice.startIndex + 3])
                intAttrs[name] = v
            } else if tag >= 0x41 && tag <= 0x49 {
                if let s = String(bytes: valSlice, encoding: .utf8) {
                    strAttrs[name] = s
                }
            }
        }

        let payload = pos < data.count ? Data(data[pos...]) : Data()
        return ParsedIPP(
            verMajor: verMajor, verMinor: verMinor,
            operationId: opId, requestId: reqId,
            stringAttrs: strAttrs, intAttrs: intAttrs, payload: payload
        )
    }

    private func processIPPRequest(_ data: Data) -> Data {
        guard let req = parseIPP(data) else {
            return buildResponse(verMaj: 2, verMin: 0, status: 0x0400, reqId: 1)
        }

        switch req.operationId {
        case 0x000B: // Get-Printer-Attributes
            var pa = Data([0x04]) // printer-attributes-tag
            pa.append(ippStr(0x45, "printer-uri-supported", printerURI))
            pa.append(ippStr(0x44, "uri-security-supported", "none"))
            pa.append(ippStr(0x44, "uri-authentication-supported", "none"))
            pa.append(ippStr(0x42, "printer-name", Self.virtualQueueName))
            pa.append(ippStr(0x41, "printer-info", Self.virtualDisplayName))
            pa.append(ippStr(0x41, "printer-make-and-model", "Canon G3800 Duplex Studio"))
            pa.append(ippInt(0x23, "printer-state", 3)) // idle
            pa.append(ippStr(0x44, "printer-state-reasons", "none"))
            pa.append(ippMultiStr(0x44, "ipp-versions-supported", ["1.1", "2.0"]))
            pa.append(ippMultiInt(0x23, "operations-supported", [0x0002, 0x0004, 0x0005, 0x0006, 0x0008, 0x0009, 0x000A, 0x000B]))
            pa.append(ippStr(0x47, "charset-configured", "utf-8"))
            pa.append(ippStr(0x47, "charset-supported", "utf-8"))
            pa.append(ippStr(0x48, "natural-language-configured", "en"))
            pa.append(ippStr(0x48, "generated-natural-language-supported", "en"))
            pa.append(ippStr(0x49, "document-format-default", "application/pdf"))
            pa.append(ippMultiStr(0x49, "document-format-supported", ["application/pdf", "application/octet-stream"]))
            pa.append(ippBool("printer-is-accepting-jobs", true))
            pa.append(ippInt(0x21, "queued-job-count", 0))
            pa.append(ippStr(0x44, "pdl-override-supported", "attempted"))
            pa.append(ippInt(0x21, "printer-up-time", Int32(ProcessInfo.processInfo.systemUptime)))
            pa.append(ippStr(0x44, "compression-supported", "none"))
            pa.append(ippBool("color-supported", true))
            pa.append(ippStr(0x44, "media-default", "iso_a4_210x297mm"))
            pa.append(ippMultiStr(0x44, "media-supported", ["iso_a4_210x297mm", "na_letter_8.5x11in", "na_index-4x6_4x6in"]))
            pa.append(ippStr(0x44, "sides-default", "two-sided-long-edge"))
            pa.append(ippMultiStr(0x44, "sides-supported", ["one-sided", "two-sided-long-edge", "two-sided-short-edge"]))
            pa.append(ippStr(0x45, "printer-uuid", Self.printerUUID))
            return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x0000, reqId: req.requestId, extraGroups: pa)

        case 0x0004: // Validate-Job
            return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x0000, reqId: req.requestId)

        case 0x0005: // Create-Job
            let jobId: Int32
            let meta = JobMeta(
                jobName: req.stringAttrs["job-name"] ?? "未命名文档",
                sides: req.stringAttrs["sides"] ?? "two-sided-long-edge",
                copies: max(1, Int(req.intAttrs["copies"] ?? 1)),
                completed: false
            )
            lock.lock()
            jobId = nextJobId
            nextJobId += 1
            jobs[jobId] = meta
            pruneOldJobsLocked()
            lock.unlock()

            var ja = Data([0x02])
            ja.append(ippStr(0x45, "job-uri", "ipp://127.0.0.1:\(port)/ipp/jobs/\(jobId)"))
            ja.append(ippInt(0x21, "job-id", jobId))
            ja.append(ippInt(0x23, "job-state", 4)) // pending-held (awaiting Send-Document)
            ja.append(ippStr(0x44, "job-state-reasons", "none"))
            return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x0000, reqId: req.requestId, extraGroups: ja)

        case 0x0002, 0x0006: // Print-Job or Send-Document
            if !req.payload.isEmpty && !Self.isValidPDFData(req.payload) {
                return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x040A, reqId: req.requestId)
            }

            var jobId = req.intAttrs["job-id"] ?? 0
            var meta: JobMeta
            lock.lock()
            if jobId > 0, let existing = jobs[jobId] {
                meta = existing
                if meta.jobName == "未命名文档", let docName = req.stringAttrs["document-name"], !docName.isEmpty {
                    meta.jobName = docName
                }
                meta.completed = true
                jobs[jobId] = meta
            } else {
                jobId = nextJobId
                nextJobId += 1
                meta = JobMeta(
                    jobName: req.stringAttrs["job-name"] ?? req.stringAttrs["document-name"] ?? "未命名文档",
                    sides: req.stringAttrs["sides"] ?? "two-sided-long-edge",
                    copies: max(1, Int(req.intAttrs["copies"] ?? 1)),
                    completed: true
                )
                jobs[jobId] = meta
            }
            pruneOldJobsLocked()
            lock.unlock()

            if !req.payload.isEmpty {
                guard deliverIncomingPDF(payload: req.payload, meta: meta) else {
                    return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x0500, reqId: req.requestId)
                }
            }

            var ja = Data([0x02])
            ja.append(ippStr(0x45, "job-uri", "ipp://127.0.0.1:\(port)/ipp/jobs/\(jobId)"))
            ja.append(ippInt(0x21, "job-id", jobId))
            ja.append(ippInt(0x23, "job-state", 9)) // completed
            ja.append(ippStr(0x44, "job-state-reasons", "job-completed-successfully"))
            return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x0000, reqId: req.requestId, extraGroups: ja)

        case 0x0009: // Get-Job-Attributes
            let jobId = req.intAttrs["job-id"] ?? 1
            var ja = Data([0x02])
            ja.append(ippStr(0x45, "job-uri", "ipp://127.0.0.1:\(port)/ipp/jobs/\(jobId)"))
            ja.append(ippInt(0x21, "job-id", jobId))
            ja.append(ippInt(0x23, "job-state", 9))
            ja.append(ippStr(0x44, "job-state-reasons", "job-completed-successfully"))
            return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x0000, reqId: req.requestId, extraGroups: ja)

        case 0x0008, 0x000A: // Cancel-Job, Get-Jobs
            return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x0000, reqId: req.requestId)

        default:
            return buildResponse(verMaj: req.verMajor, verMin: req.verMinor, status: 0x0501, reqId: req.requestId)
        }
    }

    private func pruneOldJobsLocked() {
        guard jobs.count > Self.maxRetainedJobMeta else { return }
        let sortedKeys = jobs.keys.sorted()
        let overflow = jobs.count - Self.maxRetainedJobMeta
        for k in sortedKeys.prefix(overflow) {
            jobs.removeValue(forKey: k)
        }
    }

    private func deliverIncomingPDF(payload: Data, meta: JobMeta) -> Bool {
        let disallowed = CharacterSet(charactersIn: "/:\\\0").union(.controlCharacters)
        let cleaned = meta.jobName
            .components(separatedBy: disallowed)
            .joined(separator: "_")
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let base = cleaned.isEmpty ? "PrintJob" : String(cleaned.prefix(60))
        let suffix = UUID().uuidString.prefix(8)
        let fileURL = CUPSService.appTempDirectory
            .appendingPathComponent("VirtualPrint_\(Int(Date().timeIntervalSince1970))_\(suffix)_\(base).pdf")
        do {
            try payload.write(to: fileURL, options: .atomic)
            let job = IncomingVirtualPrintJob(
                pdfURL: fileURL,
                jobName: meta.jobName,
                sides: meta.sides,
                copies: meta.copies
            )
            onReceiveJob?(job)
            return true
        } catch {
            return false
        }
    }

    // MARK: - IPP Binary Encoding Helpers

    private func ippAttr(_ tag: UInt8, _ name: String, _ value: Data) -> Data {
        var d = Data([tag])
        let nb = Data(name.utf8)
        let nl = UInt16(nb.count).bigEndian
        let vl = UInt16(value.count).bigEndian
        withUnsafeBytes(of: nl) { d.append(contentsOf: $0) }
        d.append(nb)
        withUnsafeBytes(of: vl) { d.append(contentsOf: $0) }
        d.append(value)
        return d
    }

    private func ippStr(_ tag: UInt8, _ name: String, _ s: String) -> Data {
        ippAttr(tag, name, Data(s.utf8))
    }

    private func ippInt(_ tag: UInt8, _ name: String, _ n: Int32) -> Data {
        var be = n.bigEndian
        return ippAttr(tag, name, Data(bytes: &be, count: 4))
    }

    private func ippBool(_ name: String, _ b: Bool) -> Data {
        ippAttr(0x22, name, Data([b ? 1 : 0]))
    }

    private func ippMultiStr(_ tag: UInt8, _ name: String, _ values: [String]) -> Data {
        guard let first = values.first else { return Data() }
        var d = ippStr(tag, name, first)
        for v in values.dropFirst() {
            d.append(ippStr(tag, "", v))
        }
        return d
    }

    private func ippMultiInt(_ tag: UInt8, _ name: String, _ values: [Int32]) -> Data {
        guard let first = values.first else { return Data() }
        var d = ippInt(tag, name, first)
        for v in values.dropFirst() {
            d.append(ippInt(tag, "", v))
        }
        return d
    }

    private func buildResponse(verMaj: UInt8, verMin: UInt8, status: UInt16, reqId: UInt32, extraGroups: Data = Data()) -> Data {
        var d = Data([verMaj, verMin])
        var st = status.bigEndian
        var rid = reqId.bigEndian
        withUnsafeBytes(of: &st) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: &rid) { d.append(contentsOf: $0) }
        d.append(0x01) // operation-attributes-tag
        d.append(ippStr(0x47, "attributes-charset", "utf-8"))
        d.append(ippStr(0x48, "attributes-natural-language", "en"))
        d.append(extraGroups)
        d.append(0x03) // end-of-attributes-tag
        return d
    }
}
