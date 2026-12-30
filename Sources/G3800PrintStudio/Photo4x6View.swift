import SwiftUI
import AppKit
import UniformTypeIdentifiers
import G3800Core

struct Photo4x6View: View {
    @EnvironmentObject var appState: AppState

    @State private var items: [PhotoItem] = []
    @State private var selectedId: UUID? = nil
    @State private var thumbnails: [UUID: NSImage] = [:]

    @State private var borderless: Bool = true
    @State private var extensionAmount: BorderlessExtension = .medium
    @State private var marginMm: Double = 5.0
    @State private var mediaType: CanonMediaType = .photoPlusGlossyII
    @State private var quality: CanonPrintQuality = .high
    @State private var fillMode: PhotoFillMode = .fill
    @State private var autoRotate: Bool = true
    @State private var showBleedGuide: Bool = false

    @State private var isDropTargeted: Bool = false
    @State private var isPrinting: Bool = false
    @State private var dragStartOffset: CGSize? = nil

    private var selectedIndex: Int? {
        guard let id = selectedId else { return items.isEmpty ? nil : 0 }
        return items.firstIndex { $0.id == id }
    }

    private var selectedItem: PhotoItem? {
        guard let i = selectedIndex, i < items.count else { return nil }
        return items[i]
    }

    private var totalSheets: Int {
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
        .onChange(of: selectedId) { _ in
            dragStartOffset = nil
        }
    }

    // MARK: - Canvas

    private var canvas: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    if let item = selectedItem, let img = thumbnails[item.id] {
                        paperPreview(item: item, image: img, in: geo.size)
                    } else {
                        EmptyCanvas(
                            symbol: "photo",
                            title: "添加照片",
                            message: "支持 JPEG、PNG 与 HEIC，按 4 × 6 英寸输出。",
                            actionTitle: "选择照片…",
                            action: { addImages(AppState.pickImageFiles(multiple: true)) },
                            isTargeted: isDropTargeted
                        )
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }

            if !items.isEmpty {
                Divider()
                filmstrip
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { handleDrop($0) }
    }

    @ViewBuilder
    private func paperPreview(item: PhotoItem, image: NSImage, in size: CGSize) -> some View {
        let landscape = isEffectivelyLandscape(item) && autoRotate
        let aspect: CGFloat = landscape ? 1.5 : (2.0 / 3.0)
        let maxW = max(120, size.width - 96)
        let maxH = max(120, size.height - 96)
        let w = min(maxW, maxH * aspect)
        let h = w / aspect
        let shortSide = landscape ? h : w
        let insetPt: CGFloat = borderless ? 0 : max(CGFloat(marginMm) * PDFRenderEngine.mmToPt, 12.0)
        let inset: CGFloat = shortSide * (insetPt / 288.0)
        let contentW = max(1, w - 2 * inset)
        let contentH = max(1, h - 2 * inset)

        ZStack {
            Rectangle()
                .fill(Color.white)

            photoPreviewImage(img: image, item: item, frameW: contentW, frameH: contentH)
                .frame(width: contentW, height: contentH)
                .clipped()
                .contentShape(Rectangle())
                .gesture(dragGesture(w: contentW, h: contentH))

            if borderless && showBleedGuide {
                Rectangle()
                    .strokeBorder(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .shadow(color: .black.opacity(0.5), radius: 0.5)
                    .padding(.horizontal, w * 0.0177)
                    .padding(.vertical, h * 0.0177)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: w, height: h)
        .paperShadow()
    }

    private func dragGesture(w: CGFloat, h: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { val in
                guard let i = selectedIndex else { return }
                if dragStartOffset == nil {
                    dragStartOffset = CGSize(width: items[i].offsetX, height: items[i].offsetY)
                }
                let start = dragStartOffset ?? .zero
                items[i].offsetX = max(-1, min(1, start.width + val.translation.width / max(1, w) * 2))
                items[i].offsetY = max(-1, min(1, start.height + val.translation.height / max(1, h) * 2))
            }
            .onEnded { _ in
                dragStartOffset = nil
            }
    }

    private var filmstrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(items) { item in
                    thumb(item)
                }
                Button {
                    addImages(AppState.pickImageFiles(multiple: true))
                } label: {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        .frame(width: 52, height: 52)
                        .overlay(
                            Image(systemName: "plus")
                                .foregroundStyle(.secondary)
                        )
                }
                .buttonStyle(.plain)
                .help("添加照片")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(height: 76)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func thumb(_ item: PhotoItem) -> some View {
        let selected = selectedItem?.id == item.id
        return ZStack(alignment: .bottomTrailing) {
            Group {
                if let t = thumbnails[item.id] {
                    Image(nsImage: t)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.secondary.opacity(0.15)
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            if item.copies > 1 {
                Text("×\(item.copies)")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(3)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2)
                .padding(-3)
        )
        .contentShape(Rectangle())
        .onTapGesture { selectedId = item.id }
    }

    // MARK: - Inspector

    private var inspector: some View {
        InspectorForm {
            selectedPhotoSection
            layoutSection
            paperSection
        }
    }

    @ViewBuilder
    private var selectedPhotoSection: some View {
        if let item = selectedItem {
            Section("所选照片") {
                SliderRow(
                    title: "缩放",
                    value: scaleBinding(item.id),
                    range: 1.0...2.5,
                    format: { "\(Int($0 * 100))%" }
                )
                LabeledContent("份数") {
                    Stepper("\(item.copies)", value: copiesBinding(item.id), in: 1...20)
                }
                HStack {
                    Button("旋转") {
                        if let i = selectedIndex { items[i].quarterTurns = (items[i].quarterTurns + 1) % 4 }
                    }
                    Button("复位") {
                        if let i = selectedIndex {
                            items[i].scale = 1.0
                            items[i].offsetX = 0
                            items[i].offsetY = 0
                            items[i].quarterTurns = 0
                        }
                    }
                    Spacer()
                    Button("移除", role: .destructive) {
                        if let i = selectedIndex {
                            let removed = items.remove(at: i)
                            thumbnails.removeValue(forKey: removed.id)
                            selectedId = items.first?.id
                        }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var layoutSection: some View {
        Section {
            Toggle("无边距", isOn: $borderless)
            if borderless {
                Picker("溢出量", selection: $extensionAmount) {
                    ForEach(BorderlessExtension.allCases) { ext in
                        Text(ext.displayName).tag(ext)
                    }
                }
                Toggle("显示安全区域", isOn: $showBleedGuide)
            } else {
                SliderRow(title: "边距", value: $marginMm, range: 4...18, step: 1, format: { "\(Int($0)) mm" })
            }
            Picker("适配", selection: $fillMode) {
                ForEach(PhotoFillMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            Toggle("横向照片自动旋转", isOn: $autoRotate)
        } header: {
            Text("版式")
        } footer: {
            Text("在预览中拖动可调整构图。")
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
                text: items.isEmpty ? "4 × 6 英寸" : "\(totalSheets) 张 · 4 × 6 英寸",
                busy: isPrinting
            )

            Button {
                printPhotos()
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

    // MARK: - Bindings

    private func scaleBinding(_ id: UUID) -> Binding<Double> {
        Binding(
            get: { Double(items.first(where: { $0.id == id })?.scale ?? 1) },
            set: { v in
                if let i = items.firstIndex(where: { $0.id == id }) { items[i].scale = CGFloat(v) }
            }
        )
    }

    private func copiesBinding(_ id: UUID) -> Binding<Int> {
        Binding(
            get: { items.first(where: { $0.id == id })?.copies ?? 1 },
            set: { v in
                if let i = items.firstIndex(where: { $0.id == id }) { items[i].copies = v }
            }
        )
    }

    // MARK: - Helpers

    private func isEffectivelyLandscape(_ item: PhotoItem) -> Bool {
        let rot = (item.quarterTurns % 4 + 4) % 4
        return (rot % 2 == 1) ? (item.pixelHeight > item.pixelWidth) : (item.pixelWidth > item.pixelHeight)
    }

    @ViewBuilder
    private func photoPreviewImage(img: NSImage, item: PhotoItem, frameW: CGFloat, frameH: CGFloat) -> some View {
        let imgW = max(1, img.size.width)
        let imgH = max(1, img.size.height)
        let rot = (item.quarterTurns % 4 + 4) % 4
        let orientedW = (rot % 2 == 1) ? imgH : imgW
        let orientedH = (rot % 2 == 1) ? imgW : imgH
        let baseScale: CGFloat = (fillMode == .fill)
            ? max(frameW / orientedW, frameH / orientedH)
            : min(frameW / orientedW, frameH / orientedH)
        let finalScale = baseScale * max(0.5, item.scale)
        let drawW = imgW * finalScale
        let drawH = imgH * finalScale

        Image(nsImage: img)
            .resizable()
            .frame(width: drawW, height: drawH)
            .rotationEffect(.degrees(Double(rot * 90)))
            .offset(x: item.offsetX * frameW * 0.5, y: item.offsetY * frameH * 0.5)
    }

    private func addImages(_ urls: [URL]) {
        for url in urls {
            guard let cg = PDFRenderEngine.loadCGImage(from: url, maxPixels: 2400) else { continue }
            let dims = PDFRenderEngine.imagePixelSize(from: url)
            let item = PhotoItem(
                url: url,
                filename: url.lastPathComponent,
                pixelWidth: dims?.width ?? cg.width,
                pixelHeight: dims?.height ?? cg.height
            )
            items.append(item)
            thumbnails[item.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            if selectedId == nil { selectedId = item.id }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    addImages([url])
                }
            }
        }
        return accepted
    }

    private func renderToURL(_ url: URL) throws {
        try PDFRenderEngine.render4x6PhotosPDF(
            items: items,
            autoRotate: autoRotate,
            fillMode: fillMode,
            borderless: borderless,
            marginMm: CGFloat(marginMm),
            to: url
        )
    }

    private func printPhotos() {
        guard !isPrinting, let printer = appState.selectedPrinter?.queueName else { return }
        let suffix = UUID().uuidString.prefix(8)
        let tmp = CUPSService.appTempDirectory.appendingPathComponent("4x6_\(Int(Date().timeIntervalSince1970))_\(suffix).pdf")
        let snapshotItems = items
        let ar = autoRotate, fm = fillMode, bl = borderless, mm = CGFloat(marginMm)
        let shouldResume = appState.selectedPrinter?.state.isPaused == true

        let caps = appState.selectedCapabilities
        let opts = CUPSService.buildPrintOptions(
            pageSize: bl ? caps.borderless4x6PageSize : caps.regular4x6PageSize,
            capabilities: caps,
            mediaType: mediaType,
            quality: quality,
            borderless: bl,
            extensionAmount: extensionAmount
        )

        isPrinting = true
        Task {
            defer { isPrinting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try PDFRenderEngine.render4x6PhotosPDF(
                        items: snapshotItems,
                        autoRotate: ar,
                        fillMode: fm,
                        borderless: bl,
                        marginMm: mm,
                        to: tmp
                    )
                }.value
                if shouldResume {
                    try? await CUPSService.shared.resumePrinter(printer)
                }
                _ = try await CUPSService.shared.submitPrintJob(
                    pdfURL: tmp,
                    printer: printer,
                    jobTitle: "G3800_4x6_Photo",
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
        guard let dest = AppState.pickSavePDFURL(defaultName: "照片 4x6.pdf") else { return }
        do {
            try renderToURL(dest)
            appState.showToast("已导出「\(dest.lastPathComponent)」")
        } catch {
            appState.showToast(error.localizedDescription, isError: true)
        }
    }
}
