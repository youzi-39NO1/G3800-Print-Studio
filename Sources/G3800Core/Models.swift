import Foundation
import CoreGraphics
import AppKit

// MARK: - Navigation

public enum AppTab: String, CaseIterable, Identifiable {
    case duplex = "双面打印"
    case photo4x6 = "照片"
    case collageA4 = "拼版"
    case idPhoto = "证件照"
    case maintenance = "维护"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .duplex: return "doc.on.doc"
        case .photo4x6: return "photo"
        case .collageA4: return "square.grid.2x2"
        case .idPhoto: return "person.crop.square"
        case .maintenance: return "wrench.and.screwdriver"
        }
    }

    public var subtitle: String {
        switch self {
        case .duplex: return "防错位引导 · 支持 ⌘P 接入"
        case .photo4x6: return "4×6 满幅无白边 · 自动横竖适配"
        case .collageA4: return "多宫格排版 · 裁剪辅助线"
        case .idPhoto: return "1:1 精确毫米 · 一寸/二寸/签证"
        case .maintenance: return "深度清洗 · 喷嘴检查 · 队列修复"
        }
    }
}

// MARK: - Printer & CUPS Models

public enum PrinterConnectionState: Equatable {
    case idle
    case printing(String)
    case paused(String)
    case unknown(String)

    public var label: String {
        switch self {
        case .idle: return "就绪"
        case .printing: return "正在打印"
        case .paused: return "已暂停"
        case .unknown(let s): return s.isEmpty ? "未知" : s
        }
    }

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }
}

public struct PrinterInfo: Identifiable, Hashable {
    public let queueName: String
    public let uri: String
    public let isDefault: Bool
    public let state: PrinterConnectionState
    public let statusMessage: String
    public let activeJobCount: Int

    public init(
        queueName: String,
        uri: String,
        isDefault: Bool,
        state: PrinterConnectionState,
        statusMessage: String,
        activeJobCount: Int
    ) {
        self.queueName = queueName
        self.uri = uri
        self.isDefault = isDefault
        self.state = state
        self.statusMessage = statusMessage
        self.activeJobCount = activeJobCount
    }

    public var id: String { queueName }

    public var isUSB: Bool { uri.lowercased().hasPrefix("usb://") }
    public var isCanon: Bool {
        queueName.localizedCaseInsensitiveContains("canon")
            || queueName.localizedCaseInsensitiveContains("g3000")
            || queueName.localizedCaseInsensitiveContains("g3800")
            || uri.localizedCaseInsensitiveContains("canon")
    }

    public var connectionBadge: String {
        if isUSB { return "USB 直连" }
        if uri.lowercased().contains("canonijnetwork") || uri.lowercased().contains("dnssd") {
            return "Wi-Fi 网络"
        }
        return "其他"
    }

    public var displayName: String {
        let base = queueName.replacingOccurrences(of: "_", with: " ")
        return "\(base) (\(connectionBadge))"
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(queueName)
    }

    public static func == (lhs: PrinterInfo, rhs: PrinterInfo) -> Bool {
        lhs.queueName == rhs.queueName
            && lhs.uri == rhs.uri
            && lhs.isDefault == rhs.isDefault
            && lhs.state == rhs.state
            && lhs.activeJobCount == rhs.activeJobCount
            && lhs.statusMessage == rhs.statusMessage
    }
}

public struct PrintJobInfo: Identifiable, Equatable {
    public let jobId: String
    public let queueName: String
    public let owner: String
    public let sizeBytes: String
    public let submittedAt: String

    public init(jobId: String, queueName: String, owner: String, sizeBytes: String, submittedAt: String) {
        self.jobId = jobId
        self.queueName = queueName
        self.owner = owner
        self.sizeBytes = sizeBytes
        self.submittedAt = submittedAt
    }

    public var id: String { jobId }
}

/// Dynamically probed PPD capabilities for any selected printer queue
public struct PrinterCapabilities: Equatable {
    public let supportsCanonCNIJ: Bool
    public let supportsCanonMaintenance: Bool
    public let borderless4x6PageSize: String
    public let regular4x6PageSize: String
    public let a4PageSize: String
    public let supportsMarginType: Bool
    public let supportsExtensionAmount: Bool

    public init(
        supportsCanonCNIJ: Bool = true,
        supportsCanonMaintenance: Bool = true,
        borderless4x6PageSize: String = "4x6.FullBleed",
        regular4x6PageSize: String = "4x6",
        a4PageSize: String = "A4",
        supportsMarginType: Bool = true,
        supportsExtensionAmount: Bool = true
    ) {
        self.supportsCanonCNIJ = supportsCanonCNIJ
        self.supportsCanonMaintenance = supportsCanonMaintenance
        self.borderless4x6PageSize = borderless4x6PageSize
        self.regular4x6PageSize = regular4x6PageSize
        self.a4PageSize = a4PageSize
        self.supportsMarginType = supportsMarginType
        self.supportsExtensionAmount = supportsExtensionAmount
    }

    public static let genericFallback = PrinterCapabilities(
        supportsCanonCNIJ: false,
        supportsCanonMaintenance: false,
        borderless4x6PageSize: "4x6",
        regular4x6PageSize: "4x6",
        a4PageSize: "A4",
        supportsMarginType: false,
        supportsExtensionAmount: false
    )
}

public struct DetectedUSBCanonDevice: Equatable {
    public let uri: String
    public let modelName: String
    public let serial: String

    public init(uri: String, modelName: String, serial: String) {
        self.uri = uri
        self.modelName = modelName
        self.serial = serial
    }
}

public enum PDFServiceStatus: Equatable {
    case notInstalled
    case installedValid
    case installedStale(targetPath: String)
}

public struct SystemEnvironmentCheck: Equatable {
    public let canonRasterDriverInstalled: Bool
    public let canonCommandFilterInstalled: Bool
    public let canonUtilityInstalled: Bool
    public let detectedUSBCanon: DetectedUSBCanonDevice?
    public let hasAnyCanonQueue: Bool
    public let pdfServiceStatus: PDFServiceStatus
    public let virtualPrinterInstalled: Bool
    public let virtualPrinterIsDefault: Bool
    public let appBundlePath: String

    public init(
        canonRasterDriverInstalled: Bool = false,
        canonCommandFilterInstalled: Bool = false,
        canonUtilityInstalled: Bool = false,
        detectedUSBCanon: DetectedUSBCanonDevice? = nil,
        hasAnyCanonQueue: Bool = false,
        pdfServiceStatus: PDFServiceStatus = .notInstalled,
        virtualPrinterInstalled: Bool = false,
        virtualPrinterIsDefault: Bool = false,
        appBundlePath: String = ""
    ) {
        self.canonRasterDriverInstalled = canonRasterDriverInstalled
        self.canonCommandFilterInstalled = canonCommandFilterInstalled
        self.canonUtilityInstalled = canonUtilityInstalled
        self.detectedUSBCanon = detectedUSBCanon
        self.hasAnyCanonQueue = hasAnyCanonQueue
        self.pdfServiceStatus = pdfServiceStatus
        self.virtualPrinterInstalled = virtualPrinterInstalled
        self.virtualPrinterIsDefault = virtualPrinterIsDefault
        self.appBundlePath = appBundlePath
    }

    public var needsAttention: Bool {
        !canonRasterDriverInstalled || !hasAnyCanonQueue || {
            if case .installedStale = pdfServiceStatus { return true }
            return false
        }()
    }
}

// MARK: - Exact Canon G3000/G3800 PPD Options (Verified on Local PPD)

public enum CanonMediaType: String, CaseIterable, Identifiable {
    case plainPaper = "0"
    case photoPlusGlossyII = "50"
    case glossyPhotoPaper = "68"
    case mattePhotoPaper = "28"
    case photoPlusSemiGloss = "42"
    case photoProLuster = "63"
    case highResolution = "16"
    case otherPhotoPaper = "36"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .plainPaper: return "普通纸"
        case .photoPlusGlossyII: return "高级光面照片纸 II"
        case .glossyPhotoPaper: return "光面照片纸"
        case .mattePhotoPaper: return "无光泽照片纸"
        case .photoPlusSemiGloss: return "亚高光泽照片纸"
        case .photoProLuster: return "专业绒面照片纸"
        case .highResolution: return "高分辨率纸"
        case .otherPhotoPaper: return "其他照片纸"
        }
    }
}

public enum CanonPrintQuality: String, CaseIterable, Identifiable {
    case high
    case standard
    case draft

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .high: return "高"
        case .standard: return "标准"
        case .draft: return "草稿"
        }
    }

    public var cupsOptions: [String: String] {
        switch self {
        case .high:
            return ["CNIJPrintMode2": "1", "CNIJPrintQuality": "5"]
        case .standard:
            return ["CNIJPrintMode2": "2", "CNIJPrintQuality": "10"]
        case .draft:
            return ["CNIJPrintMode2": "3", "CNIJPrintQuality": "20"]
        }
    }
}

public enum BorderlessExtension: String, CaseIterable, Identifiable {
    case none = "0"
    case small = "1"
    case medium = "2"
    case large = "3"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "最小"
        case .small: return "较小"
        case .medium: return "标准"
        case .large: return "最大"
        }
    }
}

// MARK: - Duplex Models

public enum DuplexBinding: String, CaseIterable, Identifiable {
    case longEdge = "长边装订"
    case shortEdge = "短边装订"

    public var id: String { rawValue }

    public var description: String {
        switch self {
        case .longEdge:
            return "左右翻页，适合常规文档。"
        case .shortEdge:
            return "上下翻页，背面自动旋转 180°。翻纸方式不变。"
        }
    }
}

public struct DuplexPlan: Equatable {
    public let selectedPages: [Int]         // 1-based original page numbers (single copy)
    public let copies: Int
    public let pass1Pages: [Int]            // expanded across all copies (always sent with lp -n 1!)
    public let pass2Pages: [Int]            // expanded across all copies (always sent with lp -n 1!)
    public let pass2Rotate180: Bool
    public let isolatedTopSheetCount: Int   // number of single-sided sheets on top of Pass 1 stack to remove before flipping

    public init(
        selectedPages: [Int],
        copies: Int,
        pass1Pages: [Int],
        pass2Pages: [Int],
        pass2Rotate180: Bool,
        isolatedTopSheetCount: Int
    ) {
        self.selectedPages = selectedPages
        self.copies = copies
        self.pass1Pages = pass1Pages
        self.pass2Pages = pass2Pages
        self.pass2Rotate180 = pass2Rotate180
        self.isolatedTopSheetCount = isolatedTopSheetCount
    }

    public var oddLastPageIsolated: Bool { isolatedTopSheetCount > 0 }
    public var sheetCount: Int { pass1Pages.count }
    public var needsSecondPass: Bool { !pass2Pages.isEmpty }
}

// MARK: - Photo & ID Photo Models

public struct PhotoItem: Identifiable, Equatable {
    public let id: UUID
    public let url: URL
    public let filename: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public var scale: CGFloat
    public var offsetX: CGFloat
    public var offsetY: CGFloat
    public var quarterTurns: Int
    public var copies: Int

    public init(
        id: UUID = UUID(),
        url: URL,
        filename: String,
        pixelWidth: Int,
        pixelHeight: Int,
        scale: CGFloat = 1.0,
        offsetX: CGFloat = 0.0,
        offsetY: CGFloat = 0.0,
        quarterTurns: Int = 0,
        copies: Int = 1
    ) {
        self.id = id
        self.url = url
        self.filename = filename
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.quarterTurns = quarterTurns
        self.copies = copies
    }

    public static func == (lhs: PhotoItem, rhs: PhotoItem) -> Bool {
        lhs.id == rhs.id
            && lhs.scale == rhs.scale
            && lhs.offsetX == rhs.offsetX
            && lhs.offsetY == rhs.offsetY
            && lhs.quarterTurns == rhs.quarterTurns
            && lhs.copies == rhs.copies
    }
}

public enum PhotoFillMode: String, CaseIterable, Identifiable {
    case fill = "填满"
    case fit = "适合"

    public var id: String { rawValue }
}

public enum IDPhotoPaper: String, CaseIterable, Identifiable {
    case photo4x6 = "4 × 6 英寸"
    case a4 = "A4"

    public var id: String { rawValue }

    public var sizePt: CGSize {
        switch self {
        case .photo4x6: return CGSize(width: 288.0, height: 432.0)
        case .a4: return CGSize(width: 595.28, height: 841.89)
        }
    }

    public var cupsPageSize: String {
        switch self {
        case .photo4x6: return "4x6"
        case .a4: return "A4"
        }
    }

    public var safeInsetsPt: NSEdgeInsets {
        NSEdgeInsets(top: 12.0, left: 12.0, bottom: 16.0, right: 12.0)
    }
}

public struct IDPhotoPreset: Identifiable, Hashable {
    public let id: String
    public let name: String
    public let widthMm: CGFloat
    public let heightMm: CGFloat
    public let note: String

    public init(id: String, name: String, widthMm: CGFloat, heightMm: CGFloat, note: String) {
        self.id = id
        self.name = name
        self.widthMm = widthMm
        self.heightMm = heightMm
        self.note = note
    }

    public static let presets: [IDPhotoPreset] = [
        IDPhotoPreset(id: "1inch", name: "一寸", widthMm: 25, heightMm: 35, note: "常用于简历与各类证件。"),
        IDPhotoPreset(id: "small1", name: "小一寸", widthMm: 22, heightMm: 32, note: "常用于驾驶证。"),
        IDPhotoPreset(id: "large1", name: "大一寸", widthMm: 33, heightMm: 48, note: "常用于护照与港澳通行证。"),
        IDPhotoPreset(id: "2inch", name: "二寸", widthMm: 35, heightMm: 49, note: "常用于学历证书。"),
        IDPhotoPreset(id: "small2", name: "小二寸", widthMm: 35, heightMm: 45, note: "常用于申根、日本与英国签证。"),
        IDPhotoPreset(id: "large2", name: "大二寸", widthMm: 35, heightMm: 53, note: "部分护照与体检表使用。"),
        IDPhotoPreset(id: "usvisa", name: "美国签证", widthMm: 51, heightMm: 51, note: "2 × 2 英寸，美国与印度签证使用。"),
        IDPhotoPreset(id: "custom", name: "自定义", widthMm: 25, heightMm: 35, note: "以毫米输入宽度与高度。")
    ]
}
