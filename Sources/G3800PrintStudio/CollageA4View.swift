import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import G3800Core

struct CollagePreset: Identifiable {
    let id: String
    let title: String
    let cols: Int
    let rows: Int

    static let all: [CollagePreset] = [
        CollagePreset(id: "2up", title: "2 张", cols: 1, rows: 2),
        CollagePreset(id: "4up", title: "4 张", cols: 2, rows: 2),
        CollagePreset(id: "6up", title: "6 张", cols: 2, rows: 3),
        CollagePreset(id: "9up", title: "9 张", cols: 3, rows: 3),
        CollagePreset(id: "12up", title: "12 张", cols: 3, rows: 4)
    ]
}

struct CollageA4View: View {
    @EnvironmentObject var appState: AppState

    @State private var items: [PhotoItem] = []
    @State private var cols: Int = 2
    @State private var rows: Int = 2
    @State private var marginMm: Double = 10.0
    @State private var spacingMm: Double = 5.0
    @State private var fillMode: PhotoFillMode = .fill
    @State private var cutMarks: Bool = true
    @State private var autoRotateCell: Bool = true
    @State private var mediaType: CanonMediaType = .photoPlusGlossyII
    @State private var quality: CanonPrintQuality = .high

    @State private var previewPDFURL: URL? = nil
    @State private var previewPage: Int = 0
    @State private var previewTotalPages: Int = 0
    @State private var isDropTargeted: Bool = false
    @State private var isPrinting: Bool = false
    @State private var previewTask: Task<Void, Never>? = nil

    private var presetBinding: Binding<String> {
        Binding(
            get: { CollagePreset.all.first(where: { $0.cols == cols && $0.rows == rows })?.id ?? "custom" },
            set: { id in
                if let p = CollagePreset.all.first(where: { $0.id == id }) {
                    cols = p.cols
                    rows = p.rows
                }
            }
        )
    }

    private var totalCells: Int {
        items.reduce(0) { $0 + max(1, $1.copies) }
    }

    var body: some View {
        Workspace {
            canvas
        } inspector: {
            inspector
        } footer: {
            footer
        }
        .onChange(of: items) { _ in rebuildPreview() }
        .onChange(of: cols) { _ in rebuildPreview() }
        .onChange(of: rows) { _ in rebuildPreview() }
        .onChange(of: marginMm) { _ in rebuildPreview() }
        .onChange(of: spacingMm) { _ in rebuildPreview() }
        .onChange(of: fillMode) { _ in rebuildPreview() }
        .onChange(of: cutMarks) { _ in rebuildPreview() }
        .onChange(of: autoRotateCell) { _ in rebuildPreview() }
    }

    // MARK: - Canvas

    private var canvas: some View {
        ZStack(alignment: .bottom) {
            if let url = previewPDFURL {
                PDFKitPreview(url: url, pageIndex: previewPage)
                if previewTotalPages > 1 {
                    PageNavigator(index: $previewPage, count: previewTotalPages)
                }
            } else {
                EmptyCanvas(
                    symbol: "square.grid.2x2",
                    title: "添加照片",
                    message: "照片会按所选网格排列在 A4 纸上，自动分页。",
                    actionTitle: "选择照片…",
                    action: { addImages(AppState.pickImageFiles(multiple: true)) },
                    isTargeted: isDropTargeted
                )
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { handleDrop($0) }
    }

    // MARK: - Inspector

    private var inspector: some View {
        InspectorForm {
            layoutSection
            spacingSection
            photosSection
            paperSection
        }
    }

    @ViewBuilder
    private var layoutSection: some View {
        Section("版式") {
            Picker("布局", selection: presetBinding) {
                ForEach(CollagePreset.all) { p in
                    Text("\(p.title)  \(p.cols) × \(p.rows)").tag(p.id)
                }
                Text("自定义").tag("custom")
            }
            LabeledContent("列") {
                Stepper("\(cols)", value: $cols, in: 1...6)
            }
            LabeledContent("行") {
                Stepper("\(rows)", value: $rows, in: 1...8)
            }
            Picker("适配", selection: $fillMode) {
                ForEach(PhotoFillMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            Toggle("自动旋转以贴合格子", isOn: $autoRotateCell)
            Toggle("裁切线", isOn: $cutMarks)
        }
    }

    @ViewBuilder
    private var spacingSection: some View {
        Section("间距") {
            SliderRow(title: "页边距", value: $marginMm, range: 6...25, step: 1, format: { "\(Int($0)) mm" })
            SliderRow(title: "图片间距", value: $spacingMm, range: 0...15, step: 1, format: { "\(Int($0)) mm" })
        }
    }

    @ViewBuilder
    private var photosSection: some View {
        if !items.isEmpty {
            Section("照片") {
                ForEach(items) { item in
                    HStack(spacing: 8) {
                        Text(item.filename)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Stepper("×\(item.copies)", value: copiesBinding(item.id), in: 1...12)
                            .fixedSize()
                        Button {
                            items.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("移除")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var paperSection: some View {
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
                text: items.isEmpty ? "A4" : "\(totalCells) 张照片 · \(max(1, previewTotalPages)) 页 A4",
                busy: isPrinting
            )

            Button {
                printCollage()
            } label: {
                Text("打印")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(items.isEmpty || appState.selectedPrinter == nil || isPrinting)

            HStack {
                Button("添加照片…") {
                    addImages(AppState.pickImageFiles(multiple: true))
                }
                Spacer()
                Button("导出 PDF…") {
                    exportPDF()
                }
                .disabled(items.isEmpty)
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }

    // MARK: - Helpers

    private func copiesBinding(_ id: UUID) -> Binding<Int> {
        Binding(
            get: { items.first(where: { $0.id == id })?.copies ?? 1 },
            set: { v in
                if let i = items.firstIndex(where: { $0.id == id }) { items[i].copies = v }
            }
        )
    }

    private func addImages(_ urls: [URL]) {
        for url in urls {
            guard let dims = PDFRenderEngine.imagePixelSize(from: url) else { continue }
            items.append(PhotoItem(url: url, filename: url.lastPathComponent, pixelWidth: dims.width, pixelHeight: dims.height))
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var ok = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            ok = true
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    addImages([url])
                }
            }
        }
        return ok
    }

    private func rebuildPreview() {
        previewTask?.cancel()
        guard !items.isEmpty else {
            if let old = previewPDFURL { try? FileManager.default.removeItem(at: old) }
            previewPDFURL = nil
            previewTotalPages = 0
            return
        }
        let snapshotItems = items
        let c = cols, r = rows, m = marginMm, s = spacingMm, f = fillMode, cm = cutMarks, ar = autoRotateCell
        let previousURL = previewPDFURL
        previewTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let tmp = CUPSService.appTempDirectory.appendingPathComponent("collage_preview_\(UUID().uuidString).pdf")
            do {
                try PDFRenderEngine.renderA4CollagePDF(
                    items: snapshotItems,
                    cols: c,
                    rows: r,
                    marginMm: CGFloat(m),
                    spacingMm: CGFloat(s),
                    fillMode: f,
                    cutMarks: cm,
                    autoRotateCell: ar,
                    previewQuality: true,
                    to: tmp
                )
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: tmp)
                    return
                }
                previewPDFURL = tmp
                previewTotalPages = PDFDocument(url: tmp)?.pageCount ?? 1
                previewPage = min(previewPage, max(0, previewTotalPages - 1))
                if let old = previousURL, old != tmp {
                    try? FileManager.default.removeItem(at: old)
                }
            } catch {
                appState.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func renderFinal(to url: URL) throws {
        try PDFRenderEngine.renderA4CollagePDF(
            items: items,
            cols: cols,
            rows: rows,
            marginMm: CGFloat(marginMm),
            spacingMm: CGFloat(spacingMm),
            fillMode: fillMode,
            cutMarks: cutMarks,
            autoRotateCell: autoRotateCell,
            previewQuality: false,
            to: url
        )
    }

    private func printCollage() {
        guard !isPrinting, let printer = appState.selectedPrinter?.queueName else { return }
        let suffix = UUID().uuidString.prefix(8)
        let tmp = CUPSService.appTempDirectory.appendingPathComponent("collage_\(Int(Date().timeIntervalSince1970))_\(suffix).pdf")
        let snapshotItems = items
        let c = cols, r = rows, m = CGFloat(marginMm), s = CGFloat(spacingMm), fm = fillMode, cm = cutMarks, ar = autoRotateCell
        let shouldResume = appState.selectedPrinter?.state.isPaused == true

        let opts = CUPSService.buildPrintOptions(
            pageSize: appState.selectedCapabilities.a4PageSize,
            capabilities: appState.selectedCapabilities,
            mediaType: mediaType,
            quality: quality,
            borderless: false
        )

        isPrinting = true
        Task {
            defer { isPrinting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try PDFRenderEngine.renderA4CollagePDF(
                        items: snapshotItems,
                        cols: c,
                        rows: r,
                        marginMm: m,
                        spacingMm: s,
                        fillMode: fm,
                        cutMarks: cm,
                        autoRotateCell: ar,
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
                    jobTitle: "G3800_A4_Collage",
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
        guard let dest = AppState.pickSavePDFURL(defaultName: "拼版 A4.pdf") else { return }
        do {
            try renderFinal(to: dest)
            appState.showToast("已导出「\(dest.lastPathComponent)」")
        } catch {
            appState.showToast(error.localizedDescription, isError: true)
        }
    }
}
