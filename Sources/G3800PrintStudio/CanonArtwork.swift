import SwiftUI
import AppKit

/// Artwork read at runtime from the user's own Canon driver installation.
/// Nothing from Canon is bundled with this app; if the driver is missing we fall back to SF Symbols.
enum CanonArt: String {
    case cleaning = "CleaningButton"
    case deepCleaning = "DeepCleaningButton"
    case systemCleaning = "SystemCleaningButton"
    case platen = "InkPlatenCleaningButton"
    case roller = "RollerCleaningButton"
    case nozzleCheck = "NozzleCheckButton"
    case alignment = "HeadAlignmentButton"
    case powerOff = "PowerOffButton"
    case autoPower = "AutoPowerOffButton"
    case inkLevel = "InkLevelIndicatorButton"
    case nozzleSampleOK = "mini_OK"
    case nozzleSampleNG = "mini_NG"

    static let resourceDir = "/Library/Printers/Canon/BJPrinter/Utilities/CanonIJPrinterUtility.app/Contents/Resources"
    static let printerIconDir = "/Library/Printers/Canon/BJPrinter/Resources/CIJIcons"

    var fallbackSymbol: String {
        switch self {
        case .cleaning: return "drop"
        case .deepCleaning: return "drop.fill"
        case .systemCleaning: return "drop.degreesign"
        case .platen: return "rectangle.and.pencil.and.ellipsis"
        case .roller: return "arrow.triangle.2.circlepath"
        case .nozzleCheck: return "line.3.horizontal"
        case .alignment: return "align.horizontal.left"
        case .powerOff: return "power"
        case .autoPower: return "timer"
        case .inkLevel: return "antenna.radiowaves.left.and.right"
        case .nozzleSampleOK, .nozzleSampleNG: return "doc"
        }
    }

    var image: NSImage? {
        ArtworkCache.shared.image(atPath: "\(Self.resourceDir)/\(rawValue).tif")
    }

    /// Printer product image (e.g. CIJG3000series.icns) from the installed driver.
    static var printerImage: NSImage? {
        ArtworkCache.shared.printerImage()
    }
}

final class ArtworkCache {
    static let shared = ArtworkCache()
    private var cache: [String: NSImage] = [:]
    private var missing: Set<String> = []
    private var printer: NSImage?
    private var printerResolved = false

    func image(atPath path: String) -> NSImage? {
        if let img = cache[path] { return img }
        if missing.contains(path) { return nil }
        guard let img = NSImage(contentsOfFile: path) else {
            missing.insert(path)
            return nil
        }
        cache[path] = img
        return img
    }

    func printerImage() -> NSImage? {
        if printerResolved { return printer }
        printerResolved = true
        let dir = CanonArt.printerIconDir
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        let icns = files.filter { $0.hasSuffix(".icns") }.sorted()
        let preferred = icns.first(where: { $0 == "CIJG3000series.icns" })
            ?? icns.first(where: { $0.contains("G3000") || $0.contains("G3800") })
            ?? icns.first
        if let name = preferred {
            printer = NSImage(contentsOfFile: "\(dir)/\(name)")
        }
        return printer
    }

    func appIcon(atPath path: String) -> NSImage? {
        let key = "app:\(path)"
        if let img = cache[key] { return img }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: path)
        cache[key] = img
        return img
    }

    func reset() {
        cache.removeAll()
        missing.removeAll()
        printer = nil
        printerResolved = false
    }
}

enum IconSource {
    case canon(CanonArt)
    case printer
    case app(path: String, fallback: String)
    case symbol(String)
}

/// Square tile in the style of Canon's utility buttons: neutral plate, hairline edge, artwork centered.
struct IconTile: View {
    let source: IconSource
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            switch source {
            case .canon(let art):
                RoundedRectangle(cornerRadius: size * 0.18, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                RoundedRectangle(cornerRadius: size * 0.18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                if let img = art.image {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(size * 0.1)
                } else {
                    symbolView(art.fallbackSymbol)
                }

            case .printer:
                if let img = CanonArt.printerImage {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    symbolView("printer")
                }

            case .app(let path, let fallback):
                if let img = ArtworkCache.shared.appIcon(atPath: path) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    symbolView(fallback)
                }

            case .symbol(let name):
                RoundedRectangle(cornerRadius: size * 0.18, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                RoundedRectangle(cornerRadius: size * 0.18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                symbolView(name)
            }
        }
        .frame(width: size, height: size)
    }

    private func symbolView(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.42, weight: .light))
            .foregroundStyle(.secondary)
    }
}
