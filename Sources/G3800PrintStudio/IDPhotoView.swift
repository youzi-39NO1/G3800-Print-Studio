import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import G3800Core

struct IDPhotoView: View {
    @EnvironmentObject var appState: AppState

    @State private var photoURL: URL? = nil
    @State private var selectedPresetId: String = "1inch"
    @State private var customWidthMm: Double = 25.0
    @State private var customHeightMm: Double = 35.0
    @State private var paper: IDPhotoPaper = .photo4x6
    @State private var gapMm: Double = 3.0
    @State private var whiteBorderMm: Double = 0.0
    @State private var showCutLines: Bool = true
    @State private var fillAllSlots: Bool = true
    @State private var customCount: Int = 8

    @State private var cropScale: Double = 1.0
    @State private var cropOffsetX: Double = 0.0
    @State private var cropOffsetY: Double = 0.0

    @State private var mediaType: CanonMediaType = .photoPlusGlossyII
    @State private var quality: CanonPrintQuality = .high

    @State private var previewPDFURL: URL? = nil
    @State private var isDropTargeted: Bool = false
    @State private var isPrinting: Bool = false
    @State private var previewTask: Task<Void, Never>? = nil

    private var activePreset: IDPhotoPreset {
        IDPhotoPreset.presets.first { $0.id == selectedPresetId } ?? IDPhotoPreset.presets[0]
    }

    private var activeWidthMm: CGFloat {
        selectedPresetId == "custom" ? CGFloat(customWidthMm) : activePreset.widthMm
    }

    private var activeHeightMm: CGFloat {
        selectedPresetId == "custom" ? CGFloat(customHeightMm) : activePreset.heightMm
    }

    private var layoutInfo: PDFRenderEngine.IDLayoutResult {
        PDFRenderEngine.computeIDLayout(
            widthMm: activeWidthMm,
            heightMm: activeHeightMm,
            paper: paper,
            gapMm: CGFloat(gapMm)
        )
    }

    private var effectiveCount: Int {
        guard layoutInfo.fitsPaper && layoutInfo.maxCount > 0 else { return 0 }
        return fillAllSlots ? layoutInfo.maxCount : max(1, min(customCount, layoutInfo.maxCount))
    }

    var body: some View {
        Workspace {
            canvas
        } inspector: {
            inspector
        } footer: {
            footer
        }
        .onChange(of: layoutInfo.maxCount) { newMax in
            if newMax > 0 && customCount > newMax {
                customCount = newMax
            } else if customCount < 1 {
                customCount = 1
            }
        }
        .onChange(of: selectedPresetId) { _ in rebuildPreview() }
        .onChange(of: customWidthMm) { _ in rebuildPreview() }
        .onChange(of: customHeightMm) { _ in rebuildPreview() }
        .onChange(of: paper) { _ in rebuildPreview() }
        .onChange(of: gapMm) { _ in rebuildPreview() }
        .onChange(of: whiteBorderMm) { _ in rebuildPreview() }
        .onChange(of: showCutLines) { _ in rebuildPreview() }
        .onChange(of: fillAllSlots) { _ in rebuildPreview() }
        .onChange(of: customCount) { _ in rebuildPreview() }
        .onChange(of: cropScale) { _ in rebuildPreview() }
        .onChange(of: cropOffsetX) { _ in rebuildPreview() }
        .onChange(of: cropOffsetY) { _ in rebuildPreview() }
    }

    // MARK: - Canvas

    private var canvas: some View {
        ZStack {
            if let url = previewPDFURL {
                PDFKitPreview(url: url)
            } else {
                EmptyCanvas(
                    symbol: "person.crop.square",
                    title: "选择证件照",
                    message: "按实际毫米尺寸排满整张相纸，不做无边距放大。",
                    actionTitle: "选择照片…",
                    action: {
                        if let u = AppState.pickImageFiles(multiple: false).first {
                            loadPhoto(u)
                        }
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
            specSection
            paperSection
            cropSection
            outputSection
        }
    }

    @ViewBuilder
    private var specSection: some View {
        Section {
            Picker("规格", selection: $selectedPresetId) {
                ForEach(IDPhotoPreset.presets) { p in
                    if p.id == "custom" {
                        Text(p.name).tag(p.id)
                    } else {
                        Text("\(p.name)  \(Int(p.widthMm)) × \(Int(p.heightMm)) mm").tag(p.id)
                    }
                }
            }
            if selectedPresetId == "custom" {
                LabeledContent("宽度") {
                    HStack(spacing: 4) {
                        TextField("", value: $customWidthMm, format: .number)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                        Text("mm").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("高度") {
                    HStack(spacing: 4) {
                        TextField("", value: $customHeightMm, format: .number)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                        Text("mm").foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("规格")
        } footer: {
            if !layoutInfo.fitsPaper {
                Text("当前尺寸超出所选纸张可打印区域。")
                    .foregroundStyle(.red)
            } else {
                Text(activePreset.note)
            }
        }
    }

    @ViewBuilder
    private var paperSection: some View {
        Section("排列") {
            Picker("纸张", selection: $paper) {
                ForEach(IDPhotoPaper.allCases) { p in
                    Text(p.rawValue).tag(p)
                }
            }
            .pickerStyle(.segmented)

            Toggle("铺满整页（\(layoutInfo.maxCount) 张）", isOn: $fillAllSlots)
            if !fillAllSlots {
                LabeledContent("张数") {
                    Stepper("\(effectiveCount)", value: $customCount, in: 1...max(1, layoutInfo.maxCount))
                }
            }
            SliderRow(title: "间距", value: $gapMm, range: 1...8, step: 0.5, format: { String(format: "%.1f mm", $0) })
            SliderRow(title: "内白边", value: $whiteBorderMm, range: 0...3, step: 0.5, format: { String(format: "%.1f mm", $0) })
            Toggle("裁切线", isOn: $showCutLines)
        }
    }

    @ViewBuilder
    private var cropSection: some View {
        Section {
            SliderRow(title: "缩放", value: $cropScale, range: 1.0...2.2, format: { "\(Int($0 * 100))%" })
            SliderRow(title: "水平", value: $cropOffsetX, range: -0.8...0.8, format: { String(format: "%+.2f", $0) })
            SliderRow(title: "垂直", value: $cropOffsetY, range: -0.8...0.8, format: { String(format: "%+.2f", $0) })
        } header: {
            HStack {
                Text("构图")
                Spacer()
                Button("复位") {
                    cropScale = 1.0
                    cropOffsetX = 0.0
                    cropOffsetY = 0.0
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var outputSection: some View {
        Section("纸张") {
            Picker("类型", selection: $mediaType) {
                ForEach(CanonMediaType.allCases) { m in
                    Text(m.displayName).tag(m)
                }
            }
            Picker("质量", selection: $quality) {
                ForEach(CanonPrintQuality.allCases) { q in
                    Text(q.displayName).tag(q)
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            FooterStatus(
                text: layoutInfo.fitsPaper
                    ? "\(Int(activeWidthMm)) × \(Int(activeHeightMm)) mm · \(effectiveCount) 张 · 实际尺寸"
                    : "尺寸超出当前纸张可打印区域",
                busy: isPrinting
            )

            Button {
                printIDSheet()
            } label: {
                Text("打印")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(photoURL == nil || !layoutInfo.fitsPaper || appState.selectedPrinter == nil || isPrinting)

            HStack {
                Button(photoURL == nil ? "选择照片…" : "更换照片…") {
                    if let u = AppState.pickImageFiles(multiple: false).first {
                        loadPhoto(u)
                    }
                }
                Spacer()
                Button("导出 PDF…") {
                    exportPDF()
                }
                .disabled(photoURL == nil || !layoutInfo.fitsPaper)
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }

    // MARK: - Actions

    private func loadPhoto(_ url: URL) {
        guard PDFRenderEngine.imagePixelSize(from: url) != nil else {
            appState.showToast("不支持该文件格式", isError: true)
            return
        }
        photoURL = url
        rebuildPreview()
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    loadPhoto(url)
                }
            }
            return true
        }
        return false
    }

    private func renderToURL(_ url: URL, previewQuality: Bool = false) throws {
        guard let src = photoURL else { throw RenderError.emptyInput }
        _ = try PDFRenderEngine.renderIDPhotoSheetPDF(
            photoURL: src,
            widthMm: activeWidthMm,
            heightMm: activeHeightMm,
            paper: paper,
            gapMm: CGFloat(gapMm),
            count: effectiveCount,
            scale: CGFloat(cropScale),
            offsetX: CGFloat(cropOffsetX),
            offsetY: CGFloat(cropOffsetY),
            showCutLines: showCutLines,
            whiteBorderMm: CGFloat(whiteBorderMm),
            previewQuality: previewQuality,
            to: url
        )
    }

    private func rebuildPreview() {
        previewTask?.cancel()
        guard photoURL != nil else { return }
        let previousURL = previewPDFURL
        guard layoutInfo.fitsPaper else {
            previewPDFURL = nil
            if let old = previousURL { try? FileManager.default.removeItem(at: old) }
            return
        }
        let src = photoURL!
        let w = activeWidthMm, h = activeHeightMm, p = paper, g = CGFloat(gapMm)
        let cnt = effectiveCount, sc = CGFloat(cropScale), ox = CGFloat(cropOffsetX), oy = CGFloat(cropOffsetY)
        let cut = showCutLines, wb = CGFloat(whiteBorderMm)
        previewTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let tmp = CUPSService.appTempDirectory.appendingPathComponent("id_preview_\(UUID().uuidString).pdf")
            do {
                try await Task.detached(priority: .userInitiated) {
                    _ = try PDFRenderEngine.renderIDPhotoSheetPDF(
                        photoURL: src,
                        widthMm: w,
                        heightMm: h,
                        paper: p,
                        gapMm: g,
                        count: cnt,
                        scale: sc,
                        offsetX: ox,
                        offsetY: oy,
                        showCutLines: cut,
                        whiteBorderMm: wb,
                        previewQuality: true,
                        to: tmp
                    )
                }.value
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: tmp)
                    return
                }
                previewPDFURL = tmp
                if let old = previousURL, old != tmp {
                    try? FileManager.default.removeItem(at: old)
                }
            } catch {
                guard !Task.isCancelled else { return }
                appState.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func printIDSheet() {
        guard !isPrinting, let src = photoURL, layoutInfo.fitsPaper, let printer = appState.selectedPrinter?.queueName else { return }
        let suffix = UUID().uuidString.prefix(8)
        let tmp = CUPSService.appTempDirectory.appendingPathComponent("id_\(Int(Date().timeIntervalSince1970))_\(suffix).pdf")
        let w = activeWidthMm, h = activeHeightMm, p = paper, g = CGFloat(gapMm)
        let cnt = effectiveCount, sc = CGFloat(cropScale), ox = CGFloat(cropOffsetX), oy = CGFloat(cropOffsetY)
        let cut = showCutLines, wb = CGFloat(whiteBorderMm)
        let presetName = activePreset.name
        let shouldResume = appState.selectedPrinter?.state.isPaused == true

        let caps = appState.selectedCapabilities
        let pageSize = (p == .photo4x6) ? caps.regular4x6PageSize : caps.a4PageSize
        let opts = CUPSService.buildPrintOptions(
            pageSize: pageSize,
            capabilities: caps,
            mediaType: mediaType,
            quality: quality,
            borderless: false
        )

        isPrinting = true
        Task {
            defer { isPrinting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    _ = try PDFRenderEngine.renderIDPhotoSheetPDF(
                        photoURL: src,
                        widthMm: w,
                        heightMm: h,
                        paper: p,
                        gapMm: g,
                        count: cnt,
                        scale: sc,
                        offsetX: ox,
                        offsetY: oy,
                        showCutLines: cut,
                        whiteBorderMm: wb,
                        previewQuality: false,
                        to: tmp
                    )
                }.value
                if shouldResume {
                    try? await CUPSService.shared.resumePrinter(printer)
                }
                _ = try await CUPSService.shared.submitPrintJob(
                    pdfURL: tmp,
                    printer: printer,
                    jobTitle: "G3800_IDPhoto_\(presetName)",
                    copies: 1,
                    options: opts
                )
                appState.showToast("已发送到打印机")
                await appState.refreshPrinters(silent: true)
            } catch {
                appState.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func exportPDF() {
        guard let dest = AppState.pickSavePDFURL(defaultName: "证件照 \(activePreset.name).pdf") else { return }
        do {
            try renderToURL(dest)
            appState.showToast("已导出「\(dest.lastPathComponent)」")
        } catch {
            appState.showToast(error.localizedDescription, isError: true)
        }
    }
}
