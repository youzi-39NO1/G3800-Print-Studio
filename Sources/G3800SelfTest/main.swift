import Foundation
import CoreGraphics
import PDFKit
import AppKit
import ImageIO
import Darwin
import G3800Core

var passed = 0
var failed = 0

func expect(_ condition: Bool, _ msg: String, file: String = #fileID, line: Int = #line) {
    if condition {
        passed += 1
    } else {
        failed += 1
        fputs("❌ FAIL [\(file):\(line)] \(msg)\n", stderr)
    }
}

func runTest(_ name: String, _ body: () throws -> Void) {
    let beforeFail = failed
    do {
        try body()
        if failed == beforeFail {
            print("✅ PASS  \(name)")
        } else {
            print("❌ FAIL  \(name)")
        }
    } catch {
        failed += 1
        fputs("❌ ERROR \(name): \(error)\n", stderr)
    }
}

let testDir = FileManager.default.temporaryDirectory.appendingPathComponent("G3800SelfTest_\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: testDir) }

func makePNG(name: String, width: Int, height: Int, color: NSColor, transparentHalf: Bool = false) throws -> URL {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    if transparentHalf {
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        color.setFill()
        NSRect(x: 0, y: 0, width: width / 2, height: height).fill()
    } else {
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    let url = testDir.appendingPathComponent(name)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
    return url
}

func rasterizePDFPage(_ url: URL, pageIndex: Int = 0) -> (width: Int, height: Int, pixels: [UInt8])? {
    guard let doc = PDFDocument(url: url), let page = doc.page(at: pageIndex) else { return nil }
    let box = page.bounds(for: .mediaBox)
    let rot = ((page.rotation % 360) + 360) % 360
    let w = Int(round((rot == 90 || rot == 270) ? box.height : box.width))
    let h = Int(round((rot == 90 || rot == 270) ? box.width : box.height))
    var pixels = [UInt8](repeating: 255, count: w * h * 4)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: &pixels, width: w, height: h,
        bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    page.draw(with: .mediaBox, to: ctx)
    return (w, h, pixels)
}

print("========== G3800 Print Studio Automated Self-Test ==========")

// 1. Page Range Parsing
runTest("1. Page range parser (ASCII, Chinese punctuation, invalid bounds)") {
    expect(try PDFRenderEngine.parsePageRange("", totalPages: 5) == [1, 2, 3, 4, 5], "empty=all")
    expect(try PDFRenderEngine.parsePageRange("1, 3-5", totalPages: 6) == [1, 3, 4, 5], "standard range")
    expect(try PDFRenderEngine.parsePageRange("2，4～6", totalPages: 8) == [2, 4, 5, 6], "Chinese punctuation")
    var threw = false
    do { _ = try PDFRenderEngine.parsePageRange("0-3", totalPages: 5) } catch { threw = true }
    expect(threw, "page 0 should fail")
    threw = false
    do { _ = try PDFRenderEngine.parsePageRange("4-2", totalPages: 5) } catch { threw = true }
    expect(threw, "reversed range should fail")
    threw = false
    do { _ = try PDFRenderEngine.parsePageRange("1-9", totalPages: 5) } catch { threw = true }
    expect(threw, "out-of-range should fail")
}

// 2. Multi-copy Duplex Planning
runTest("2. Duplex planner (even, odd, 1-page, multi-copy odd stack safety)") {
    let p4 = PDFRenderEngine.buildDuplexPlan(selectedPages: [1, 2, 3, 4], binding: .longEdge, copies: 1)
    expect(p4.pass1Pages == [1, 3] && p4.pass2Pages == [2, 4] && p4.isolatedTopSheetCount == 0 && !p4.pass2Rotate180, "4p x1")

    let p5 = PDFRenderEngine.buildDuplexPlan(selectedPages: [1, 2, 3, 4, 5], binding: .shortEdge, copies: 1)
    expect(p5.pass1Pages == [1, 3, 5] && p5.pass2Pages == [2, 4] && p5.isolatedTopSheetCount == 1 && p5.pass2Rotate180, "5p x1 short-edge")

    let p5x2 = PDFRenderEngine.buildDuplexPlan(selectedPages: [1, 2, 3, 4, 5], binding: .longEdge, copies: 2)
    expect(p5x2.pass1Pages == [1, 3, 1, 3, 5, 5], "5p x2 pass1 groups solo sheets on top")
    expect(p5x2.pass2Pages == [2, 4, 2, 4], "5p x2 pass2 matches remaining stack")
    expect(p5x2.isolatedTopSheetCount == 2 && p5x2.sheetCount == 6, "5p x2 top isolated count=2")

    let p1x3 = PDFRenderEngine.buildDuplexPlan(selectedPages: [1], binding: .longEdge, copies: 3)
    expect(p1x3.pass1Pages == [1, 1, 1] && !p1x3.needsSecondPass && p1x3.isolatedTopSheetCount == 0, "1p x3 single-sided")
}

// 3. Rotated PDF (/Rotate 90) Rendering Verification
runTest("3. Rotated PDF (/Rotate 90 + short-edge 180° flip) pixel accuracy") {
    let srcURL = testDir.appendingPathComponent("src_unrot.pdf")
    var box = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
    let ctx = CGContext(srcURL as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    ctx.setFillColor(NSColor.systemRed.cgColor)
    ctx.fill(CGRect(x: 40, y: 700, width: 140, height: 100))
    ctx.endPDFPage()
    ctx.closePDF()

    let doc = PDFDocument(url: srcURL)!
    doc.page(at: 0)!.rotation = 90
    let rotURL = testDir.appendingPathComponent("src_rot90.pdf")
    doc.write(to: rotURL)

    let outFit = testDir.appendingPathComponent("out_rot90_fit.pdf")
    try PDFRenderEngine.renderDuplexPassPDF(sourceURL: rotURL, pages: [1], rotate180: false, fitToA4: true, to: outFit)
    let out180 = testDir.appendingPathComponent("out_rot90_180.pdf")
    try PDFRenderEngine.renderDuplexPassPDF(sourceURL: rotURL, pages: [1], rotate180: true, fitToA4: true, to: out180)

    func measureRed(_ url: URL) -> (count: Int, avgY: Double) {
        guard let img = rasterizePDFPage(url) else { return (0, 0) }
        var cnt = 0, sumY = 0
        for y in 0..<img.height {
            for x in 0..<img.width {
                let o = (y * img.width + x) * 4
                if img.pixels[o] > 180 && img.pixels[o+1] < 90 && img.pixels[o+2] < 90 {
                    cnt += 1; sumY += y
                }
            }
        }
        return (cnt, cnt > 0 ? Double(sumY) / Double(cnt) : 0)
    }

    let r1 = measureRed(outFit)
    let r2 = measureRed(out180)
    expect(r1.count > 5000, "rotated PDF rendered \(r1.count) red pixels (must not be blank)")
    expect(r2.count > 5000, "180° rotated PDF rendered \(r2.count) red pixels")
    expect(abs(r1.avgY - r2.avgY) > 200.0, "180° flip vertically inverted marker (\(r1.avgY) vs \(r2.avgY))")
}

// 4. 4x6 Borderless Photo + Transparent PNG Compositing
runTest("4. 4x6 borderless photo PDF (auto-rotate, copies, white alpha composite)") {
    let land = try makePNG(name: "land.png", width: 1200, height: 800, color: .systemBlue)
    let alpha = try makePNG(name: "alpha.png", width: 800, height: 1200, color: .systemGreen, transparentHalf: true)
    let items = [
        PhotoItem(url: land, filename: "land.png", pixelWidth: 1200, pixelHeight: 800, copies: 2),
        PhotoItem(url: alpha, filename: "alpha.png", pixelWidth: 800, pixelHeight: 1200, copies: 1)
    ]
    let out = testDir.appendingPathComponent("out_4x6.pdf")
    try PDFRenderEngine.render4x6PhotosPDF(items: items, autoRotate: true, fillMode: .fill, borderless: true, marginMm: 0, to: out)

    let doc = PDFDocument(url: out)
    expect(doc?.pageCount == 3, "expected 3 pages, got \(doc?.pageCount ?? -1)")
    let b = doc?.page(at: 0)?.bounds(for: .mediaBox) ?? .zero
    expect(abs(b.width - 288.0) < 0.1 && abs(b.height - 432.0) < 0.1, "exact 4x6 MediaBox")

    let img = rasterizePDFPage(out, pageIndex: 2)!
    let o = ((img.height / 2) * img.width + (img.width * 3 / 4)) * 4
    expect(img.pixels[o] > 240 && img.pixels[o+1] > 240 && img.pixels[o+2] > 240, "transparent PNG composites to white")
}

// 5. A4 Collage Pagination
runTest("5. A4 multi-photo collage pagination and exact A4 MediaBox") {
    let p = try makePNG(name: "c.png", width: 600, height: 400, color: .systemPurple)
    let items = (0..<5).map { PhotoItem(url: p, filename: "c\($0).png", pixelWidth: 600, pixelHeight: 400) }
    let out = testDir.appendingPathComponent("out_collage.pdf")
    try PDFRenderEngine.renderA4CollagePDF(
        items: items, cols: 2, rows: 2, marginMm: 10, spacingMm: 5,
        fillMode: .fill, cutMarks: true, autoRotateCell: true, to: out
    )
    let doc = PDFDocument(url: out)
    expect(doc?.pageCount == 2, "5 photos in 2x2 => 2 A4 pages")
    let b = doc?.page(at: 0)?.bounds(for: .mediaBox) ?? .zero
    expect(abs(b.width - 595.28) < 0.2 && abs(b.height - 841.89) < 0.2, "exact A4 MediaBox")
}

// 6. ID Photo Exact 1:1 Millimeter Geometry
runTest("6. ID photo 1:1 millimeter geometry strictly within PPD ImageableArea") {
    let l1 = PDFRenderEngine.computeIDLayout(widthMm: 25, heightMm: 35, paper: .photo4x6, gapMm: 3)
    expect(l1.maxCount == 10 && l1.cols == 2 && l1.rows == 5 && l1.rotated, "1-inch on 4x6 => 10 photos (2x5)")
    expect(abs(l1.itemWidthPt - 35.0 * PDFRenderEngine.mmToPt) < 0.05, "exact 35mm width")
    expect(abs(l1.itemHeightPt - 25.0 * PDFRenderEngine.mmToPt) < 0.05, "exact 25mm height")

    let gridRight = l1.startX + CGFloat(l1.cols) * l1.itemWidthPt + CGFloat(l1.cols - 1) * l1.gapPt
    let gridTop = l1.startY + CGFloat(l1.rows) * l1.itemHeightPt + CGFloat(l1.rows - 1) * l1.gapPt
    expect(l1.startX >= 9.64 && l1.startY >= 14.17 && gridRight <= 278.36 && gridTop <= 423.50, "strictly inside 4x6 ImageableArea")

    let l2 = PDFRenderEngine.computeIDLayout(widthMm: 35, heightMm: 49, paper: .photo4x6, gapMm: 3)
    expect(l2.maxCount == 4, "2-inch on 4x6 => 4 photos")

    let lA4 = PDFRenderEngine.computeIDLayout(widthMm: 25, heightMm: 35, paper: .a4, gapMm: 3)
    expect(lA4.maxCount >= 35, "1-inch on A4 => >= 35 photos (got \(lA4.maxCount))")

    let portrait = try makePNG(name: "id.png", width: 590, height: 826, color: .systemTeal)
    let out = testDir.appendingPathComponent("out_id.pdf")
    try PDFRenderEngine.renderIDPhotoSheetPDF(
        photoURL: portrait, widthMm: 25, heightMm: 35, paper: .photo4x6,
        gapMm: 3, count: 10, scale: 1.0, offsetX: 0, offsetY: 0,
        showCutLines: true, whiteBorderMm: 0, to: out
    )
    expect(PDFDocument(url: out)?.pageCount == 1, "ID sheet PDF rendered")
}

// 7. Locale-Independent CUPS Parsers & Generic Fallback
runTest("7. Locale-independent CUPS parsers (Chinese/English) & non-Canon fallback") {
    let rawOpts = "copies=1 device-uri=usb://Canon/G3000%20series?serial=A1B2C3 printer-info='Canon G3000 series' printer-location='书房的 Mac mini' printer-state=3 printer-state-reasons=com.canon.ijprinter-eid-low-0-out-0-unknown-0,com.canon.ijprinter-setting-silent-on,com.canon.ijprinter-setting-auto-power-off-60"
    let kv = CUPSService.parseCUPSKeyValues(rawOpts)
    expect(kv["device-uri"] == "usb://Canon/G3000%20series?serial=A1B2C3", "device-uri parsed")
    expect(kv["printer-info"] == "Canon G3000 series", "quoted printer-info parsed")
    expect(kv["printer-location"] == "书房的 Mac mini", "UTF-8 quoted location parsed")
    expect(kv["printer-state"] == "3", "printer-state parsed")

    let summary = CUPSService.summarizeCanonReasons(kv["printer-state-reasons"] ?? "")
    expect(summary.contains("墨水正常") && summary.contains("静音已开") && summary.contains("自动关机 60分钟"), "Canon status summary: \(summary)")

    expect(CUPSService.extractJobId(from: "请求id是Canon_G3000_series-34（1个文件）", printer: "Canon_G3000_series") == "Canon_G3000_series-34", "zh_CN lp job id")
    expect(CUPSService.extractJobId(from: "request id is Canon_G3000_series-35 (1 file(s))", printer: "Canon_G3000_series") == "Canon_G3000_series-35", "en_US lp job id")

    let genericCaps = CUPSService.parseCapabilities(fromLpoptionsL: "PageSize/Media Size: *A4 Letter\nColorModel/Color: *RGB Gray", isCanonQueue: false)
    expect(!genericCaps.supportsCanonCNIJ && !genericCaps.supportsCanonMaintenance, "non-Canon capabilities detected")
    let genericOpts = CUPSService.buildPrintOptions(pageSize: "A4", capabilities: genericCaps, mediaType: .photoPlusGlossyII, quality: .high, borderless: false, grayscale: true)
    expect(genericOpts["CNIJMediaType"] == nil && genericOpts["ColorModel"] == "Gray" && genericOpts["OutputOrder"] == "Normal", "non-Canon omits CNIJ keys")

    let usbDev = CUPSService.parseUSBCanonBackendLine(#"direct usb://Canon/G3000%20series?serial=A1B2C3 "Canon G3000 series" "Canon G3000 series""#)
    expect(usbDev?.serial == "A1B2C3" && usbDev?.modelName == "Canon G3000 series", "USB Canon parser")
}

// 8. End-to-End Live Host CUPS Discovery + Real cgpdftoraster Dry-Run
runTest("8. Live host CUPS discovery + real Canon PPD cgpdftoraster dry-run") {
    let sem = DispatchSemaphore(value: 0)
    var fetchedPrinters: [PrinterInfo] = []
    var envResult = SystemEnvironmentCheck()
    Task {
        let res = await CUPSService.shared.fetchPrinters()
        fetchedPrinters = res.printers
        envResult = await CUPSService.shared.checkEnvironment(printers: res.printers)
        sem.signal()
    }
    sem.wait()

    print("   [Live] Discovered \(fetchedPrinters.count) printers: \(fetchedPrinters.map { "\($0.queueName)(\($0.connectionBadge),\($0.state.label))" }.joined(separator: ", "))")
    print("   [Live] Canon raster driver=\(envResult.canonRasterDriverInstalled), cmdFilter=\(envResult.canonCommandFilterInstalled), usbCanon=\(envResult.detectedUSBCanon?.serial ?? "none")")

    let ppdPath = "/etc/cups/ppd/Canon_G3000_series.ppd"
    if FileManager.default.fileExists(atPath: ppdPath) {
        expect(fetchedPrinters.first?.queueName == "Canon_G3000_series", "Canon USB queue prioritized first")

        let imgURL = try makePNG(name: "photo.png", width: 1200, height: 800, color: .systemOrange)
        let fbPDF = testDir.appendingPathComponent("fb.pdf")
        try PDFRenderEngine.render4x6PhotosPDF(
            items: [PhotoItem(url: imgURL, filename: "photo.png", pixelWidth: 1200, pixelHeight: 800)],
            autoRotate: true, fillMode: .fill, borderless: true, marginMm: 0, to: fbPDF
        )
        let idPDF = testDir.appendingPathComponent("id.pdf")
        try PDFRenderEngine.renderIDPhotoSheetPDF(
            photoURL: imgURL, widthMm: 25, heightMm: 35, paper: .photo4x6,
            gapMm: 3, count: 10, scale: 1.0, offsetX: 0, offsetY: 0,
            showCutLines: true, whiteBorderMm: 0, to: idPDF
        )

        func runCupsFilter(pdf: URL, options: [String: String]) throws -> (Int32, String) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/cupsfilter")
            var args = ["-p", ppdPath, "-m", "application/vnd.cups-raster"]
            for (k, v) in options.sorted(by: { $0.key < $1.key }) { args += ["-o", "\(k)=\(v)"] }
            args.append(pdf.path)
            proc.arguments = args
            proc.standardOutput = FileHandle.nullDevice
            let errPipe = Pipe()
            proc.standardError = errPipe
            try proc.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: errData, encoding: .utf8) ?? "")
        }

        let canonCaps = PrinterCapabilities()
        let fbOpts = CUPSService.buildPrintOptions(pageSize: "4x6.FullBleed", capabilities: canonCaps, mediaType: .photoPlusGlossyII, quality: .high, borderless: true, extensionAmount: .medium)
        let (rc1, log1) = try runCupsFilter(pdf: fbPDF, options: fbOpts)
        expect(rc1 == 0 && log1.contains("Margins = [ 0 0 ]") && log1.contains("preTransformP=[1.03543"), "4x6 FullBleed rasterizes with 0 margins and 1.03543 bleed")

        let idOpts = CUPSService.buildPrintOptions(pageSize: "4x6", capabilities: canonCaps, mediaType: .photoPlusGlossyII, quality: .high, borderless: false)
        let (rc2, log2) = try runCupsFilter(pdf: idPDF, options: idOpts)
        expect(rc2 == 0 && log2.contains("preTransformP=0x0"), "1:1 ID photo rasterizes with preTransformP=0x0 (zero distortion)")
    }
}

// 9. End-to-End Real macOS CUPS -> Swift LocalIPPServer Virtual Duplex Printer Test
runTest("9. End-to-end CUPS -> Swift LocalIPPServer virtual duplex printer (zero sudo)") {
    let testPort: UInt16 = 16329
    let testQueue = "G3800_SelfTest_VirtIPP"
    let server = LocalIPPServer(port: testPort)
    var received: IncomingVirtualPrintJob? = nil
    let sem = DispatchSemaphore(value: 0)
    server.onReceiveJob = { job in
        received = job
        sem.signal()
    }
    expect(server.start(), "LocalIPPServer started on 127.0.0.1:\(testPort)")
    defer {
        let rm = Process()
        rm.executableURL = URL(fileURLWithPath: "/usr/sbin/lpadmin")
        rm.arguments = ["-x", testQueue]
        try? rm.run(); rm.waitUntilExit()
        server.stop()
    }

    // Register via lpadmin -m everywhere (no sudo)
    let add = Process()
    add.executableURL = URL(fileURLWithPath: "/usr/sbin/lpadmin")
    add.arguments = ["-p", testQueue, "-E", "-v", server.printerURI, "-m", "everywhere"]
    try add.run(); add.waitUntilExit()
    expect(add.terminationStatus == 0, "lpadmin -m everywhere succeeded without sudo")

    // Verify generated PPD exposes DuplexNoTumble & DuplexTumble
    let lpopt = Process()
    lpopt.executableURL = URL(fileURLWithPath: "/usr/bin/lpoptions")
    lpopt.arguments = ["-p", testQueue, "-l"]
    let pipe = Pipe(); lpopt.standardOutput = pipe
    try lpopt.run()
    let optOut = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    lpopt.waitUntilExit()
    expect(optOut.contains("DuplexNoTumble") && optOut.contains("DuplexTumble"), "Generated PPD exposes long-edge and short-edge duplex")

    // Build a 2-page PDF and submit via real macOS lp -o sides=two-sided-short-edge
    let pdf2 = testDir.appendingPathComponent("virt_2pages.pdf")
    var box = CGRect(origin: .zero, size: PDFRenderEngine.sizeA4)
    let c = CGContext(pdf2 as CFURL, mediaBox: &box, nil)!
    for _ in 1...2 { c.beginPDFPage(nil); c.endPDFPage() }
    c.closePDF()

    let lp = Process()
    lp.executableURL = URL(fileURLWithPath: "/usr/bin/lp")
    lp.arguments = ["-d", testQueue, "-t", "ShortEdgeMemo", "-o", "sides=two-sided-short-edge", pdf2.path]
    try lp.run(); lp.waitUntilExit()
    expect(lp.terminationStatus == 0, "lp submitted job to virtual IPP queue")

    let waitRes = sem.wait(timeout: .now() + 8.0)
    expect(waitRes == .success, "Swift LocalIPPServer received PDF within 8s")
    if let job = received {
        expect(job.sides == "two-sided-short-edge" && job.suggestedBinding == .shortEdge, "Detected sides=\(job.sides)")
        expect(job.jobName.contains("ShortEdgeMemo"), "Detected jobName=\(job.jobName)")
        expect(PDFDocument(url: job.pdfURL)?.pageCount == 2, "Received intact 2-page vector PDF")
        try? FileManager.default.removeItem(at: job.pdfURL)
    }
}

// 10. Regression: Exact CUPS Job-ID & Default-Queue Parsers (No Substring/Suffix Collisions)
runTest("10. Exact CUPS job-id & default-queue parsers (no substring/suffix false matches)") {
    let lpstatO = """
    Canon_G3000_series-30   alice   10240   Mon Dec 30 01:00:00 2026
    Canon_G3000_series-312  youzi   20480   Mon Dec 30 01:01:00 2026
    """
    let activeIds = CUPSService.parseActiveJobIds(fromLpstatO: lpstatO)
    expect(activeIds.contains("Canon_G3000_series-30"), "exact job id -30 matched")
    expect(!activeIds.contains("Canon_G3000_series-3"), "job id -3 MUST NOT match -30")
    expect(!activeIds.contains("Canon_G3000_series-31"), "job id -31 MUST NOT match -312")

    let queues = ["series", "Virtual", "Canon_G3000_series", "G3800_Duplex_Virtual"]
    expect(
        CUPSService.parseDefaultQueue(fromLpstatD: "系统默认目的位置：Canon_G3000_series\n", knownQueues: queues) == "Canon_G3000_series",
        "Chinese lpstat -d exact match (not suffix 'series')"
    )
    expect(
        CUPSService.parseDefaultQueue(fromLpstatD: "system default destination: G3800_Duplex_Virtual\n", knownQueues: queues) == "G3800_Duplex_Virtual",
        "English lpstat -d exact match (not suffix 'Virtual')"
    )
    expect(
        CUPSService.parseDefaultQueue(fromLpstatD: "no system default destination\n", knownQueues: queues) == nil,
        "no default destination returns nil"
    )
}

// 11. Regression: Non-Zero MediaBox.origin, ID Photo Orientation/Oversize, EXIF imagePixelSize
runTest("11. Non-zero MediaBox.origin, ID photo bounds/rotation & EXIF imagePixelSize") {
    // Non-zero MediaBox origin [100, 100, 300, 400]
    let offsetPDF = testDir.appendingPathComponent("offset_mediabox.pdf")
    var offsetBox = CGRect(x: 100, y: 100, width: 200, height: 300)
    let octx = CGContext(offsetPDF as CFURL, mediaBox: &offsetBox, nil)!
    octx.beginPDFPage(nil)
    octx.setFillColor(NSColor.systemRed.cgColor)
    octx.fill(CGRect(x: 100, y: 100, width: 200, height: 300))
    octx.endPDFPage()
    octx.closePDF()

    let outOffset = testDir.appendingPathComponent("offset_out.pdf")
    try PDFRenderEngine.renderDuplexPassPDF(sourceURL: offsetPDF, pages: [1], rotate180: false, fitToA4: true, to: outOffset)
    if let img = rasterizePDFPage(outOffset) {
        var redCount = 0
        for i in stride(from: 0, to: img.pixels.count, by: 4) {
            if img.pixels[i] > 180 && img.pixels[i+1] < 90 && img.pixels[i+2] < 90 { redCount += 1 }
        }
        expect(redCount > 50_000, "non-zero MediaBox.origin rendered \(redCount) red pixels")
    } else {
        expect(false, "failed to rasterize offset MediaBox PDF")
    }

    // ID photo 120x80mm on 4x6: only fits when rotated!
    let lRotOnly = PDFRenderEngine.computeIDLayout(widthMm: 120, heightMm: 80, paper: .photo4x6, gapMm: 3)
    expect(lRotOnly.fitsPaper && lRotOnly.rotated && lRotOnly.maxCount == 1, "120x80mm on 4x6 fits only when rotated")

    // ID photo 200x300mm on 4x6: does not fit either way!
    let lTooBig = PDFRenderEngine.computeIDLayout(widthMm: 200, heightMm: 300, paper: .photo4x6, gapMm: 3)
    expect(!lTooBig.fitsPaper && lTooBig.maxCount == 0, "200x300mm on 4x6 flagged as oversized")

    let sampleImg = try makePNG(name: "id_big.png", width: 400, height: 600, color: .systemBlue)
    var threwOversize = false
    do {
        _ = try PDFRenderEngine.renderIDPhotoSheetPDF(
            photoURL: sampleImg, widthMm: 200, heightMm: 300, paper: .photo4x6,
            gapMm: 3, count: 1, scale: 1, offsetX: 0, offsetY: 0,
            showCutLines: true, whiteBorderMm: 0,
            to: testDir.appendingPathComponent("should_fail.pdf")
        )
    } catch {
        threwOversize = true
    }
    expect(threwOversize, "oversized ID photo throws RenderError instead of clipping")

    // EXIF Orientation=6 (90° CW) JPEG swaps pixelWidth/pixelHeight in imagePixelSize
    let exifURL = testDir.appendingPathComponent("exif_rot6.jpg")
    if let cgSrc = PDFRenderEngine.loadCGImage(from: sampleImg, maxPixels: 600),
       let dest = CGImageDestinationCreateWithURL(exifURL as CFURL, "public.jpeg" as CFString, 1, nil) {
        CGImageDestinationAddImage(dest, cgSrc, [kCGImagePropertyOrientation: 6] as CFDictionary)
        CGImageDestinationFinalize(dest)
        let dims = PDFRenderEngine.imagePixelSize(from: exifURL)
        expect(dims?.width == 600 && dims?.height == 400, "EXIF orientation 6 swaps 400x600 -> 600x400 (got \(dims?.width ?? -1)x\(dims?.height ?? -1))")
    } else {
        expect(false, "failed to create EXIF test JPEG")
    }
}

// 12. Regression: LocalIPPServer RFC 4122 UUID, Chunked Transfer, Invalid/Truncated Payload Rejection
runTest("12. LocalIPPServer RFC 4122 UUID, chunked transfer & corrupt/non-PDF rejection") {
    let uuidRegex = try NSRegularExpression(pattern: #"^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#)
    let uuidStr = LocalIPPServer.printerUUID
    expect(
        uuidRegex.firstMatch(in: uuidStr, range: NSRange(uuidStr.startIndex..., in: uuidStr)) != nil,
        "printerUUID is valid RFC 4122 hex: \(uuidStr)"
    )
    expect(LocalIPPServer.isValidPDFData(Data("%PDF-1.4\n%%EOF\n".utf8)), "valid PDF header accepted")
    expect(!LocalIPPServer.isValidPDFData(Data("Not a PDF file".utf8)), "non-PDF payload rejected")

    let testPort: UInt16 = 16330
    let server = LocalIPPServer(port: testPort)
    var delivered: [IncomingVirtualPrintJob] = []
    let sem = DispatchSemaphore(value: 0)
    server.onReceiveJob = { job in
        delivered.append(job)
        sem.signal()
    }
    expect(server.start(), "LocalIPPServer started on 127.0.0.1:\(testPort)")
    defer { server.stop() }

    func buildPrintJobIPP(jobName: String, payload: Data) -> Data {
        func attr(_ tag: UInt8, _ name: String, _ val: String) -> Data {
            var d = Data([tag])
            let nb = Data(name.utf8), vb = Data(val.utf8)
            var nl = UInt16(nb.count).bigEndian, vl = UInt16(vb.count).bigEndian
            withUnsafeBytes(of: &nl) { d.append(contentsOf: $0) }; d.append(nb)
            withUnsafeBytes(of: &vl) { d.append(contentsOf: $0) }; d.append(vb)
            return d
        }
        var d = Data([0x02, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01]) // IPP 2.0 Print-Job reqId=1
        d.append(0x01) // operation-attributes
        d.append(attr(0x47, "attributes-charset", "utf-8"))
        d.append(attr(0x48, "attributes-natural-language", "en"))
        d.append(attr(0x45, "printer-uri", server.printerURI))
        d.append(attr(0x42, "job-name", jobName))
        d.append(0x03) // end-of-attributes
        d.append(payload)
        return d
    }

    func sendRaw(port: UInt16, bytes: Data) -> Data {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { return Data() }
        bytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                var sent = 0
                while sent < bytes.count {
                    let n = Darwin.send(fd, base.advanced(by: sent), bytes.count - sent, 0)
                    if n <= 0 { break }
                    sent += n
                }
            }
        }
        Darwin.shutdown(fd, SHUT_WR)
        var resp = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            resp.append(contentsOf: buf[0..<n])
        }
        return resp
    }

    func makeChunkedHTTP(_ body: Data, complete: Bool) -> Data {
        var req = Data("POST /ipp/print HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/ipp\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        let mid = max(1, body.count / 2)
        let p1 = body.prefix(mid)
        let p2 = body.dropFirst(mid)
        req.append(Data("\(String(p1.count, radix: 16))\r\n".utf8))
        req.append(p1)
        req.append(Data("\r\n".utf8))
        if complete {
            req.append(Data("\(String(p2.count, radix: 16))\r\n".utf8))
            req.append(p2)
            req.append(Data("\r\n0\r\n\r\n".utf8))
        }
        return req
    }

    // 12a. Non-PDF payload -> IPP status 0x040A, NOT delivered
    let badIPP = buildPrintJobIPP(jobName: "BadDoc", payload: Data("NOT A PDF".utf8))
    let badResp = sendRaw(port: testPort, bytes: makeChunkedHTTP(badIPP, complete: true))
    if let sep = badResp.range(of: Data("\r\n\r\n".utf8)) {
        let ippBody = [UInt8](badResp[sep.upperBound...])
        expect(ippBody.count >= 4 && ippBody[2] == 0x04 && ippBody[3] == 0x0A, "non-PDF returns IPP 0x040A")
    } else {
        expect(false, "missing HTTP response for non-PDF")
    }
    expect(delivered.isEmpty, "non-PDF not delivered")

    // 12b. Truncated chunked stream -> HTTP 400, NOT delivered
    let validPDF = Data("%PDF-1.4\n1 0 obj<<>>endobj\n%%EOF\n".utf8)
    let truncIPP = buildPrintJobIPP(jobName: "TruncDoc", payload: validPDF)
    let truncResp = sendRaw(port: testPort, bytes: makeChunkedHTTP(truncIPP, complete: false))
    let truncStr = String(data: truncResp, encoding: .isoLatin1) ?? ""
    expect(truncStr.contains("400 Bad Request"), "truncated chunked upload returns HTTP 400")
    expect(delivered.isEmpty, "truncated upload not delivered")

    // 12c. Valid chunked PDF with traversal jobName -> HTTP 200 + IPP 0x0000 + sanitized filename
    let goodIPP = buildPrintJobIPP(jobName: "../evil/doc:1", payload: validPDF)
    let goodResp = sendRaw(port: testPort, bytes: makeChunkedHTTP(goodIPP, complete: true))
    if let sep = goodResp.range(of: Data("\r\n\r\n".utf8)) {
        let ippBody = [UInt8](goodResp[sep.upperBound...])
        expect(ippBody.count >= 4 && ippBody[2] == 0x00 && ippBody[3] == 0x00, "valid chunked PDF returns IPP 0x0000")
    } else {
        expect(false, "missing HTTP response for valid PDF")
    }
    expect(sem.wait(timeout: .now() + 3.0) == .success, "valid chunked PDF delivered")
    if let job = delivered.first {
        expect(!job.pdfURL.lastPathComponent.contains("..") && !job.pdfURL.lastPathComponent.contains(":"), "sanitized filename: \(job.pdfURL.lastPathComponent)")
        try? FileManager.default.removeItem(at: job.pdfURL)
    }
}

print("============================================================")
print("Assertions passed: \(passed), failed: \(failed)")
exit(failed == 0 ? 0 : 1)
