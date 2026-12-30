import Foundation
import CoreGraphics
import PDFKit
import AppKit

public enum RenderError: LocalizedError, Equatable {
    case cannotOpenPDF
    case pdfEncrypted
    case cannotCreatePDFContext
    case emptyInput
    case invalidPageRange(String)

    public var errorDescription: String? {
        switch self {
        case .cannotOpenPDF: return "无法读取 PDF 文件，文件可能已损坏。"
        case .pdfEncrypted: return "此 PDF 已加密受密码保护，请先在「预览」中解锁另存后再打印。"
        case .cannotCreatePDFContext: return "创建输出 PDF 失败，请检查磁盘空间或保存权限。"
        case .emptyInput: return "没有可渲染的页面或图片。"
        case .invalidPageRange(let msg): return msg
        }
    }
}

public final class PDFRenderEngine {
    public static let mmToPt: CGFloat = 72.0 / 25.4
    public static let sizeA4 = CGSize(width: 595.28, height: 841.89)
    public static let size4x6 = CGSize(width: 288.0, height: 432.0)

    // MARK: - Page Range Parsing ("1-5, 8, 10-12")

    public static func parsePageRange(_ rangeText: String, totalPages: Int) throws -> [Int] {
        guard totalPages > 0 else { return [] }
        let trimmed = rangeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Array(1...totalPages)
        }
        var result: [Int] = []
        let tokens = trimmed
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "～", with: "-")
            .replacingOccurrences(of: "~", with: "-")
            .components(separatedBy: ",")
        for raw in tokens {
            let tok = raw.trimmingCharacters(in: .whitespaces)
            if tok.isEmpty { continue }
            if tok.contains("-") {
                let parts = tok.split(separator: "-", omittingEmptySubsequences: false)
                guard parts.count == 2,
                      let start = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                      let end = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                      start >= 1, end >= start, end <= totalPages
                else {
                    throw RenderError.invalidPageRange("无效的页码范围：\"\(tok)\"（文档共 \(totalPages) 页）")
                }
                result.append(contentsOf: start...end)
            } else {
                guard let single = Int(tok), single >= 1, single <= totalPages else {
                    throw RenderError.invalidPageRange("无效页码：\"\(tok)\"（文档共 \(totalPages) 页）")
                }
                result.append(single)
            }
        }
        if result.isEmpty {
            throw RenderError.invalidPageRange("未解析出任何有效页码")
        }
        return result
    }

    // MARK: - Multi-Copy Foolproof Duplex Planner (Empirically Calibrated for Canon G3800)
    //
    // Key guarantee for multi-copy odd-page documents (e.g. 5 pages x 2 copies):
    // - Double-sided front pages across all copies go FIRST: [1, 3, 1, 3]
    // - Single-sided trailing pages across all copies go AT THE TOP: [5, 5]
    // - Output tray bottom-to-top = [1, 3, 1, 3, 5, 5] -> user lifts top `copies` sheets (2 sheets of page 5) aside!
    // - Remaining stack flipped left-to-right (TOP stays UP) -> rear tray feeds [1, 3, 1, 3] -> Pass 2 prints [2, 4, 2, 4]!
    // - ALWAYS submit both passes with lp copies=1 so CUPS collation never corrupts stack order!

    public static func buildDuplexPlan(
        selectedPages: [Int],
        binding: DuplexBinding,
        copies: Int = 1,
        reversePass2: Bool = false
    ) -> DuplexPlan {
        let safeCopies = max(1, copies)
        let isOddCount = (selectedPages.count % 2 == 1)

        var singleDoubleFronts: [Int] = []
        var singleDoubleBacks: [Int] = []
        var isolatedSinglePage: Int? = nil

        let pairedLimit = isOddCount ? (selectedPages.count - 1) : selectedPages.count
        for idx in 0..<pairedLimit {
            if idx % 2 == 0 {
                singleDoubleFronts.append(selectedPages[idx])
            } else {
                singleDoubleBacks.append(selectedPages[idx])
            }
        }
        if isOddCount, let last = selectedPages.last {
            isolatedSinglePage = last
        }

        var pass1: [Int] = []
        var pass2: [Int] = []
        for _ in 0..<safeCopies {
            pass1.append(contentsOf: singleDoubleFronts)
            pass2.append(contentsOf: singleDoubleBacks)
        }
        var isolatedCount = 0
        if let solo = isolatedSinglePage {
            for _ in 0..<safeCopies {
                pass1.append(solo)
            }
            // Only need to warn/remove top sheets if there is actually a Pass 2!
            isolatedCount = pass2.isEmpty ? 0 : safeCopies
        }

        if reversePass2 {
            pass2.reverse()
        }

        return DuplexPlan(
            selectedPages: selectedPages,
            copies: safeCopies,
            pass1Pages: pass1,
            pass2Pages: pass2,
            pass2Rotate180: (binding == .shortEdge),
            isolatedTopSheetCount: isolatedCount
        )
    }

    // MARK: - Duplex Pass PDF Renderer (Properly Handles /Rotate 90/180/270 & Non-Zero MediaBox Origin!)

    public static func renderDuplexPassPDF(
        sourceURL: URL,
        pages: [Int],
        rotate180: Bool,
        fitToA4: Bool,
        to destURL: URL
    ) throws {
        guard let doc = PDFDocument(url: sourceURL) else { throw RenderError.cannotOpenPDF }
        if doc.isLocked { throw RenderError.pdfEncrypted }
        guard !pages.isEmpty else { throw RenderError.emptyInput }

        var defaultBox = CGRect(origin: .zero, size: sizeA4)
        guard let ctx = CGContext(destURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw RenderError.cannotCreatePDFContext
        }

        var renderedCount = 0
        for pageNum in pages {
            guard let page = doc.page(at: pageNum - 1) else { continue }
            // NOTE: PDFPage.draw(with: .mediaBox, to: ctx) ALREADY applies page.rotation and translates MediaBox.origin to (0,0)!
            // Therefore its drawn coordinate box is (0, 0, effectiveW, effectiveH) — NEVER double-concatenate page.transform!
            let rawBox = page.bounds(for: .mediaBox)
            let rot = ((page.rotation % 360) + 360) % 360
            let effectiveSize = (rot == 90 || rot == 270)
                ? CGSize(width: rawBox.height, height: rawBox.width)
                : rawBox.size
            guard effectiveSize.width > 0, effectiveSize.height > 0 else { continue }

            var targetBox = fitToA4
                ? CGRect(origin: .zero, size: sizeA4)
                : CGRect(origin: .zero, size: effectiveSize)

            let boxData = NSData(bytes: &targetBox, length: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(targetBox)
            ctx.saveGState()

            if rotate180 {
                ctx.translateBy(x: targetBox.width, y: targetBox.height)
                ctx.rotate(by: .pi)
            }

            if fitToA4 {
                // Keep strictly inside G3800 A4 ImageableArea (L/R 9.64, B 14.17, T 8.50)
                let printable = CGRect(x: 10, y: 15, width: sizeA4.width - 20, height: sizeA4.height - 25)
                let srcIsLand = effectiveSize.width > effectiveSize.height
                if srcIsLand {
                    let scale = min(printable.width / effectiveSize.height, printable.height / effectiveSize.width)
                    ctx.translateBy(x: printable.midX, y: printable.midY)
                    ctx.rotate(by: .pi / 2)
                    ctx.scaleBy(x: scale, y: scale)
                    ctx.translateBy(x: -effectiveSize.width / 2, y: -effectiveSize.height / 2)
                } else {
                    let scale = min(printable.width / effectiveSize.width, printable.height / effectiveSize.height)
                    let dw = effectiveSize.width * scale
                    let dh = effectiveSize.height * scale
                    ctx.translateBy(x: printable.midX - dw / 2, y: printable.midY - dh / 2)
                    ctx.scaleBy(x: scale, y: scale)
                }
            }

            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            ctx.endPDFPage()
            renderedCount += 1
        }
        ctx.closePDF()
        if renderedCount == 0 {
            try? FileManager.default.removeItem(at: destURL)
            throw RenderError.emptyInput
        }
    }

    public static func generateDuplexCalibrationPDFs(in dir: URL, binding: DuplexBinding) throws -> (side1: URL, side2: URL) {
        let s1 = dir.appendingPathComponent("g3800_calib_side1.pdf")
        let s2 = dir.appendingPathComponent("g3800_calib_side2.pdf")

        func drawCalib(url: URL, sideTitle: String, detail: String, color: NSColor, isRightBinding: Bool, rotate180: Bool) throws {
            var box = CGRect(origin: .zero, size: sizeA4)
            guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
                throw RenderError.cannotCreatePDFContext
            }
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            if rotate180 {
                ctx.translateBy(x: sizeA4.width, y: sizeA4.height)
                ctx.rotate(by: .pi)
            }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(box)

            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(3)
            ctx.stroke(box.insetBy(dx: 32, dy: 32))

            ctx.setFillColor(color.cgColor)
            ctx.move(to: CGPoint(x: sizeA4.width / 2, y: sizeA4.height - 60))
            ctx.addLine(to: CGPoint(x: sizeA4.width / 2 - 42, y: sizeA4.height - 130))
            ctx.addLine(to: CGPoint(x: sizeA4.width / 2 + 42, y: sizeA4.height - 130))
            ctx.closePath()
            ctx.fillPath()

            let bindX: CGFloat = isRightBinding ? (sizeA4.width - 68) : 68
            ctx.setStrokeColor(NSColor.systemRed.cgColor)
            ctx.setLineWidth(2)
            ctx.setLineDash(phase: 0, lengths: [8, 6])
            ctx.move(to: CGPoint(x: bindX, y: 60))
            ctx.addLine(to: CGPoint(x: bindX, y: sizeA4.height - 60))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let center = NSMutableParagraphStyle()
            center.alignment = .center

            ("▲  页眉 TOP（放回后进纸槽时此边保持朝上）  ▲" as NSString).draw(
                in: NSRect(x: 40, y: sizeA4.height - 178, width: sizeA4.width - 80, height: 36),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: color, .paragraphStyle: center]
            )
            (sideTitle as NSString).draw(
                in: NSRect(x: 40, y: sizeA4.height / 2 + 10, width: sizeA4.width - 80, height: 120),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 66), .foregroundColor: color, .paragraphStyle: center]
            )
            (detail as NSString).draw(
                in: NSRect(x: 60, y: sizeA4.height / 2 - 110, width: sizeA4.width - 120, height: 95),
                withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.darkGray, .paragraphStyle: center]
            )
            let bindLabel = isRightBinding ? "装订边（翻书右侧）→" : "← 装订边（翻书左侧）"
            let labelX: CGFloat = isRightBinding ? (sizeA4.width - 235) : 78
            (bindLabel as NSString).draw(
                at: NSPoint(x: labelX, y: sizeA4.height / 2 + 175),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 14), .foregroundColor: NSColor.systemRed]
            )
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
            ctx.endPDFPage()
            ctx.closePDF()
        }

        try drawCalib(
            url: s1,
            sideTitle: "第 1 面",
            detail: "打完后拿起来：像翻书一样「左右翻面」，空白面朝自己、页眉 TOP 保持朝上，放回后进纸槽。",
            color: .systemBlue,
            isRightBinding: false,
            rotate180: false
        )
        try drawCalib(
            url: s2,
            sideTitle: "第 2 面",
            detail: "校准成功标准（\(binding.rawValue)）：按装订方式翻页时两面文字均为正向，且红色装订线完全重合。",
            color: .systemGreen,
            isRightBinding: true,
            rotate180: (binding == .shortEdge)
        )
        return (s1, s2)
    }

    // MARK: - Image Loader Helper (Auto EXIF orientation + safe max size)

    /// Fast metadata-only pixel dimension lookup respecting EXIF orientation (5..8 swap width/height).
    public static func imagePixelSize(from url: URL) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return nil
        }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        if orientation >= 5 && orientation <= 8 {
            return (h, w)
        }
        return (w, h)
    }

    public static func loadCGImage(from url: URL, maxPixels: Int = 6000) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    // MARK: - 6-Inch (4x6) Photo PDF Renderer

    public static func render4x6PhotosPDF(
        items: [PhotoItem],
        autoRotate: Bool,
        fillMode: PhotoFillMode,
        borderless: Bool,
        marginMm: CGFloat,
        to destURL: URL
    ) throws {
        guard !items.isEmpty else { throw RenderError.emptyInput }
        var mediaBox = CGRect(origin: .zero, size: size4x6)
        guard let ctx = CGContext(destURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw RenderError.cannotCreatePDFContext
        }

        let inset: CGFloat = borderless ? 0 : max(marginMm * mmToPt, 12.0)
        var renderedPages = 0

        for item in items {
            guard let img = loadCGImage(from: item.url), img.width > 0, img.height > 0 else { continue }
            for _ in 0..<max(1, item.copies) {
                ctx.beginPDFPage(nil)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(mediaBox)

                let contentRect = mediaBox.insetBy(dx: inset, dy: inset)
                ctx.saveGState()
                ctx.clip(to: contentRect)
                ctx.interpolationQuality = .high

                let totalQuarterTurns = (item.quarterTurns % 4 + 4) % 4
                let orientedW = (totalQuarterTurns % 2 == 1) ? CGFloat(img.height) : CGFloat(img.width)
                let orientedH = (totalQuarterTurns % 2 == 1) ? CGFloat(img.width) : CGFloat(img.height)
                let shouldAutoRotate = autoRotate && (orientedW > orientedH)

                let targetRect: CGRect
                ctx.translateBy(x: contentRect.midX, y: contentRect.midY)
                if shouldAutoRotate {
                    ctx.rotate(by: .pi / 2)
                    targetRect = CGRect(
                        x: -contentRect.height / 2,
                        y: -contentRect.width / 2,
                        width: contentRect.height,
                        height: contentRect.width
                    )
                } else {
                    targetRect = CGRect(
                        x: -contentRect.width / 2,
                        y: -contentRect.height / 2,
                        width: contentRect.width,
                        height: contentRect.height
                    )
                }

                ctx.translateBy(
                    x: item.offsetX * targetRect.width * 0.5,
                    y: -item.offsetY * targetRect.height * 0.5
                )

                if totalQuarterTurns != 0 {
                    ctx.rotate(by: -CGFloat(totalQuarterTurns) * .pi / 2)
                }

                let baseScale: CGFloat
                switch fillMode {
                case .fill:
                    baseScale = max(targetRect.width / orientedW, targetRect.height / orientedH)
                case .fit:
                    baseScale = min(targetRect.width / orientedW, targetRect.height / orientedH)
                }
                let finalScale = baseScale * max(0.5, item.scale)
                let drawW = CGFloat(img.width) * finalScale
                let drawH = CGFloat(img.height) * finalScale
                ctx.draw(img, in: CGRect(x: -drawW / 2, y: -drawH / 2, width: drawW, height: drawH))

                ctx.restoreGState()
                ctx.endPDFPage()
                renderedPages += 1
            }
        }
        ctx.closePDF()
        if renderedPages == 0 {
            try? FileManager.default.removeItem(at: destURL)
            throw RenderError.emptyInput
        }
    }

    // MARK: - A4 Multi-Photo Collage Renderer

    public static func renderA4CollagePDF(
        items: [PhotoItem],
        cols: Int,
        rows: Int,
        marginMm: CGFloat,
        spacingMm: CGFloat,
        fillMode: PhotoFillMode,
        cutMarks: Bool,
        autoRotateCell: Bool,
        previewQuality: Bool = false,
        to destURL: URL
    ) throws {
        guard !items.isEmpty else { throw RenderError.emptyInput }
        let safeCols = max(1, min(6, cols))
        let safeRows = max(1, min(8, rows))
        let perPage = safeCols * safeRows

        let marginPt = max(marginMm * mmToPt, 14.5)
        let gapPt = max(0, spacingMm * mmToPt)
        let cellW = (sizeA4.width - 2 * marginPt - CGFloat(safeCols - 1) * gapPt) / CGFloat(safeCols)
        let cellH = (sizeA4.height - 2 * marginPt - CGFloat(safeRows - 1) * gapPt) / CGFloat(safeRows)
        guard cellW > 4, cellH > 4 else {
            throw RenderError.invalidPageRange("页边距或间距过大，网格无法容纳照片。")
        }

        var expanded: [PhotoItem] = []
        for item in items {
            for _ in 0..<max(1, item.copies) {
                expanded.append(item)
            }
        }

        var mediaBox = CGRect(origin: .zero, size: sizeA4)
        guard let ctx = CGContext(destURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw RenderError.cannotCreatePDFContext
        }

        var imageCache: [URL: CGImage] = [:]
        let maxPx = previewQuality ? 1400 : 6000
        var renderedImages = 0

        for pageStart in stride(from: 0, to: expanded.count, by: perPage) {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(mediaBox)

            for slot in 0..<perPage {
                let idx = pageStart + slot
                if idx >= expanded.count { break }
                let item = expanded[idx]
                let img: CGImage?
                if let cached = imageCache[item.url] {
                    img = cached
                } else if let loaded = loadCGImage(from: item.url, maxPixels: maxPx) {
                    imageCache[item.url] = loaded
                    img = loaded
                } else {
                    img = nil
                }
                guard let cgImg = img, cgImg.width > 0, cgImg.height > 0 else { continue }
                renderedImages += 1

                let r = slot / safeCols
                let c = slot % safeCols
                let x = marginPt + CGFloat(c) * (cellW + gapPt)
                let y = sizeA4.height - marginPt - CGFloat(r + 1) * cellH - CGFloat(r) * gapPt
                let cell = CGRect(x: x, y: y, width: cellW, height: cellH)

                ctx.saveGState()
                ctx.clip(to: cell)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(cell)
                ctx.interpolationQuality = .high
                ctx.translateBy(x: cell.midX, y: cell.midY)

                let imgIsLand = cgImg.width > cgImg.height
                let cellIsLand = cell.width > cell.height
                let rotate90 = autoRotateCell && (imgIsLand != cellIsLand)

                let targetW = rotate90 ? cell.height : cell.width
                let targetH = rotate90 ? cell.width : cell.height
                if rotate90 {
                    ctx.rotate(by: .pi / 2)
                }

                let scale: CGFloat
                switch fillMode {
                case .fill:
                    scale = max(targetW / CGFloat(cgImg.width), targetH / CGFloat(cgImg.height))
                case .fit:
                    scale = min(targetW / CGFloat(cgImg.width), targetH / CGFloat(cgImg.height))
                }
                let dw = CGFloat(cgImg.width) * scale
                let dh = CGFloat(cgImg.height) * scale
                ctx.draw(cgImg, in: CGRect(x: -dw / 2, y: -dh / 2, width: dw, height: dh))
                ctx.restoreGState()

                if cutMarks {
                    ctx.saveGState()
                    ctx.setStrokeColor(NSColor.gray.withAlphaComponent(0.65).cgColor)
                    ctx.setLineWidth(0.5)
                    ctx.setLineDash(phase: 0, lengths: [3, 3])
                    ctx.stroke(cell)
                    ctx.restoreGState()
                }
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        if renderedImages == 0 {
            try? FileManager.default.removeItem(at: destURL)
            throw RenderError.emptyInput
        }
    }

    // MARK: - 1:1 Exact Millimeter ID Photo Layout Calculator & Renderer

    public struct IDLayoutResult: Equatable {
        public let cols: Int
        public let rows: Int
        public let maxCount: Int
        public let rotated: Bool
        public let fitsPaper: Bool
        public let itemWidthPt: CGFloat
        public let itemHeightPt: CGFloat
        public let startX: CGFloat
        public let startY: CGFloat
        public let gapPt: CGFloat
    }

    public static func computeIDLayout(
        widthMm: CGFloat,
        heightMm: CGFloat,
        paper: IDPhotoPaper,
        gapMm: CGFloat
    ) -> IDLayoutResult {
        let paperSize = paper.sizePt
        let insets = paper.safeInsetsPt
        let availW = paperSize.width - insets.left - insets.right
        let availH = paperSize.height - insets.top - insets.bottom

        let safeW = widthMm.isFinite ? max(10, widthMm) : 25
        let safeH = heightMm.isFinite ? max(10, heightMm) : 35
        let safeGap = gapMm.isFinite ? max(0, gapMm) : 0

        let wPt = safeW * mmToPt
        let hPt = safeH * mmToPt
        let gapPt = safeGap * mmToPt

        let rawCNorm = (wPt <= availW) ? Int(floor((availW + gapPt) / (wPt + gapPt))) : 0
        let rawRNorm = (hPt <= availH) ? Int(floor((availH + gapPt) / (hPt + gapPt))) : 0
        let normCount = (rawCNorm > 0 && rawRNorm > 0) ? rawCNorm * rawRNorm : 0

        let rawCRot = (hPt <= availW) ? Int(floor((availW + gapPt) / (hPt + gapPt))) : 0
        let rawRRot = (wPt <= availH) ? Int(floor((availH + gapPt) / (wPt + gapPt))) : 0
        let rotCount = (rawCRot > 0 && rawRRot > 0) ? rawCRot * rawRRot : 0

        let fits = max(normCount, rotCount) > 0
        let rotate = rotCount > normCount
        let cols = fits ? (rotate ? rawCRot : rawCNorm) : 0
        let rows = fits ? (rotate ? rawRRot : rawRNorm) : 0
        let itemW = rotate ? hPt : wPt
        let itemH = rotate ? wPt : hPt

        let gridW = cols > 0 ? CGFloat(cols) * itemW + CGFloat(cols - 1) * gapPt : 0
        let gridH = rows > 0 ? CGFloat(rows) * itemH + CGFloat(rows - 1) * gapPt : 0
        let startX = insets.left + (availW - gridW) / 2.0
        let startY = insets.bottom + (availH - gridH) / 2.0

        return IDLayoutResult(
            cols: cols,
            rows: rows,
            maxCount: cols * rows,
            rotated: rotate,
            fitsPaper: fits,
            itemWidthPt: itemW,
            itemHeightPt: itemH,
            startX: startX,
            startY: startY,
            gapPt: gapPt
        )
    }

    @discardableResult
    public static func renderIDPhotoSheetPDF(
        photoURL: URL,
        widthMm: CGFloat,
        heightMm: CGFloat,
        paper: IDPhotoPaper,
        gapMm: CGFloat,
        count: Int,
        scale: CGFloat,
        offsetX: CGFloat,
        offsetY: CGFloat,
        showCutLines: Bool,
        whiteBorderMm: CGFloat,
        previewQuality: Bool = false,
        to destURL: URL
    ) throws -> IDLayoutResult {
        guard let img = loadCGImage(from: photoURL, maxPixels: previewQuality ? 1600 : 6000),
              img.width > 0, img.height > 0 else {
            throw RenderError.emptyInput
        }
        let layout = computeIDLayout(widthMm: widthMm, heightMm: heightMm, paper: paper, gapMm: gapMm)
        guard layout.fitsPaper && layout.maxCount > 0 else {
            throw RenderError.invalidPageRange("证件照尺寸超出当前纸张可打印区域。")
        }
        let targetCount = max(1, min(count, layout.maxCount))

        var mediaBox = CGRect(origin: .zero, size: paper.sizePt)
        guard let ctx = CGContext(destURL as CFURL, mediaBox: &mediaBox, nil) else {
            throw RenderError.cannotCreatePDFContext
        }

        let wPt = max(10, widthMm.isFinite ? widthMm : 25) * mmToPt
        let hPt = max(10, heightMm.isFinite ? heightMm : 35) * mmToPt
        let innerInset = min(max(0, whiteBorderMm.isFinite ? whiteBorderMm : 0) * mmToPt, min(wPt, hPt) * 0.4)

        ctx.beginPDFPage(nil)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(mediaBox)

        var drawn = 0
        for r in 0..<layout.rows {
            for c in 0..<layout.cols {
                if drawn >= targetCount { break }
                let visualRow = (layout.rows - 1) - r
                let cell = CGRect(
                    x: layout.startX + CGFloat(c) * (layout.itemWidthPt + layout.gapPt),
                    y: layout.startY + CGFloat(visualRow) * (layout.itemHeightPt + layout.gapPt),
                    width: layout.itemWidthPt,
                    height: layout.itemHeightPt
                )

                ctx.saveGState()
                let photoClip = cell.insetBy(dx: innerInset, dy: innerInset)
                ctx.clip(to: photoClip)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(photoClip)
                ctx.interpolationQuality = .high
                ctx.translateBy(x: cell.midX, y: cell.midY)
                if layout.rotated {
                    ctx.rotate(by: .pi / 2)
                }

                let innerW = max(4, wPt - 2 * innerInset)
                let innerH = max(4, hPt - 2 * innerInset)
                let baseScale = max(innerW / CGFloat(img.width), innerH / CGFloat(img.height))
                let finalScale = baseScale * max(0.5, scale)
                let dw = CGFloat(img.width) * finalScale
                let dh = CGFloat(img.height) * finalScale
                let dx = offsetX * innerW * 0.5
                let dy = -offsetY * innerH * 0.5
                ctx.draw(img, in: CGRect(x: -dw / 2 + dx, y: -dh / 2 + dy, width: dw, height: dh))
                ctx.restoreGState()

                if showCutLines {
                    ctx.saveGState()
                    ctx.setStrokeColor(NSColor.gray.withAlphaComponent(0.6).cgColor)
                    ctx.setLineWidth(0.4)
                    ctx.stroke(cell)
                    ctx.restoreGState()
                }
                drawn += 1
            }
        }

        ctx.endPDFPage()
        ctx.closePDF()
        return layout
    }
}
