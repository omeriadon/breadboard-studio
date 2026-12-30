import AppKit
import SFGiant
import SwiftUI

/// Rendering mode for SF Giant symbols bridged to AppKit.
enum SFGiantRenderingMode: Int, Hashable, Sendable {
    case monochrome
    case hierarchical
    case palette
    case multicolor

    var swiftUIMode: SymbolRenderingMode {
        switch self {
        case .monochrome:   return .monochrome
        case .hierarchical: return .hierarchical
        case .palette:      return .palette
        case .multicolor:   return .multicolor
        }
    }
}

/// Unified, Retina-cached bridge that routes EVERY symbol in Breadboard Studio
/// (Apple SF Symbols, SF Giant catalog/backport symbols, and bundled `custom:` SF Builder PDFs)
/// through `SFGiant` with zero per-frame allocation.
@MainActor
enum SFGiantIconBridge {
    static let customPrefix = "custom:"

    private struct CacheKey: Hashable {
        let name: String
        let pointSizeTenths: Int
        let weightTag: Int
        let renderingMode: SFGiantRenderingMode
        let isDark: Bool
        let scaleTenths: Int
    }

    private static var imageCache: [CacheKey: NSImage] = [:]
    private static var sfNameCache: [String: SFName] = [:]
    private static var customCache: [String: NSImage] = [:]
    private static var bakedBundleRegistered = false

    /// Ensures `SFGiantBaker`'s generated resource bundle is registered before any runtime name lookup,
    /// and declares catalog/backport symbols for `SFGiantBaker` to bake at compile time.
    static func ensureBakedBundleRegistered() {
        guard !bakedBundleRegistered else { return }
        bakedBundleRegistered = true
        SFGiant.include(
            SFName.scope,
            SFName.command,
            SFName.info,
            SFName.power,
            SFName.slider,
            SFName.document(container: SFName.info),
            SFName.clear,
            SFName.binary,
            SFName.number,
            SFName.target
        )
    }

    /// Resolves any Apple SF Symbol or SF Giant catalog/backport name to an `SFName`.
    static func resolveSFName(_ name: String) -> SFName? {
        ensureBakedBundleRegistered()
        if let cached = sfNameCache[name] { return cached }
        guard let resolved = SFName(named: name) else { return nil }
        sfNameCache[name] = resolved
        return resolved
    }

    /// Returns a Retina-cached `NSImage` rendered via `SFGiant` (or crisp vector PDF for `custom:` symbols).
    static func image(
        named name: String,
        pointSize: CGFloat = 12,
        weight: NSFont.Weight = .medium,
        renderingMode: SFGiantRenderingMode = .monochrome,
        description: String? = nil
    ) -> NSImage {
        if name.hasPrefix(customPrefix) {
            let assetName = String(name.dropFirst(customPrefix.count))
            // Custom SF Builder PDFs fill their frame, so scale slightly above SF Symbol point size.
            let base = customSymbol(assetName, pointSize: (pointSize * 1.25).rounded())
            return finalize(base ?? NSImage(), description: description)
        }

        let scale = max(NSScreen.main?.backingScaleFactor ?? 2.0, 2.0)
        // Template monochrome icons are appearance-independent alpha masks tinted by AppKit.
        let isDark: Bool
        if renderingMode == .monochrome {
            isDark = false
        } else {
            isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        let key = CacheKey(
            name: name,
            pointSizeTenths: Int((pointSize * 10).rounded()),
            weightTag: weightTag(weight),
            renderingMode: renderingMode,
            isDark: isDark,
            scaleTenths: Int((scale * 10).rounded())
        )
        if let cached = imageCache[key] {
            return finalize(cached, description: description)
        }

        let sfName = resolveSFName(name) ?? resolveSFName("questionmark.square.dashed")
        guard let sfName else { return NSImage() }

        let view = SFGiant(sfName)
            .font(.system(size: pointSize, weight: swiftUIWeight(weight)))
            .symbolRenderingMode(renderingMode.swiftUIMode)
            .foregroundStyle(renderingMode == .monochrome ? Color.black : Color.primary)
            .fixedSize()
            .environment(\.colorScheme, isDark ? .dark : .light)

        let renderer = ImageRenderer(content: view)
        renderer.scale = scale

        if let cgImage = renderer.cgImage, cgImage.width > 0, cgImage.height > 0 {
            let pointDimensions = NSSize(
                width: CGFloat(cgImage.width) / scale,
                height: CGFloat(cgImage.height) / scale
            )
            let rendered = NSImage(cgImage: cgImage, size: pointDimensions)
            rendered.isTemplate = (renderingMode == .monochrome)
            imageCache[key] = rendered
            return finalize(rendered, description: description)
        }

        return NSImage()
    }

    /// Loads a bundled SF Builder PDF symbol as a cached square template `NSImage`.
    static func customSymbol(_ name: String, pointSize: CGFloat = 15) -> NSImage? {
        let key = "\(name)@\(Int((pointSize * 10).rounded()))"
        if let cached = customCache[key] { return cached }
        // Unbundled builds (`swift run` / `swift test`) read straight from the source tree.
        let url = Bundle.main.url(forResource: name, withExtension: "pdf", subdirectory: "Symbols")
            ?? URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Assets/Symbols/\(name).pdf")
        guard let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: pointSize, height: pointSize)
        customCache[key] = image
        return image
    }

    private static func finalize(_ base: NSImage, description: String?) -> NSImage {
        guard let description else { return base }
        // NSImage.copy() shares the underlying CGImage/PDF representation (O(1) memory, zero re-render).
        let copy = (base.copy() as? NSImage) ?? base
        copy.accessibilityDescription = description
        return copy
    }

    private static func weightTag(_ weight: NSFont.Weight) -> Int {
        switch weight {
        case .ultraLight: return 1
        case .thin:       return 2
        case .light:      return 3
        case .regular:    return 4
        case .medium:     return 5
        case .semibold:   return 6
        case .bold:       return 7
        case .heavy:      return 8
        case .black:      return 9
        default:          return 5
        }
    }

    private static func swiftUIWeight(_ weight: NSFont.Weight) -> Font.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin:       return .thin
        case .light:      return .light
        case .regular:    return .regular
        case .medium:     return .medium
        case .semibold:   return .semibold
        case .bold:       return .bold
        case .heavy:      return .heavy
        case .black:      return .black
        default:          return .medium
        }
    }
}

/// Unified SwiftUI symbol view backed by `SFGiant` (plus bundled `custom:` SF Builder PDFs).
struct SFGiantSymbolView: View {
    let name: String
    var size: CGFloat = 13
    var weight: Font.Weight = .medium
    var renderingMode: SymbolRenderingMode = .monochrome

    var body: some View {
        if name.hasPrefix(SFGiantIconBridge.customPrefix) {
            let assetName = String(name.dropFirst(SFGiantIconBridge.customPrefix.count))
            if let image = SFGiantIconBridge.customSymbol(assetName, pointSize: (size * 1.25).rounded()) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            }
        } else if let sfName = SFGiantIconBridge.resolveSFName(name)
                    ?? SFGiantIconBridge.resolveSFName("questionmark.square.dashed") {
            SFGiant(sfName)
                .font(.system(size: size, weight: weight))
                .symbolRenderingMode(renderingMode)
        }
    }
}
