#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CircuitCore
import CircuitEngine
import CoreGraphics
import Foundation
import os

/// High-craft procedural CoreGraphics renderer for breadboards and all circuit component symbols.
/// Assumes a **flipped** CoreGraphics coordinate system (`y` increases downward), matching `CircuitCanvasNSView`.
public enum ComponentRenderer {
    public static let pitch: CGFloat = CGFloat(CircuitMetrics.gridPitch)

    // MARK: - Static Breadboard Image Cache (Bounded LRU)

    private struct BreadboardCacheKey: Hashable, Sendable {
        let kind: BreadboardKind
        let columns: Int
        let hasTopPowerRails: Bool
        let hasBottomPowerRails: Bool
        let hasTerminalStrips: Bool
        let finish: String
        let renderStyle: ComponentRenderStyle
        let themePreset: CanvasThemePreset
        let isDark: Bool
        let quantizedScaleMilli: Int
    }

    private struct BreadboardLRUCache: @unchecked Sendable {
        let maxEntries: Int
        var entries: [BreadboardCacheKey: CGImage] = [:]
        var order: [BreadboardCacheKey] = []

        init(maxEntries: Int = 16) {
            self.maxEntries = maxEntries
        }

        mutating func get(_ key: BreadboardCacheKey) -> CGImage? {
            guard let image = entries[key] else { return nil }
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
                order.append(key)
            }
            return image
        }

        mutating func insert(_ image: CGImage, for key: BreadboardCacheKey) {
            if entries[key] != nil {
                if let idx = order.firstIndex(of: key) {
                    order.remove(at: idx)
                }
            } else if order.count >= maxEntries, let evicted = order.first {
                order.removeFirst()
                entries.removeValue(forKey: evicted)
            }
            entries[key] = image
            order.append(key)
        }

        mutating func removeAll() {
            entries.removeAll()
            order.removeAll()
        }
    }

    private static let breadboardCache = OSAllocatedUnfairLock(initialState: BreadboardLRUCache(maxEntries: 16))
    private static let breadboardShadowPadding: CGFloat = 20.0
    private static let breadboardMaxCachePixelDim: CGFloat = 4096.0
    private static let breadboardScaleBuckets: [CGFloat] = [1.0, 1.5, 2.0, 3.0, 4.0]

    static func clearBreadboardCache() {
        breadboardCache.withLock { $0.removeAll() }
    }

    static var breadboardCacheCount: Int {
        breadboardCache.withLock { $0.entries.count }
    }

    private static func quantizedBreadboardScale(for ctx: CGContext, contentWidth: CGFloat, contentHeight: CGFloat) -> CGFloat {
        let ctm = ctx.ctm
        let rawScale = max(hypot(ctm.a, ctm.b), hypot(ctm.c, ctm.d))
        let bucket = breadboardScaleBuckets.first { $0 >= rawScale } ?? breadboardScaleBuckets.last ?? 4.0
        let maxDim = max(contentWidth, contentHeight)
        if maxDim > 0 {
            let maxAllowedScale = breadboardMaxCachePixelDim / maxDim
            return max(1.0, min(bucket, maxAllowedScale))
        }
        return bucket
    }

    private static func cachedStaticBreadboardImage(
        spec: BreadboardSpec,
        finish: String,
        renderStyle: ComponentRenderStyle,
        theme: CanvasTheme,
        scale: CGFloat
    ) -> CGImage? {
        let key = BreadboardCacheKey(
            kind: spec.kind,
            columns: spec.columns,
            hasTopPowerRails: spec.hasTopPowerRails,
            hasBottomPowerRails: spec.hasBottomPowerRails,
            hasTerminalStrips: spec.hasTerminalStrips,
            finish: finish,
            renderStyle: renderStyle,
            themePreset: theme.themePreset,
            isDark: theme.isDark,
            quantizedScaleMilli: Int((scale * 1000.0).rounded())
        )
        if let hit = breadboardCache.withLock({ $0.get(key) }) {
            return hit
        }

        let width = CGFloat(spec.gridSize.width) * pitch
        let height = CGFloat(spec.gridSize.height) * pitch
        let pad = breadboardShadowPadding
        let totalW = width + pad * 2
        let totalH = height + pad * 2
        let pixelW = max(1, Int((totalW * scale).rounded(.up)))
        let pixelH = max(1, Int((totalH * scale).rounded(.up)))

        guard let bitmapCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        bitmapCtx.setShouldAntialias(true)
        bitmapCtx.setAllowsAntialiasing(true)
        bitmapCtx.interpolationQuality = .high
        // Flipped user space matching CircuitCanvasNSView (y increases downward)
        bitmapCtx.translateBy(x: 0, y: CGFloat(pixelH))
        bitmapCtx.scaleBy(x: scale, y: -scale)
        bitmapCtx.translateBy(x: pad, y: pad)

        drawStaticBreadboard(
            spec: spec,
            origin: .zero,
            finish: finish,
            renderStyle: renderStyle,
            theme: theme,
            in: bitmapCtx
        )

        guard let image = bitmapCtx.makeImage() else { return nil }
        breadboardCache.withLock { $0.insert(image, for: key) }
        return image
    }

    // MARK: - Breadboard Rendering

    public static func drawBreadboard(
        _ bb: BreadboardInstance,
        in ctx: CGContext,
        theme: CanvasTheme,
        isSelected: Bool,
        highlightedStripID: String? = nil,
        highlightedStripIDs: Set<String> = [],
        alignedWorldPoints: Set<GridPoint> = [],
        nodeVoltages: [GridPoint: Double] = [:],
        showVoltageColors: Bool = false,
        showReferenceDesignators: Bool = true,
        isSimulating: Bool = true,
        renderStyle: ComponentRenderStyle = .physical,
        useCache: Bool = true
    ) {
        let spec = bb.spec
        let origin = bb.position.toCanvasPoint()
        let width = CGFloat(spec.gridSize.width) * pitch
        let height = CGFloat(spec.gridSize.height) * pitch
        let bodyRect = CGRect(x: origin.x, y: origin.y, width: width, height: height)
        let isSchematic = renderStyle == .schematic
        let activeStrips: Set<String> = {
            var set = highlightedStripIDs
            if let highlightedStripID { set.insert(highlightedStripID) }
            return set
        }()
        let liveVoltageColors = isSimulating && showVoltageColors
        let palette = BreadboardPalette(finish: bb.colorTheme)

        ctx.saveGState()

        var blittedFromCache = false
        if useCache {
            let pad = breadboardShadowPadding
            let scale = quantizedBreadboardScale(
                for: ctx,
                contentWidth: width + pad * 2,
                contentHeight: height + pad * 2
            )
            if let cachedImage = cachedStaticBreadboardImage(
                spec: spec,
                finish: bb.colorTheme,
                renderStyle: renderStyle,
                theme: theme,
                scale: scale
            ) {
                let destRect = CGRect(
                    x: origin.x - pad,
                    y: origin.y - pad,
                    width: width + pad * 2,
                    height: height + pad * 2
                )
                ctx.saveGState()
                ctx.translateBy(x: destRect.minX, y: destRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(cachedImage, in: CGRect(x: 0, y: 0, width: destRect.width, height: destRect.height))
                ctx.restoreGState()
                blittedFromCache = true
            }
        }

        if !blittedFromCache {
            drawStaticBreadboard(
                spec: spec,
                origin: origin,
                finish: bb.colorTheme,
                renderStyle: renderStyle,
                theme: theme,
                in: ctx
            )
        }

        // Dynamic selection ring & outer glow
        if isSelected {
            let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: isSchematic ? 4 : 10, cornerHeight: isSchematic ? 4 : 10, transform: nil)
            ctx.addPath(bodyPath)
            ctx.setStrokeColor(theme.selectionRing)
            ctx.setLineWidth(2.5)
            ctx.strokePath()

            let glowRect = bodyRect.insetBy(dx: -4, dy: -4)
            ctx.addPath(CGPath(roundedRect: glowRect, cornerWidth: isSchematic ? 7 : 13, cornerHeight: isSchematic ? 7 : 13, transform: nil))
            ctx.setStrokeColor(theme.selectionRing.copy(alpha: 0.35) ?? theme.selectionRing)
            ctx.setLineWidth(3)
            ctx.strokePath()
        }

        // Highlight connected internal copper strip(s) when hovered or net-highlighted
        for stripID in activeStrips {
            let stripHoles = spec.holes.filter { $0.stripID == stripID }
            if let first = stripHoles.first {
                var minX = origin.x + CGFloat(first.localOffset.x) * pitch
                var maxX = minX
                var minY = origin.y + CGFloat(first.localOffset.y) * pitch
                var maxY = minY
                for h in stripHoles {
                    let pt = bb.worldPosition(for: h).toCanvasPoint()
                    minX = min(minX, pt.x)
                    maxX = max(maxX, pt.x)
                    minY = min(minY, pt.y)
                    maxY = max(maxY, pt.y)
                }
                let stripRect = CGRect(x: minX - 8, y: minY - 8, width: (maxX - minX) + 16, height: (maxY - minY) + 16)
                let stripPath = CGPath(roundedRect: stripRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                ctx.addPath(stripPath)
                ctx.setFillColor(theme.accentBlue.copy(alpha: theme.isDark ? 0.28 : 0.20) ?? theme.accentBlue)
                ctx.fillPath()
                ctx.addPath(stripPath)
                ctx.setStrokeColor(theme.accentBlue.copy(alpha: 0.85) ?? theme.accentBlue)
                ctx.setLineWidth(1.5)
                ctx.strokePath()
            }
        }

        // Dynamic tie-point hole overlays (only for highlighted strips, aligned drag points, or live voltage colors)
        if !activeStrips.isEmpty || !alignedWorldPoints.isEmpty || (liveVoltageColors && !nodeVoltages.isEmpty) {
            let outerSize: CGFloat = 9.0
            let innerSize: CGFloat = 5.4
            for hole in spec.holes {
                let wp = bb.worldPosition(for: hole)
                let isStripHit = !activeStrips.isEmpty && activeStrips.contains(hole.stripID)
                let isAligned = !alignedWorldPoints.isEmpty && alignedWorldPoints.contains(wp)
                let voltage: Double? = liveVoltageColors ? nodeVoltages[wp].flatMap { abs($0) > 0.1 ? $0 : nil } : nil

                guard isStripHit || isAligned || voltage != nil else { continue }

                let p = wp.toCanvasPoint()
                if isSchematic {
                    let r: CGFloat = isAligned || isStripHit ? 4.2 : 3.0
                    let hr = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                    if isAligned {
                        ctx.setFillColor(theme.okGreen)
                        ctx.fillEllipse(in: hr)
                    } else if isStripHit {
                        ctx.setFillColor(theme.accentBlue)
                        ctx.fillEllipse(in: hr)
                    } else if let v = voltage {
                        ctx.setFillColor(theme.voltageColor(for: v))
                        ctx.fillEllipse(in: hr)
                    }
                } else {
                    let outerRect = CGRect(x: p.x - outerSize / 2, y: p.y - outerSize / 2, width: outerSize, height: outerSize)
                    let innerRect = CGRect(x: p.x - innerSize / 2, y: p.y - innerSize / 2, width: innerSize, height: innerSize)

                    let outerPath = CGPath(roundedRect: outerRect, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)
                    ctx.addPath(outerPath)
                    if isAligned {
                        ctx.setFillColor(theme.okGreen)
                    } else if isStripHit {
                        ctx.setFillColor(theme.accentBlue)
                    } else if let v = voltage {
                        ctx.setFillColor(theme.voltageColor(for: v))
                    } else {
                        ctx.setFillColor(palette.holeRim)
                    }
                    ctx.fillPath()

                    ctx.setFillColor(isAligned ? CGColor(red: 0.08, green: 0.25, blue: 0.12, alpha: 1) : palette.holeInterior)
                    ctx.fill(innerRect)
                }

                if isAligned {
                    ctx.addEllipse(in: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
                    ctx.setStrokeColor(theme.okGreen)
                    ctx.setLineWidth(2.0)
                    ctx.strokePath()
                }
            }
        }

        // Board label at top-center outside edge
        if showReferenceDesignators {
            let titleFont = cachedSystemFont(size: 10, weight: .semibold)
            drawText(
                "\(bb.label) • \(bb.kind.shortName)",
                at: CGPoint(x: origin.x + width * 0.5, y: origin.y - 10),
                font: titleFont,
                color: theme.textSecondary,
                in: ctx
            )
        }

        ctx.restoreGState()
    }

    /// Renders all static breadboard artwork (body, shadow, border, rails, trench, labels, and default holes).
    private static func drawStaticBreadboard(
        spec: BreadboardSpec,
        origin: CGPoint,
        finish: String,
        renderStyle: ComponentRenderStyle,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        let width = CGFloat(spec.gridSize.width) * pitch
        let height = CGFloat(spec.gridSize.height) * pitch
        let bodyRect = CGRect(x: origin.x, y: origin.y, width: width, height: height)
        let isSchematic = renderStyle == .schematic
        let palette = BreadboardPalette(finish: finish)

        // Body fill & elevation
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: isSchematic ? 4 : 10, cornerHeight: isSchematic ? 4 : 10, transform: nil)
        if isSchematic {
            ctx.addPath(bodyPath)
            ctx.setFillColor(theme.componentBodyFill.copy(alpha: theme.isDark ? 0.45 : 0.65) ?? theme.componentBodyFill)
            ctx.fillPath()
        } else {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: 3),
                blur: 10,
                color: CGColor(red: 0, green: 0, blue: 0, alpha: theme.isDark ? 0.45 : 0.16)
            )
            ctx.addPath(bodyPath)
            ctx.setFillColor(palette.body)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Unselected outer border
        ctx.addPath(bodyPath)
        ctx.setStrokeColor(isSchematic ? theme.componentBodyStroke.copy(alpha: 0.65) ?? theme.componentBodyStroke : palette.border)
        ctx.setLineWidth(isSchematic ? 1.0 : 1.25)
        if isSchematic {
            ctx.setLineDash(phase: 0, lengths: [6, 4])
        }
        ctx.strokePath()
        if isSchematic {
            ctx.setLineDash(phase: 0, lengths: [])
        }

        // Power rail stripes (red + and blue -)
        let railRed = CGColor(red: 0.90, green: 0.22, blue: 0.22, alpha: theme.isDark ? 0.85 : 0.78)
        let railBlue = CGColor(red: 0.08, green: 0.46, blue: 0.94, alpha: theme.isDark ? 0.85 : 0.78)

        let lineLeft = origin.x + pitch * 0.9
        let lineRight = origin.x + width - pitch * 0.9

        if spec.hasTopPowerRails {
            let yNeg = origin.y + pitch * 0.55
            let yPos = origin.y + pitch * 2.45
            drawRailStripe(from: CGPoint(x: lineLeft, y: yNeg), to: CGPoint(x: lineRight, y: yNeg), color: railBlue, sign: "−", in: ctx)
            drawRailStripe(from: CGPoint(x: lineLeft, y: yPos), to: CGPoint(x: lineRight, y: yPos), color: railRed, sign: "+", in: ctx)

            // Separator groove under top rail
            let sepY = origin.y + pitch * 3.0
            ctx.setStrokeColor(palette.border.copy(alpha: 0.55) ?? palette.border)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: origin.x + 10, y: sepY))
            ctx.addLine(to: CGPoint(x: origin.x + width - 10, y: sepY))
            ctx.strokePath()
        }

        if spec.hasTerminalStrips {
            let upperStartY = spec.hasTopPowerRails ? 4 : 1
            // Center DIP trench
            let trenchY = origin.y + CGFloat(upperStartY + 5) * pitch - pitch * 0.42
            let trenchRect = CGRect(
                x: origin.x + 6,
                y: trenchY,
                width: width - 12,
                height: pitch * 0.84
            )
            if isSchematic {
                ctx.setStrokeColor(theme.componentBodyStroke.copy(alpha: 0.35) ?? theme.componentBodyStroke)
                ctx.setLineWidth(0.8)
                ctx.stroke(trenchRect)
            } else {
                ctx.addPath(CGPath(roundedRect: trenchRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
                ctx.setFillColor(palette.trench)
                ctx.fillPath()
            }

            // Row letters A..E and F..J
            let upperRows = ["A", "B", "C", "D", "E"]
            let lowerRows = ["F", "G", "H", "I", "J"]
            let labelFont = cachedMonospacedFont(size: 8.5, weight: .semibold)
            // Schematic boards have a theme-colored body, so their lettering follows the theme.
            let labelColor = isSchematic ? theme.textSecondary.copy(alpha: 0.82) ?? theme.textSecondary : palette.lettering

            for (i, ch) in upperRows.enumerated() {
                let y = origin.y + CGFloat(upperStartY + i) * pitch
                drawText(ch, at: CGPoint(x: origin.x + pitch * 0.42, y: y), font: labelFont, color: labelColor, in: ctx)
                drawText(ch, at: CGPoint(x: origin.x + width - pitch * 0.42, y: y), font: labelFont, color: labelColor, in: ctx)
            }
            for (i, ch) in lowerRows.enumerated() {
                let y = origin.y + CGFloat(upperStartY + 6 + i) * pitch
                drawText(ch, at: CGPoint(x: origin.x + pitch * 0.42, y: y), font: labelFont, color: labelColor, in: ctx)
                drawText(ch, at: CGPoint(x: origin.x + width - pitch * 0.42, y: y), font: labelFont, color: labelColor, in: ctx)
            }

            // Column numbers: 1, 5, 10, 15, ...
            let numFont = cachedMonospacedFont(size: 8.0, weight: .semibold)
            for col in 1...spec.columns {
                if col == 1 || col % 5 == 0 {
                    let x = origin.x + CGFloat(col) * pitch
                    let topNumY = origin.y + CGFloat(upperStartY) * pitch - pitch * 0.56
                    let botNumY = origin.y + CGFloat(upperStartY + 10) * pitch + pitch * 0.56
                    drawText("\(col)", at: CGPoint(x: x, y: topNumY), font: numFont, color: labelColor, in: ctx)
                    drawText("\(col)", at: CGPoint(x: x, y: botNumY), font: numFont, color: labelColor, in: ctx)
                }
            }
        }

        if spec.hasBottomPowerRails {
            let botStartY = spec.gridSize.height - 3
            let sepY = origin.y + CGFloat(botStartY) * pitch - pitch * 0.92
            ctx.setStrokeColor(palette.border.copy(alpha: 0.55) ?? palette.border)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: origin.x + 10, y: sepY))
            ctx.addLine(to: CGPoint(x: origin.x + width - 10, y: sepY))
            ctx.strokePath()

            let yPos = origin.y + CGFloat(botStartY) * pitch - pitch * 0.45
            let yNeg = origin.y + CGFloat(botStartY + 1) * pitch + pitch * 0.45
            drawRailStripe(from: CGPoint(x: lineLeft, y: yPos), to: CGPoint(x: lineRight, y: yPos), color: railRed, sign: "+", in: ctx)
            drawRailStripe(from: CGPoint(x: lineLeft, y: yNeg), to: CGPoint(x: lineRight, y: yNeg), color: railBlue, sign: "−", in: ctx)
        }

        // Batched default tie-point holes (single CGMutablePath per layer)
        if isSchematic {
            let holesPath = CGMutablePath()
            let r: CGFloat = 3.0
            for hole in spec.holes {
                let px = origin.x + CGFloat(hole.localOffset.x) * pitch
                let py = origin.y + CGFloat(hole.localOffset.y) * pitch
                holesPath.addEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
            }
            ctx.addPath(holesPath)
            ctx.setStrokeColor(theme.componentBodyStroke.copy(alpha: 0.55) ?? theme.componentBodyStroke)
            ctx.setLineWidth(1.0)
            ctx.strokePath()
        } else {
            let outerSize: CGFloat = 9.0
            let innerSize: CGFloat = 5.4
            let halfOuter = outerSize * 0.5
            let halfInner = innerSize * 0.5
            let outerPaths = CGMutablePath()
            let innerPaths = CGMutablePath()
            for hole in spec.holes {
                let px = origin.x + CGFloat(hole.localOffset.x) * pitch
                let py = origin.y + CGFloat(hole.localOffset.y) * pitch
                outerPaths.addRoundedRect(
                    in: CGRect(x: px - halfOuter, y: py - halfOuter, width: outerSize, height: outerSize),
                    cornerWidth: 1.8,
                    cornerHeight: 1.8
                )
                innerPaths.addRect(CGRect(x: px - halfInner, y: py - halfInner, width: innerSize, height: innerSize))
            }
            ctx.addPath(outerPaths)
            ctx.setFillColor(palette.holeRim)
            ctx.fillPath()

            ctx.addPath(innerPaths)
            ctx.setFillColor(palette.holeInterior)
            ctx.fillPath()
        }
    }

    private static func drawRailStripe(from a: CGPoint, to b: CGPoint, color: CGColor, sign: String, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(2.2)
        ctx.setLineCap(.round)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()

        let signFont = cachedSystemFont(size: 10, weight: .bold)
        drawText(sign, at: CGPoint(x: a.x - 10, y: a.y), font: signFont, color: color, in: ctx)
        drawText(sign, at: CGPoint(x: b.x + 10, y: b.y), font: signFont, color: color, in: ctx)
        ctx.restoreGState()
    }

    // MARK: - Component Rendering

    public static func drawComponent(
        _ component: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry?,
        nodeVoltages: [GridPoint: Double] = [:],
        in ctx: CGContext,
        theme: CanvasTheme,
        isSelected: Bool = false,
        isHovered: Bool = false,
        showPinLabels: Bool = true,
        showReferenceDesignators: Bool = true,
        showComponentValues: Bool = true,
        hoveredPinID: String? = nil,
        connectedEndpoints: Set<PinEndpoint> = [],
        animationPhase: Double = 0,
        ghostAlpha: CGFloat = 1.0,
        isSimulating: Bool = true,
        renderStyle: ComponentRenderStyle = .physical,
        overload: ComponentOverload? = nil
    ) {
        ctx.saveGState()
        if ghostAlpha < 1.0 {
            ctx.setAlpha(ghostAlpha)
        }

        let liveTelemetry: ComponentTelemetry? = isSimulating ? telemetry : nil
        let effectivePhase: Double = isSimulating ? animationPhase : 0
        let origin = component.position.toCanvasPoint()
        let w = CGFloat(descriptor.bodySize.width) * pitch
        let h = CGFloat(descriptor.bodySize.height) * pitch
        let localRect = CGRect(x: 0, y: 0, width: w, height: h)

        let mirror = mirrorState(for: component)

        if isSimulating, let overload {
            drawOverloadHalo(
                overload,
                around: componentWorldBounds(component: component, descriptor: descriptor),
                phase: effectivePhase,
                theme: theme,
                in: ctx
            )
        }

        // Selection bounding box in world coordinates (rotated properly)
        if isSelected || isHovered {
            ctx.saveGState()
            applyTransform(origin: origin, rotation: component.rotation, to: ctx)
            // Mirroring about the pins can shift the body, so the box follows it.
            let bodyRect = CGRect(
                x: mirror.horizontal ? mirror.sumX - w : 0,
                y: mirror.vertical ? mirror.sumY - h : 0,
                width: localRect.width,
                height: localRect.height
            )
            let box = bodyRect.insetBy(dx: -7, dy: -7)
            let selPath = CGPath(roundedRect: box, cornerWidth: renderStyle == .schematic ? 4 : 8, cornerHeight: renderStyle == .schematic ? 4 : 8, transform: nil)
            if isSelected {
                ctx.addPath(selPath)
                ctx.setFillColor(theme.selectionFill)
                ctx.fillPath()
                ctx.addPath(selPath)
                ctx.setStrokeColor(theme.selectionRing)
                ctx.setLineWidth(1.8)
                ctx.strokePath()
            } else if isHovered {
                ctx.addPath(selPath)
                ctx.setStrokeColor(theme.accentBlue.copy(alpha: 0.42) ?? theme.accentBlue)
                ctx.setLineWidth(1.2)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.strokePath()
            }
            ctx.restoreGState()
        }

        // Draw component artwork in local rotated coordinates
        ctx.saveGState()
        applyTransform(origin: origin, rotation: component.rotation, to: ctx)
        applyMirror(mirror, to: ctx)
        // Text drawn inside the artwork undoes the mirroring so it stays readable.
        $textMirror.withValue(TextMirror(horizontal: mirror.horizontal, vertical: mirror.vertical)) {
        if renderStyle == .schematic {
            drawSchematicSymbol(
                component: component,
                descriptor: descriptor,
                telemetry: liveTelemetry,
                in: ctx,
                theme: theme,
                animationPhase: effectivePhase,
                isSimulating: isSimulating
            )
        } else {
            drawSymbol(
                component: component,
                descriptor: descriptor,
                telemetry: liveTelemetry,
                in: ctx,
                theme: theme,
                animationPhase: effectivePhase,
                isSimulating: isSimulating
            )
        }
        }
        ctx.restoreGState()

        if isSimulating, let liveTelemetry {
            drawEnergyCue(
                descriptor.symbolKind, telemetry: liveTelemetry, origin: origin, rotation: component.rotation,
                mirror: mirror, size: localRect.size, renderStyle: renderStyle, phase: effectivePhase,
                theme: theme, in: ctx
            )
        }

        // Draw pins in world coordinates so pads & labels stay crisp and upright
        for pin in descriptor.pins {
            let wp = component.worldPosition(for: pin)
            let p = wp.toCanvasPoint()
            let ep = PinEndpoint.componentPin(componentID: component.id, pinID: pin.id)
            let isPinHovered = (hoveredPinID == pin.id)
            let isConnected = connectedEndpoints.contains(ep)
            let pinVoltage = isSimulating ? (liveTelemetry?.pinVoltages[pin.id] ?? nodeVoltages[wp]) : nil

            drawPinPad(
                at: p,
                pin: pin,
                voltage: pinVoltage,
                isHovered: isPinHovered,
                isConnected: isConnected,
                renderStyle: renderStyle,
                in: ctx,
                theme: theme
            )

            // Draw pin labels (boards draw their own compact silkscreen labels inside)
            if showPinLabels && !printsOwnPinLabels(descriptor.symbolKind, renderStyle: renderStyle) {
                let offset = pinLabelOffset(for: pin, component: component, descriptor: descriptor)
                let lblFont = cachedMonospacedFont(size: 8.5, weight: .semibold)
                drawText(
                    pin.label,
                    at: CGPoint(x: p.x + offset.x, y: p.y + offset.y),
                    font: lblFont,
                    color: isPinHovered ? theme.accentBlue : theme.textSecondary,
                    in: ctx
                )
            }
        }

        // Overcurrent warning badge (only while actively simulating)
        if isSimulating, (overload != nil || liveTelemetry?.isOvercurrent == true || liveTelemetry?.isBlown == true) {
            let worldBounds = componentWorldBounds(component: component, descriptor: descriptor)
            let pulse = 0.75 + 0.25 * sin(effectivePhase * 10.0)
            let badgeCenter = CGPoint(x: worldBounds.maxX - 4, y: worldBounds.minY + 4)
            ctx.saveGState()
            ctx.setAlpha(CGFloat(pulse))
            ctx.setFillColor(theme.dangerRed)
            ctx.fillEllipse(in: CGRect(x: badgeCenter.x - 8, y: badgeCenter.y - 8, width: 16, height: 16))
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: badgeCenter.x - 8, y: badgeCenter.y - 8, width: 16, height: 16))
            drawText("!", at: badgeCenter, font: cachedSystemFont(size: 10.5, weight: .heavy), color: CGColor(red: 1, green: 1, blue: 1, alpha: 1), in: ctx)
            ctx.restoreGState()
        }

        // Upright component label & value subtitle (above the component unless dragged away)
        if let layout = componentLabelLayout(
            component: component,
            descriptor: descriptor,
            telemetry: liveTelemetry,
            isSimulating: isSimulating,
            showReferenceDesignators: showReferenceDesignators,
            showComponentValues: showComponentValues
        ) {
            if let anchor = layout.anchor {
                drawLabelLeader(from: anchor, to: layout.rect, theme: theme, in: ctx)
            }
            if let title = layout.title {
                drawText(title.text, at: title.center, font: componentTitleFont, color: isSelected ? theme.accentBlue : theme.textPrimary, in: ctx)
            }
            if let subtitle = layout.subtitle {
                drawText(subtitle.text, at: subtitle.center, font: componentSubtitleFont, color: theme.textSecondary, in: ctx)
            }
        }

        ctx.restoreGState()
    }

    // MARK: - Stored Energy

    /// How charged a capacitor looks, 0...1. Rises quickly over the first few volts, then eases.
    public static func capacitorChargeLevel(voltage: Double) -> Double {
        voltage.isFinite ? tanh(abs(voltage) / 6) : 0
    }

    /// How strong an inductor's field looks, 0...1. Logarithmic, so milliamps and amps both show.
    public static func inductorFieldLevel(current: Double) -> Double {
        current.isFinite ? min(1, log10(1 + abs(current) / 0.001) / 3) : 0
    }

    /// A translucent charge level on capacitors and a breathing magnetic field around inductors,
    /// drawn over the artwork in the part's own coordinates.
    private static func drawEnergyCue(
        _ kind: SymbolKind, telemetry: ComponentTelemetry, origin: CGPoint, rotation: Rotation,
        mirror: MirrorState, size: CGSize, renderStyle: ComponentRenderStyle, phase: Double,
        theme: CanvasTheme, in ctx: CGContext
    ) {
        let isCapacitor = kind == .capacitorCeramic || kind == .capacitorElectrolytic
        guard isCapacitor || kind == .inductor else { return }
        let level = CGFloat(isCapacitor
            ? capacitorChargeLevel(voltage: telemetry.voltageDrop)
            : inductorFieldLevel(current: telemetry.current))
        guard level > 0.02 else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        applyTransform(origin: origin, rotation: rotation, to: ctx)
        applyMirror(mirror, to: ctx)
        let center = CGPoint(x: size.width / 2, y: pitch)
        func tint(_ color: CGColor, _ alpha: CGFloat) -> CGColor { color.copy(alpha: alpha) ?? color }

        if isCapacitor {
            let plates: CGRect = renderStyle == .schematic
                ? CGRect(x: center.x - 4.5, y: center.y - 15, width: 9, height: 30)
                : (kind == .capacitorElectrolytic
                    ? CGRect(x: center.x - 23, y: center.y - 14, width: 46, height: 28)
                    : CGRect(x: center.x - 16, y: center.y - 16, width: 32, height: 32))
            let shape = kind == .capacitorCeramic && renderStyle != .schematic
                ? CGPath(ellipseIn: plates, transform: nil)
                : CGPath(roundedRect: plates, cornerWidth: 3, cornerHeight: 3, transform: nil)

            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 4 + 10 * level, color: tint(theme.electricCyan, 0.85 * level))
            ctx.addPath(shape)
            ctx.setStrokeColor(tint(theme.electricCyan, 0.5 * level))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
            ctx.restoreGState()

            ctx.addPath(shape)
            ctx.clip()
            ctx.setFillColor(tint(theme.electricCyan, 0.16 + 0.22 * level))
            let height = plates.height * level
            ctx.fill(CGRect(x: plates.minX, y: plates.maxY - height, width: plates.width, height: height))
        } else {
            let breath = 1 + 0.08 * CGFloat(sin(phase * 3))
            ctx.setLineWidth(1.4)
            for ring in 0..<3 {
                let spread = CGFloat(ring) * 7 * (0.4 + 0.6 * level)
                let width = (size.width - 24 + spread * 2) * breath
                let height = (34 + spread * 1.6) * breath
                ctx.setStrokeColor(tint(theme.accentBlue, level * (0.5 - 0.14 * CGFloat(ring))))
                ctx.strokeEllipse(in: CGRect(
                    x: center.x - width / 2, y: center.y - 4 - height / 2, width: width, height: height
                ))
            }
        }
    }

    // MARK: - Equation Cards

    private static var equationExpressionFont: NSFont { cachedMonospacedFont(size: 10, weight: .medium) }
    private static var equationValueFont: NSFont { cachedMonospacedDigitFont(size: 15, weight: .semibold) }

    private static func equationStrings(_ expression: String, _ result: Result<Double, EquationError>) -> (title: String, value: String) {
        let title = expression.count > 60 ? String(expression.prefix(59)) + "…" : expression
        switch result {
        case .success(let value): return (title, "= " + EquationEvaluator.format(value))
        case .failure(let error): return (title, "⚠ " + error.message)
        }
    }

    /// World-space box of a live equation card. It is at least wide enough for a typical value,
    /// so it does not jitter as the reading changes.
    public static func equationCardWorldRect(
        _ label: CanvasLabel, expression: String, result: Result<Double, EquationError>
    ) -> CGRect {
        let text = equationStrings(expression, result)
        func width(_ string: String, _ font: NSFont) -> CGFloat {
            (string as NSString).size(withAttributes: [.font: retained(font)]).width
        }
        let inner = max(96, width(text.title, equationExpressionFont), width(text.value, equationValueFont))
        let size = CGSize(width: (inner + 20).rounded(.up), height: 44)
        let center = label.position.toCanvasPoint()
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    public static func drawEquationCard(
        _ label: CanvasLabel, expression: String, result: Result<Double, EquationError>,
        isSelected: Bool = false, theme: CanvasTheme, in ctx: CGContext
    ) {
        let rect = equationCardWorldRect(label, expression: expression, result: result)
        let text = equationStrings(expression, result)
        let failed = if case .failure = result { true } else { false }
        let path = CGPath(roundedRect: rect, cornerWidth: 9, cornerHeight: 9, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28))
        ctx.addPath(path)
        ctx.setFillColor(theme.isDark
            ? CGColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 0.94)
            : CGColor(red: 0.99, green: 0.99, blue: 1.0, alpha: 0.95))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(isSelected ? theme.selectionRing : (failed ? theme.dangerRed : theme.accentBlue))
        ctx.setLineWidth(isSelected ? 2 : 1)
        ctx.strokePath()
        ctx.restoreGState()
        let accent = label.colorHex.map { CanvasTheme.color(fromHex: $0, fallback: theme.textPrimary) } ?? theme.textPrimary
        drawText(text.title, at: CGPoint(x: rect.midX, y: rect.minY + 12), font: equationExpressionFont, color: theme.textSecondary, in: ctx)
        drawText(
            text.value, at: CGPoint(x: rect.midX, y: rect.minY + 30),
            font: failed ? equationExpressionFont : equationValueFont,
            color: failed ? theme.dangerRed : accent, in: ctx
        )
    }

    /// A soft amber-to-red glow behind a part that is past its rating, breathing with the frame phase.
    static func drawOverloadHalo(
        _ overload: ComponentOverload,
        around rect: CGRect,
        phase: Double,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        // 0 just over the rating, 1 at twice the rating or more.
        let severity = CGFloat(min(1, max(0, overload.ratio - 1)))
        let pulse = CGFloat(0.5 + 0.5 * sin(phase * 4.0))
        let radius = max(rect.width, rect.height, 2 * pitch) * (0.62 + 0.2 * severity) + 4 * pulse
        let green = 0.62 - 0.44 * severity
        let alpha = 0.34 + 0.18 * severity + 0.16 * pulse
        let colors = [
            CGColor(red: 1, green: green, blue: 0.08, alpha: alpha),
            CGColor(red: 1, green: green, blue: 0.08, alpha: alpha * 0.55),
            CGColor(red: 1, green: green, blue: 0.08, alpha: 0),
        ] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1]) else { return }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        ctx.saveGState()
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        ctx.restoreGState()
    }

    public static func componentWorldBounds(component: ComponentInstance, descriptor: ComponentDescriptor) -> CGRect {
        let mirror = mirrorState(for: component)
        let minLocalX = mirror.horizontal ? mirror.gridSumX - descriptor.bodySize.width : 0
        let minLocalY = mirror.vertical ? mirror.gridSumY - descriptor.bodySize.height : 0
        let maxLocalX = minLocalX + descriptor.bodySize.width
        let maxLocalY = minLocalY + descriptor.bodySize.height
        let corners = [
            GridPoint(x: minLocalX, y: minLocalY),
            GridPoint(x: maxLocalX, y: minLocalY),
            GridPoint(x: maxLocalX, y: maxLocalY),
            GridPoint(x: minLocalX, y: maxLocalY)
        ].map { (component.position + $0.rotated(by: component.rotation)).toCanvasPoint() }

        let minX = corners.map(\.x).min() ?? 0
        let maxX = corners.map(\.x).max() ?? 0
        let minY = corners.map(\.y).min() ?? 0
        let maxY = corners.map(\.y).max() ?? 0
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // MARK: - Component & Canvas Labels

    /// World-space placement of a component's reference / value text.
    public struct ComponentLabelLayout {
        public let title: (text: String, center: CGPoint)?
        public let subtitle: (text: String, center: CGPoint)?
        /// Bounding box of the visible text, used for hit-testing.
        public let rect: CGRect
        /// Component center, present only when the text has been dragged away from it.
        public let anchor: CGPoint?
    }

    private static var componentTitleFont: NSFont { cachedSystemFont(size: 10.0, weight: .bold) }
    private static var componentSubtitleFont: NSFont { cachedMonospacedFont(size: 8.5, weight: .medium) }

    /// Returns `nil` when neither the reference nor the value is shown.
    public static func componentLabelLayout(
        component: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry? = nil,
        isSimulating: Bool = false,
        showReferenceDesignators: Bool = true,
        showComponentValues: Bool = true
    ) -> ComponentLabelLayout? {
        let titleText = showReferenceDesignators ? component.label : nil
        let subText = showComponentValues
            ? componentValueSubtitle(component: component, descriptor: descriptor, telemetry: isSimulating ? telemetry : nil, isSimulating: isSimulating)
            : nil

        let worldBounds = componentWorldBounds(component: component, descriptor: descriptor)
        let offset = component.labelOffset ?? .zero
        let shift = offset.toCanvasPoint()
        let centerX = worldBounds.midX + shift.x
        let top = worldBounds.minY + shift.y

        var rect = CGRect.null
        func line(_ text: String?, y: CGFloat, font: NSFont) -> (text: String, center: CGPoint)? {
            guard let text, !text.isEmpty else { return nil }
            let size = (text as NSString).size(withAttributes: [.font: retained(font)])
            rect = rect.union(CGRect(x: centerX - size.width / 2, y: y - size.height / 2, width: size.width, height: size.height))
            return (text, CGPoint(x: centerX, y: y))
        }
        let title = line(titleText, y: top - (subText == nil ? 9 : 17), font: componentTitleFont)
        let subtitle = line(subText, y: top - 7, font: componentSubtitleFont)
        guard !rect.isNull else { return nil }

        let anchor = offset == .zero ? nil : CGPoint(x: worldBounds.midX, y: worldBounds.midY)
        return ComponentLabelLayout(title: title, subtitle: subtitle, rect: rect, anchor: anchor)
    }

    /// Anchor cross at the component plus a dashed leader running to the edge of the moved text.
    private static func drawLabelLeader(from anchor: CGPoint, to rect: CGRect, theme: CanvasTheme, in ctx: CGContext) {
        let target = rect.insetBy(dx: -3, dy: -2)
        let dx = target.midX - anchor.x
        let dy = target.midY - anchor.y
        // Fraction of the anchor-to-center segment at which it reaches the text box.
        let scaleX = dx == 0 ? CGFloat.infinity : (target.width / 2) / abs(dx)
        let scaleY = dy == 0 ? CGFloat.infinity : (target.height / 2) / abs(dy)
        let t = max(0, 1 - min(scaleX, scaleY))

        ctx.saveGState()
        ctx.setStrokeColor(theme.textSecondary)
        ctx.setLineWidth(1.0)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.beginPath()
        ctx.move(to: anchor)
        ctx.addLine(to: CGPoint(x: anchor.x + dx * t, y: anchor.y + dy * t))
        ctx.strokePath()

        ctx.setLineDash(phase: 0, lengths: [])
        ctx.beginPath()
        ctx.move(to: CGPoint(x: anchor.x - 4, y: anchor.y))
        ctx.addLine(to: CGPoint(x: anchor.x + 4, y: anchor.y))
        ctx.move(to: CGPoint(x: anchor.x, y: anchor.y - 4))
        ctx.addLine(to: CGPoint(x: anchor.x, y: anchor.y + 4))
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func canvasLabelFontSize(_ label: CanvasLabel) -> CGFloat {
        CGFloat(max(6, min(96, label.fontSize)))
    }

    private static func canvasLabelFont(_ label: CanvasLabel) -> NSFont {
        cachedSystemFont(size: canvasLabelFontSize(label), weight: .medium)
    }

    /// World-space box of a standalone label, padded for selection and hit-testing.
    public static func canvasLabelWorldRect(_ label: CanvasLabel) -> CGRect {
        // Empty text still gets a box so the label can be selected and deleted.
        let text = label.text.isEmpty ? " " : label.text
        let size = (text as NSString).size(withAttributes: [.font: retained(canvasLabelFont(label))])
        let width = max(size.width, 16)
        let center = label.position.toCanvasPoint()
        return CGRect(x: center.x - width / 2, y: center.y - size.height / 2, width: width, height: size.height)
            .insetBy(dx: -5, dy: -3)
    }

    public static func drawCanvasLabel(
        _ label: CanvasLabel,
        isSelected: Bool = false,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        if isSelected {
            let path = CGPath(roundedRect: canvasLabelWorldRect(label), cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setFillColor(theme.selectionFill)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(theme.selectionRing)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
            ctx.restoreGState()
        }
        let color = label.colorHex.map { CanvasTheme.color(fromHex: $0, fallback: theme.textPrimary) } ?? theme.textPrimary
        drawText(label.text, at: label.position.toCanvasPoint(), font: canvasLabelFont(label), color: color, in: ctx)
    }

    // MARK: - Mirroring

    struct MirrorState {
        var horizontal = false
        var vertical = false
        /// Lowest plus highest pin offset on each axis: twice the mirror axis, in grid units.
        var gridSumX = 0
        var gridSumY = 0
        var sumX: CGFloat { CGFloat(gridSumX) * pitch }
        var sumY: CGFloat { CGFloat(gridSumY) * pitch }
    }

    private struct TextMirror: Sendable {
        var horizontal = false
        var vertical = false
    }

    @TaskLocal private static var textMirror = TextMirror()

    /// Matches `ComponentInstance.localOffset(for:)`: only catalog parts can be mirrored.
    static func mirrorState(for component: ComponentInstance) -> MirrorState {
        guard component.flippedHorizontal || component.flippedVertical,
              let pins = ComponentCatalog.shared.descriptor(for: component.typeID)?.pins else {
            return MirrorState()
        }
        let xs = pins.map(\.offset.x)
        let ys = pins.map(\.offset.y)
        return MirrorState(
            horizontal: component.flippedHorizontal,
            vertical: component.flippedVertical,
            gridSumX: (xs.min() ?? 0) + (xs.max() ?? 0),
            gridSumY: (ys.min() ?? 0) + (ys.max() ?? 0)
        )
    }

    /// Converts between unmirrored artwork points and mirrored local points (its own inverse).
    public static func mirroredLocalPoint(_ point: CGPoint, for component: ComponentInstance) -> CGPoint {
        let mirror = mirrorState(for: component)
        return CGPoint(
            x: mirror.horizontal ? mirror.sumX - point.x : point.x,
            y: mirror.vertical ? mirror.sumY - point.y : point.y
        )
    }

    private static func applyMirror(_ mirror: MirrorState, to ctx: CGContext) {
        if mirror.horizontal {
            ctx.translateBy(x: mirror.sumX, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        if mirror.vertical {
            ctx.translateBy(x: 0, y: mirror.sumY)
            ctx.scaleBy(x: 1, y: -1)
        }
    }

    // MARK: - Net Labels

    private enum NetLabelShape {
        /// Signal flag, supply bar, supply arrow, negative rail bar, three-bar ground.
        case flag, power, arrow, negative, ground
    }

    private static var netLabelFont: NSFont { cachedMonospacedFont(size: 9.5, weight: .bold) }

    private static func netLabelShape(_ label: NetLabel) -> NetLabelShape {
        if label.isGround { return .ground }
        guard label.isPowerPort else { return .flag }
        let name = label.normalizedName.uppercased()
        if name.hasPrefix("-") || name.hasPrefix("−") || name == "VEE" { return .negative }
        return name == "VCC" || name == "VDD" ? .arrow : .power
    }

    private static func netLabelText(_ label: NetLabel) -> String {
        label.normalizedName.isEmpty ? "?" : label.normalizedName
    }

    /// The badge holding the name. The connection dot sits at the label's position.
    private static func netLabelBadge(_ label: NetLabel) -> CGRect {
        let size = (netLabelText(label) as NSString).size(withAttributes: [.font: retained(netLabelFont)])
        let width = max(size.width + 12, 20)
        let height: CGFloat = 16
        let dot = label.position.toCanvasPoint()
        switch netLabelShape(label) {
        case .flag: return CGRect(x: dot.x + 6, y: dot.y - height / 2, width: width + 6, height: height)
        case .power, .arrow: return CGRect(x: dot.x - width / 2, y: dot.y - 12 - height, width: width, height: height)
        case .negative: return CGRect(x: dot.x - width / 2, y: dot.y + 13, width: width, height: height)
        case .ground: return CGRect(x: dot.x - width / 2, y: dot.y + 18, width: width, height: height)
        }
    }

    /// World-space box of a net label, for selection, hit-testing and content bounds.
    public static func netLabelWorldRect(_ label: NetLabel) -> CGRect {
        let dot = label.position.toCanvasPoint()
        return netLabelBadge(label)
            .union(CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8))
            .insetBy(dx: -2, dy: -2)
    }

    public static func drawNetLabel(
        _ label: NetLabel,
        isSelected: Bool = false,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        let shape = netLabelShape(label)
        let dot = label.position.toCanvasPoint()
        let badge = netLabelBadge(label)
        let tint: CGColor
        switch shape {
        case .flag: tint = theme.accentBlue
        case .power, .arrow: tint = theme.dangerRed
        case .negative: tint = theme.accentBlue
        case .ground: tint = theme.textPrimary
        }

        ctx.saveGState()
        if isSelected {
            let ring = CGPath(roundedRect: netLabelWorldRect(label), cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.addPath(ring)
            ctx.setFillColor(theme.selectionFill)
            ctx.fillPath()
            ctx.addPath(ring)
            ctx.setStrokeColor(theme.selectionRing)
            ctx.setLineWidth(1.8)
            ctx.strokePath()
        }

        ctx.setStrokeColor(tint)
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.beginPath()
        let body = CGMutablePath()
        switch shape {
        case .flag:
            ctx.move(to: dot)
            ctx.addLine(to: CGPoint(x: badge.minX, y: dot.y))
            body.addLines(between: [
                CGPoint(x: badge.minX, y: badge.midY),
                CGPoint(x: badge.minX + 6, y: badge.minY),
                CGPoint(x: badge.maxX, y: badge.minY),
                CGPoint(x: badge.maxX, y: badge.maxY),
                CGPoint(x: badge.minX + 6, y: badge.maxY)
            ])
            body.closeSubpath()
        case .power:
            ctx.move(to: dot)
            ctx.addLine(to: CGPoint(x: dot.x, y: badge.maxY + 3))
            ctx.move(to: CGPoint(x: dot.x - 7, y: badge.maxY + 3))
            ctx.addLine(to: CGPoint(x: dot.x + 7, y: badge.maxY + 3))
            body.addRoundedRect(in: badge, cornerWidth: 4, cornerHeight: 4)
        case .arrow:
            let tip = badge.maxY + 1
            ctx.move(to: dot)
            ctx.addLine(to: CGPoint(x: dot.x, y: tip))
            ctx.move(to: CGPoint(x: dot.x - 5, y: tip + 5))
            ctx.addLine(to: CGPoint(x: dot.x, y: tip))
            ctx.addLine(to: CGPoint(x: dot.x + 5, y: tip + 5))
            body.addRoundedRect(in: badge, cornerWidth: 4, cornerHeight: 4)
        case .negative:
            ctx.move(to: dot)
            ctx.addLine(to: CGPoint(x: dot.x, y: badge.minY - 3))
            ctx.move(to: CGPoint(x: dot.x - 7, y: badge.minY - 3))
            ctx.addLine(to: CGPoint(x: dot.x + 7, y: badge.minY - 3))
            body.addRoundedRect(in: badge, cornerWidth: 4, cornerHeight: 4)
        case .ground:
            ctx.move(to: dot)
            ctx.addLine(to: CGPoint(x: dot.x, y: dot.y + 7))
            for (offset, half) in [(CGFloat(7), CGFloat(7)), (11, 4.5), (15, 2)] {
                ctx.move(to: CGPoint(x: dot.x - half, y: dot.y + offset))
                ctx.addLine(to: CGPoint(x: dot.x + half, y: dot.y + offset))
            }
            body.addRoundedRect(in: badge, cornerWidth: 4, cornerHeight: 4)
        }
        ctx.strokePath()

        ctx.addPath(body)
        ctx.setFillColor(theme.canvasBackground)
        ctx.fillPath()
        ctx.addPath(body)
        ctx.strokePath()

        ctx.setFillColor(tint)
        ctx.fillEllipse(in: CGRect(x: dot.x - 3, y: dot.y - 3, width: 6, height: 6))
        ctx.restoreGState()

        let textCenter = CGPoint(x: shape == .flag ? badge.midX + 3 : badge.midX, y: badge.midY)
        drawText(netLabelText(label), at: textCenter, font: netLabelFont, color: theme.textPrimary, in: ctx)
    }

    private static func applyTransform(origin: CGPoint, rotation: Rotation, to ctx: CGContext) {
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.rotate(by: CGFloat(rotation.radians))
    }

    private static func drawPinPad(
        at p: CGPoint,
        pin: PinDefinition,
        voltage: Double?,
        isHovered: Bool,
        isConnected: Bool,
        renderStyle: ComponentRenderStyle,
        in ctx: CGContext,
        theme: CanvasTheme
    ) {
        if renderStyle == .schematic {
            let r: CGFloat = isHovered ? 4.4 : (isConnected ? 2.6 : 3.0)
            let padRect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            if isConnected && !isHovered {
                let dotCol = voltage.flatMap { abs($0) > 0.2 ? theme.voltageColor(for: $0) : nil } ?? theme.textPrimary
                ctx.setFillColor(dotCol)
                ctx.fillEllipse(in: padRect)
            } else {
                ctx.setFillColor(isHovered ? theme.accentBlue : theme.canvasBackground)
                ctx.fillEllipse(in: padRect)
                let ringColor: CGColor
                if isHovered {
                    ringColor = theme.accentBlue
                } else if let v = voltage, abs(v) > 0.2 {
                    ringColor = theme.voltageColor(for: v)
                } else {
                    ringColor = theme.textPrimary
                }
                ctx.setStrokeColor(ringColor)
                ctx.setLineWidth(isHovered ? 1.8 : 1.3)
                ctx.strokeEllipse(in: padRect)
            }
            return
        }

        if isHovered {
            ctx.setFillColor(theme.accentBlue.copy(alpha: 0.25) ?? theme.accentBlue)
            ctx.fillEllipse(in: CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
        }

        let r: CGFloat = isHovered ? 5.2 : 3.9
        let padRect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
        ctx.setFillColor(isHovered ? theme.accentBlue : (isConnected ? theme.componentBodyFill : theme.canvasBackground))
        ctx.fillEllipse(in: padRect)

        let ringColor: CGColor
        if isHovered {
            ringColor = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        } else if let v = voltage, abs(v) > 0.2 {
            ringColor = theme.voltageColor(for: v)
        } else {
            switch pin.role {
            case .powerPositive: ringColor = CGColor(red: 0.92, green: 0.24, blue: 0.22, alpha: 1)
            case .ground: ringColor = theme.isDark ? CGColor(red: 0.50, green: 0.56, blue: 0.65, alpha: 1) : CGColor(red: 0.20, green: 0.23, blue: 0.28, alpha: 1)
            case .gpio: ringColor = theme.accentBlue
            default: ringColor = theme.pinMetal
            }
        }

        ctx.setStrokeColor(ringColor)
        ctx.setLineWidth(isHovered ? 2.2 : 1.6)
        ctx.strokeEllipse(in: padRect)

        if isConnected && !isHovered {
            ctx.setFillColor(ringColor)
            ctx.fillEllipse(in: CGRect(x: p.x - 1.7, y: p.y - 1.7, width: 3.4, height: 3.4))
        }
    }

    /// Parts whose artwork already names its pins.
    private static func printsOwnPinLabels(_ kind: SymbolKind, renderStyle: ComponentRenderStyle) -> Bool {
        switch kind {
        case .raspberryPiHeader, .raspberryPiPico, .customIC, .timer555, .sevenSegment,
             .arduinoUno, .esp32DevKit, .ic74HC00, .ic74HC04, .l293d, .levelShifter,
             .ic74HC08, .ic74HC32, .ic74HC86, .ic74HC02, .ic74HC74, .ic74HC595, .ic74HC161, .ic74HC138, .cd4511,
             .cd4017, .ic74HC14, .lm358, .lm339, .lm386, .quadSevenSegment,
             .ic74HC4051, .ic74HC165, .eeprom24LC256, .ds3231, .acs712:
            return true
        case .pc817, .ledBarGraph, .rotaryEncoder, .joystick, .pirSensor,
             .ultrasonicSensor, .oledDisplay, .stepperMotor:
            return renderStyle == .physical
        default:
            return false
        }
    }

    private static func pinLabelOffset(for pin: PinDefinition, component: ComponentInstance, descriptor: ComponentDescriptor) -> CGPoint {
        let localCenter = CGPoint(x: Double(descriptor.bodySize.width) / 2.0, y: Double(descriptor.bodySize.height) / 2.0)
        let rot = component.localOffset(for: pin).rotated(by: component.rotation)
        let rotCenter = GridPoint(x: Int(localCenter.x.rounded()), y: Int(localCenter.y.rounded())).rotated(by: component.rotation)
        let dx = rot.x - rotCenter.x
        let dy = rot.y - rotCenter.y
        if abs(dx) >= abs(dy) {
            return CGPoint(x: dx < 0 ? -12 : 12, y: -9)
        } else {
            // Place beside the vertical lead so pin numbers never collide with the
            // centered component value label above or with vertical connecting wires.
            return CGPoint(x: 9, y: dy < 0 ? 7 : -7)
        }
    }

    private static func componentValueSubtitle(
        component: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry?,
        isSimulating: Bool
    ) -> String? {
        switch descriptor.symbolKind {
        case .resistor:
            return EngineeringFormatter.format(component.doubleProperty("resistance", default: 330), unit: "Ω")
        case .potentiometer:
            let pct = Int((component.doubleProperty("wiper", default: 0.5) * 100).rounded())
            return "\(EngineeringFormatter.format(component.doubleProperty("resistance", default: 10000), unit: "Ω")) (\(pct)%)"
        case .capacitorElectrolytic, .capacitorCeramic:
            return EngineeringFormatter.format(component.doubleProperty("capacitance", default: 1e-4), unit: "F")
        case .inductor:
            return EngineeringFormatter.format(component.doubleProperty("inductance", default: 0.01), unit: "H")
        case .voltageSource, .battery9V, .batteryPackAA, .coinCell, .usbPower:
            return EngineeringFormatter.format(component.doubleProperty("voltage", default: 5.0), unit: "V")
        case .functionGenerator:
            let freq = EngineeringFormatter.format(component.doubleProperty("frequency", default: 1.0), unit: "Hz", precision: 1)
            return "\(component.stringProperty("waveform", default: "Sine")) • \(freq)"
        case .fuse:
            let isBlown = component.boolProperty("blown", default: false) || (isSimulating && telemetry?.isBlown == true)
            return isBlown
                ? "BLOWN"
                : EngineeringFormatter.format(component.doubleProperty("maxCurrent", default: 0.5), unit: "A")
        case .diode:
            return "Vf \(String(format: "%.1f", component.doubleProperty("forwardVoltage", default: 0.7)))V"
        case .zenerDiode:
            return "Vz \(String(format: "%.1f", component.doubleProperty("zenerVoltage", default: 5.1)))V"
        case .led:
            if isSimulating, let i = telemetry?.current, i > 0.0002 {
                return EngineeringFormatter.format(i, unit: "A", precision: 1)
            }
            return nil
        case .photoresistor:
            let ohms = SensorMath.photoresistance(
                lightLevel: component.doubleProperty("lightLevel", default: 0.5),
                dark: component.doubleProperty("darkResistance", default: 100_000),
                bright: component.doubleProperty("brightResistance", default: 500)
            )
            let level = Int((component.doubleProperty("lightLevel", default: 0.5) * 100).rounded())
            return "\(level)% • \(EngineeringFormatter.format(ohms, unit: "Ω", precision: 1))"
        case .thermistor:
            let celsius = component.doubleProperty("temperature", default: 25)
            let ohms = SensorMath.thermistorResistance(
                celsius: celsius,
                nominal: component.doubleProperty("nominalResistance", default: 10_000),
                beta: component.doubleProperty("beta", default: 3_950)
            )
            return "\(Int(celsius.rounded())) °C • \(EngineeringFormatter.format(ohms, unit: "Ω", precision: 1))"
        case .relaySPDT:
            return (isSimulating && telemetry?.isActive == true) ? "ENERGIZED" : nil
        case .dcMotor:
            if isSimulating, let rpm = telemetry?.motorRPM, abs(rpm) > 1 {
                return "\(Int(rpm.rounded())) RPM"
            }
            return nil
        case .transformer, .solidStateRelay, .electretMicrophone:
            return AnalogCommRenderer.subtitle(component, descriptor: descriptor, telemetry: telemetry, isSimulating: isSimulating)
        case .lm317, .schottkyDiode, .tl431, .acs712, .ic74HC4051, .ic74HC165, .irLED, .irPhotodiode, .eeprom24LC256, .ds3231:
            return PowerInterfaceRenderer.subtitle(component, descriptor: descriptor, telemetry: telemetry, isSimulating: isSimulating)
        case .lcd1602, .logicProbe, .clockGenerator:
            return DigitalLogicRenderer.subtitle(component, descriptor: descriptor, telemetry: telemetry, isSimulating: isSimulating)
        default:
            return MegaComponentRenderer.subtitle(component, descriptor: descriptor, telemetry: telemetry, isSimulating: isSimulating)
        }
    }

    // MARK: - Exhaustive Symbol Drawing

    private static func drawSymbol(
        component: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        animationPhase: Double,
        isSimulating: Bool
    ) {
        let w = CGFloat(descriptor.bodySize.width) * pitch
        let h = CGFloat(descriptor.bodySize.height) * pitch
        let rect = CGRect(x: 0, y: 0, width: w, height: h)

        if let artwork = descriptor.artwork {
            CustomPartRenderer.draw(artwork, component: component, in: ctx, theme: theme)
            return
        }

        switch descriptor.symbolKind {
        case .voltageSource:
            drawDCPowerSupply(component, rect: rect, telemetry: telemetry, in: ctx, theme: theme)
        case .battery9V:
            drawBattery9V(component, rect: rect, in: ctx, theme: theme)
        case .batteryPackAA:
            drawBatteryPackAA(component, rect: rect, in: ctx, theme: theme)
        case .coinCell:
            drawCoinCell(component, rect: rect, in: ctx, theme: theme)
        case .usbPower:
            drawUSBPower(component, rect: rect, in: ctx, theme: theme)
        case .ground:
            drawGround(rect: rect, in: ctx, theme: theme)
        case .functionGenerator:
            drawFunctionGenerator(component, rect: rect, in: ctx, theme: theme)
        case .resistor:
            drawResistor(component, rect: rect, telemetry: telemetry, in: ctx, theme: theme)
        case .potentiometer:
            drawPotentiometer(component, rect: rect, in: ctx, theme: theme)
        case .capacitorElectrolytic:
            drawElectrolyticCap(component, rect: rect, in: ctx, theme: theme)
        case .capacitorCeramic:
            drawCeramicCap(component, rect: rect, in: ctx, theme: theme)
        case .inductor:
            drawInductor(rect: rect, in: ctx, theme: theme)
        case .fuse:
            drawFuse(component, rect: rect, telemetry: telemetry, in: ctx, theme: theme)
        case .diode:
            drawDiode(rect: rect, isZener: false, in: ctx, theme: theme)
        case .zenerDiode:
            drawDiode(rect: rect, isZener: true, in: ctx, theme: theme)
        case .led:
            drawLED(component, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating)
        case .rgbLed:
            drawRGBLED(rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating)
        case .sevenSegment:
            drawSevenSegment(component, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating)
        case .switchSPST:
            drawSwitchSPST(component, rect: rect, in: ctx, theme: theme)
        case .pushbutton:
            drawPushbutton(component, rect: rect, in: ctx, theme: theme)
        case .switchSPDT:
            drawSwitchSPDT(component, rect: rect, in: ctx, theme: theme)
        case .dipSwitch4:
            drawDIPSwitch4(component, rect: rect, in: ctx, theme: theme)
        case .npnTransistor:
            drawBJT(rect: rect, isPNP: false, telemetry: telemetry, in: ctx, theme: theme)
        case .pnpTransistor:
            drawBJT(rect: rect, isPNP: true, telemetry: telemetry, in: ctx, theme: theme)
        case .nMosfet:
            drawMOSFET(isPChannel: false, telemetry: telemetry, in: ctx, theme: theme)
        case .pMosfet:
            drawMOSFET(isPChannel: true, telemetry: telemetry, in: ctx, theme: theme)
        case .opAmp:
            drawOpAmp(rect: rect, in: ctx, theme: theme)
        case .timer555:
            drawTimer555(rect: rect, descriptor: descriptor, telemetry: telemetry, in: ctx, theme: theme)
        case .raspberryPiHeader:
            drawRaspberryPi4(component, descriptor: descriptor, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating)
        case .raspberryPiPico:
            drawRaspberryPiPico(component, descriptor: descriptor, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating)
        case .buzzer:
            drawBuzzer(rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating)
        case .dcMotor:
            drawDCMotor(rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating)
        case .voltmeter:
            let text = isSimulating ? formatVoltage(telemetry?.voltageDrop ?? 0) : "— V"
            drawMeter(rect: rect, label: "VOLTMETER", valueText: text, accent: CGColor(red: 0.96, green: 0.72, blue: 0.12, alpha: 1), in: ctx, theme: theme)
        case .ammeter:
            let text = isSimulating ? EngineeringFormatter.format(telemetry?.current ?? 0, unit: "A", precision: 2) : "— A"
            drawMeter(rect: rect, label: "AMMETER", valueText: text, accent: theme.electricCyan, in: ctx, theme: theme)
        case .oscilloscopeProbe:
            drawScopeProbe(component, rect: rect, telemetry: telemetry, in: ctx, theme: theme)
        case .customIC:
            drawCustomIC(component, descriptor: descriptor, in: ctx, theme: theme)
        case .arduinoUno:
            ExpansionRenderer.drawArduinoUno(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: .physical)
        case .esp32DevKit:
            ExpansionRenderer.drawESP32DevKit(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: .physical)
        case .photoresistor:
            ExpansionRenderer.drawPhotoresistor(component, rect: rect, in: ctx, theme: theme, renderStyle: .physical)
        case .thermistor:
            ExpansionRenderer.drawThermistor(component, rect: rect, in: ctx, theme: theme, renderStyle: .physical)
        case .relaySPDT:
            ExpansionRenderer.drawRelay(rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .physical)
        case .servoMotor:
            ExpansionRenderer.drawServo(component, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .physical)
        case .ic74HC00:
            drawDIPPackage(rect: rect, title: "74HC00", subtitle: "QUAD NAND", descriptor: descriptor, in: ctx, theme: theme)
        case .ic74HC04:
            drawDIPPackage(rect: rect, title: "74HC04", subtitle: "HEX NOT", descriptor: descriptor, in: ctx, theme: theme)
        case .lm7805, .ams1117, .lipoPack, .solarCell, .barrelJack,
             .slidePotentiometer, .rotaryEncoder, .joystick, .pirSensor, .ultrasonicSensor,
             .tmp36, .hallSensor, .ledBarGraph, .neoPixelStrip, .oledDisplay,
             .stepperMotor, .speaker, .l293d, .pc817, .levelShifter,
             .crystal:
            MegaComponentRenderer.draw(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: .physical)
        case .ic74HC08, .ic74HC32, .ic74HC86, .ic74HC02, .ic74HC74, .ic74HC595, .ic74HC161, .ic74HC138, .cd4511,
             .lcd1602, .logicProbe, .clockGenerator:
            DigitalLogicRenderer.draw(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .physical)
        case .cd4017, .ic74HC14, .lm358, .lm339, .lm386, .bridgeRectifier, .transformer, .solidStateRelay, .quadSevenSegment, .electretMicrophone:
            AnalogCommRenderer.draw(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .physical)
        case .lm317, .schottkyDiode, .tl431, .acs712, .ic74HC4051, .ic74HC165, .irLED, .irPhotodiode, .eeprom24LC256, .ds3231:
            PowerInterfaceRenderer.draw(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .physical)
        }
    }

    // MARK: - Clean Schematic Rendering

    private static func drawSchematicSymbol(
        component: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        animationPhase: Double,
        isSimulating: Bool
    ) {
        let w = CGFloat(descriptor.bodySize.width) * pitch
        let h = CGFloat(descriptor.bodySize.height) * pitch
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let stroke = theme.textPrimary
        let cy = pitch
        let cx = rect.midX

        if let artwork = descriptor.artwork {
            CustomPartRenderer.draw(artwork, component: component, in: ctx, theme: theme)
            return
        }

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch descriptor.symbolKind {
        case .resistor:
            let bx: CGFloat = 18
            let bw = rect.width - bx * 2
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy))
            ctx.addLine(to: CGPoint(x: bx, y: cy))
            let segs = 6
            let segW = bw / CGFloat(segs)
            for i in 0..<segs {
                let x = bx + segW * (CGFloat(i) + 0.5)
                let y = i.isMultiple(of: 2) ? cy - 9 : cy + 9
                ctx.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.addLine(to: CGPoint(x: bx + bw, y: cy))
            ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()

        case .potentiometer:
            let leadY = pitch * 2
            let bx: CGFloat = 18
            let bw = rect.width - bx * 2
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: leadY))
            ctx.addLine(to: CGPoint(x: bx, y: leadY))
            let segs = 6
            let segW = bw / CGFloat(segs)
            for i in 0..<segs {
                let x = bx + segW * (CGFloat(i) + 0.5)
                let y = i.isMultiple(of: 2) ? leadY - 8 : leadY + 8
                ctx.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.addLine(to: CGPoint(x: bx + bw, y: leadY))
            ctx.addLine(to: CGPoint(x: rect.width, y: leadY))
            ctx.strokePath()
            // Wiper arrow from top pin
            let wiper = max(0, min(1, component.doubleProperty("wiper", default: 0.5)))
            let wx = bx + bw * CGFloat(0.15 + wiper * 0.70)
            ctx.setStrokeColor(theme.accentBlue)
            ctx.move(to: CGPoint(x: cx, y: 0))
            ctx.addLine(to: CGPoint(x: cx, y: leadY - 22))
            ctx.addLine(to: CGPoint(x: wx, y: leadY - 9))
            ctx.strokePath()
            ctx.setFillColor(theme.accentBlue)
            drawArrowHead(tip: CGPoint(x: wx, y: leadY - 8), from: CGPoint(x: cx, y: leadY - 22), size: 6.5, in: ctx)

        case .capacitorCeramic, .capacitorElectrolytic:
            let gap: CGFloat = 4.5
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy))
            ctx.addLine(to: CGPoint(x: cx - gap, y: cy))
            ctx.move(to: CGPoint(x: cx + gap, y: cy))
            ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            // Left plate
            ctx.move(to: CGPoint(x: cx - gap, y: cy - 15))
            ctx.addLine(to: CGPoint(x: cx - gap, y: cy + 15))
            ctx.strokePath()
            if descriptor.symbolKind == .capacitorElectrolytic {
                // Curved negative plate + polarity plus
                ctx.addArc(center: CGPoint(x: cx + gap + 18, y: cy), radius: 22, startAngle: .pi - 0.65, endAngle: .pi + 0.65, clockwise: false)
                ctx.strokePath()
                drawText("+", at: CGPoint(x: cx - gap - 9, y: cy - 11), font: cachedSystemFont(size: 10, weight: .bold), color: stroke, in: ctx)
            } else {
                ctx.move(to: CGPoint(x: cx + gap, y: cy - 15))
                ctx.addLine(to: CGPoint(x: cx + gap, y: cy + 15))
                ctx.strokePath()
            }

        case .inductor:
            let startX: CGFloat = 18
            let coils = 4
            let coilW = (rect.width - startX * 2) / CGFloat(coils)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy))
            ctx.addLine(to: CGPoint(x: startX, y: cy))
            ctx.move(to: CGPoint(x: rect.width - startX, y: cy))
            ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            for i in 0..<coils {
                let lx = startX + coilW * (CGFloat(i) + 0.5)
                ctx.addArc(center: CGPoint(x: lx, y: cy), radius: coilW * 0.5, startAngle: .pi, endAngle: 0, clockwise: false)
                ctx.strokePath()
            }

        case .fuse:
            let bx: CGFloat = 20
            let bw = rect.width - bx * 2
            let isBlown = component.boolProperty("blown", default: false) || (isSimulating && telemetry?.isBlown == true)
            ctx.setStrokeColor(isBlown ? theme.dangerRed : stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy))
            ctx.addLine(to: CGPoint(x: bx, y: cy))
            ctx.move(to: CGPoint(x: bx + bw, y: cy))
            ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            if isBlown {
                ctx.move(to: CGPoint(x: bx, y: cy))
                ctx.addLine(to: CGPoint(x: cx - 7, y: cy - 5))
                ctx.move(to: CGPoint(x: cx + 7, y: cy + 5))
                ctx.addLine(to: CGPoint(x: bx + bw, y: cy))
            } else {
                ctx.addCurve(to: CGPoint(x: cx, y: cy), control1: CGPoint(x: bx + bw * 0.18, y: cy - 12), control2: CGPoint(x: cx - bw * 0.12, y: cy - 12))
                ctx.addCurve(to: CGPoint(x: bx + bw, y: cy), control1: CGPoint(x: cx + bw * 0.12, y: cy + 12), control2: CGPoint(x: bx + bw * 0.82, y: cy + 12))
            }
            ctx.strokePath()

        case .voltageSource, .battery9V, .batteryPackAA, .coinCell, .usbPower:
            let r: CGFloat = min(20, min(rect.width, rect.height) * 0.36)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy))
            ctx.addLine(to: CGPoint(x: cx - r, y: cy))
            ctx.move(to: CGPoint(x: cx + r, y: cy))
            ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            drawText("−", at: CGPoint(x: cx - r * 0.45, y: cy), font: cachedSystemFont(size: 11, weight: .bold), color: stroke, in: ctx)
            drawText("+", at: CGPoint(x: cx + r * 0.45, y: cy), font: cachedSystemFont(size: 11, weight: .bold), color: theme.dangerRed, in: ctx)

        case .functionGenerator:
            let r: CGFloat = 20
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy))
            ctx.addLine(to: CGPoint(x: cx - r, y: cy))
            ctx.move(to: CGPoint(x: cx + r, y: cy))
            ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.beginPath()
            for i in 0...20 {
                let t = CGFloat(i) / 20.0
                let x = cx - 12 + t * 24
                let y = cy - sin(t * .pi * 2) * 7
                if i == 0 { ctx.move(to: CGPoint(x: x, y: y)) } else { ctx.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.strokePath()

        case .ground:
            drawGround(rect: rect, in: ctx, theme: theme)

        case .diode:
            drawDiode(rect: rect, isZener: false, in: ctx, theme: theme)

        case .zenerDiode:
            drawDiode(rect: rect, isZener: true, in: ctx, theme: theme)

        case .led:
            let brightness = isSimulating ? max(0, min(1, telemetry?.brightness ?? 0)) : 0
            drawSchematicLED(colorName: component.stringProperty("color", default: "Red"), level: ledGlowLevel(brightness), rect: rect, in: ctx, theme: theme)

        case .rgbLed:
            let body = rect.insetBy(dx: 8, dy: 8)
            let glow = rgbGlow(isSimulating ? telemetry?.rgbBrightness : nil)
            let center = CGPoint(x: body.midX, y: body.midY)
            drawLEDHalo(at: center, innerRadius: 8, outerRadius: 44 + glow.level * 22, color: glow.color, level: glow.level, in: ctx, theme: theme)
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fill(body)
            if glow.level > 0 {
                ctx.setFillColor(glow.color.copy(alpha: 0.35 + glow.level * 0.6) ?? glow.color)
                ctx.fill(body)
            }
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.6)
            ctx.stroke(body)
            for col in 0..<4 {
                let px = CGFloat(col) * pitch
                ctx.move(to: CGPoint(x: px, y: rect.height))
                ctx.addLine(to: CGPoint(x: px, y: body.maxY))
            }
            ctx.strokePath()
            drawLEDHotSpot(at: center, radius: 14, level: glow.level, in: ctx)
            // Lit fills are saturated or white-hot, so dark ink keeps the lettering legible.
            let ink = glow.level > 0 ? CGColor(red: 0.05, green: 0.05, blue: 0.07, alpha: 1) : stroke
            drawText("RGB", at: center, font: cachedMonospacedFont(size: 8.5, weight: .bold), color: ink, in: ctx)

        case .sevenSegment:
            let body = rect.insetBy(dx: 8, dy: 8)
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fill(body)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.6)
            ctx.stroke(body)
            let levels = isSimulating ? (telemetry?.segmentBrightness ?? [:]) : [:]
            if levels.values.contains(where: { ledGlowLevel($0) > 0 }) {
                drawSegmentDigit(
                    colorName: component.stringProperty("color", default: "Red"),
                    levels: levels,
                    center: CGPoint(x: body.midX, y: body.midY),
                    width: 30, halfHeight: 28, thickness: 5,
                    offColor: theme.componentBodyStroke.copy(alpha: 0.22) ?? theme.componentBodyStroke,
                    in: ctx, theme: theme
                )
            } else {
                drawText("7-SEG", at: CGPoint(x: body.midX, y: body.midY), font: cachedMonospacedFont(size: 8.5, weight: .bold), color: stroke, in: ctx)
            }

        case .switchSPST:
            let x1: CGFloat = 20
            let x2: CGFloat = rect.width - 20
            let isClosed = component.boolProperty("closed", default: true)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy)); ctx.addLine(to: CGPoint(x: x1, y: cy))
            ctx.move(to: CGPoint(x: x2, y: cy)); ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            ctx.setStrokeColor(isClosed ? theme.okGreen : stroke)
            ctx.move(to: CGPoint(x: x1, y: cy))
            ctx.addLine(to: isClosed ? CGPoint(x: x2, y: cy) : CGPoint(x: x2 - 4, y: cy - 15))
            ctx.strokePath()
            ctx.setFillColor(stroke)
            ctx.fillEllipse(in: CGRect(x: x1 - 3, y: cy - 3, width: 6, height: 6))
            ctx.fillEllipse(in: CGRect(x: x2 - 3, y: cy - 3, width: 6, height: 6))

        case .pushbutton:
            let x1: CGFloat = 20
            let x2: CGFloat = rect.width - 20
            let isPressed = component.boolProperty("closed", default: false)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy)); ctx.addLine(to: CGPoint(x: x1, y: cy))
            ctx.move(to: CGPoint(x: x2, y: cy)); ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            let barY: CGFloat = isPressed ? cy - 1 : cy - 10
            ctx.setStrokeColor(isPressed ? theme.accentBlue : stroke)
            ctx.move(to: CGPoint(x: x1 - 2, y: barY)); ctx.addLine(to: CGPoint(x: x2 + 2, y: barY))
            ctx.move(to: CGPoint(x: cx, y: barY)); ctx.addLine(to: CGPoint(x: cx, y: barY - 10))
            ctx.strokePath()
            ctx.setFillColor(stroke)
            ctx.fillEllipse(in: CGRect(x: x1 - 3, y: cy - 3, width: 6, height: 6))
            ctx.fillEllipse(in: CGRect(x: x2 - 3, y: cy - 3, width: 6, height: 6))

        case .switchSPDT:
            let pos = component.stringProperty("position", default: "A")
            let pCom = CGPoint(x: 18, y: pitch)
            let pA = CGPoint(x: rect.width - 18, y: 6)
            let pB = CGPoint(x: rect.width - 18, y: pitch * 2 - 6)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: pitch)); ctx.addLine(to: pCom)
            ctx.move(to: CGPoint(x: rect.width, y: 0)); ctx.addLine(to: pA)
            ctx.move(to: CGPoint(x: rect.width, y: pitch * 2)); ctx.addLine(to: pB)
            ctx.strokePath()
            ctx.setStrokeColor(theme.accentBlue)
            ctx.move(to: pCom); ctx.addLine(to: pos == "A" ? pA : pB)
            ctx.strokePath()
            ctx.setFillColor(stroke)
            for pt in [pCom, pA, pB] {
                ctx.fillEllipse(in: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6))
            }

        case .dipSwitch4:
            let body = CGRect(x: 8, y: 10, width: rect.width - 16, height: rect.height - 20)
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fill(body)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.5)
            ctx.stroke(body)
            for i in 1...4 {
                let x = CGFloat(i) * pitch
                let isOn = component.boolProperty("sw\(i)", default: i == 1)
                ctx.setStrokeColor(stroke)
                ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: body.minY + 12))
                ctx.move(to: CGPoint(x: x, y: rect.height)); ctx.addLine(to: CGPoint(x: x, y: body.maxY - 12))
                ctx.strokePath()
                ctx.setStrokeColor(isOn ? theme.okGreen : stroke)
                ctx.move(to: CGPoint(x: x, y: body.maxY - 12))
                ctx.addLine(to: isOn ? CGPoint(x: x, y: body.minY + 12) : CGPoint(x: x + 6, y: body.minY + 14))
                ctx.strokePath()
            }

        case .npnTransistor:
            drawBJT(rect: rect, isPNP: false, telemetry: telemetry, in: ctx, theme: theme)
        case .pnpTransistor:
            drawBJT(rect: rect, isPNP: true, telemetry: telemetry, in: ctx, theme: theme)
        case .nMosfet:
            drawMOSFET(isPChannel: false, telemetry: telemetry, in: ctx, theme: theme)
        case .pMosfet:
            drawMOSFET(isPChannel: true, telemetry: telemetry, in: ctx, theme: theme)
        case .opAmp:
            drawOpAmp(rect: rect, in: ctx, theme: theme)

        case .timer555:
            drawSchematicBoxPackage(rect: rect, title: "NE555", subtitle: "TIMER", descriptor: descriptor, in: ctx, theme: theme)
        case .ic74HC00:
            drawSchematicBoxPackage(rect: rect, title: "74HC00", subtitle: "QUAD NAND", descriptor: descriptor, in: ctx, theme: theme)
        case .ic74HC04:
            drawSchematicBoxPackage(rect: rect, title: "74HC04", subtitle: "HEX NOT", descriptor: descriptor, in: ctx, theme: theme)
        case .customIC:
            drawSchematicBoxPackage(rect: rect, title: descriptor.displayName, subtitle: "IC", descriptor: descriptor, in: ctx, theme: theme)
        case .raspberryPiHeader:
            drawSchematicBoard(component, descriptor: descriptor, title: "RPi 4", subtitle: "40-PIN", telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating)
        case .raspberryPiPico:
            drawSchematicBoard(component, descriptor: descriptor, title: "PICO", subtitle: "RP2040", telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating)
        case .arduinoUno:
            ExpansionRenderer.drawArduinoUno(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: .schematic)
        case .esp32DevKit:
            ExpansionRenderer.drawESP32DevKit(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: .schematic)
        case .photoresistor:
            ExpansionRenderer.drawPhotoresistor(component, rect: rect, in: ctx, theme: theme, renderStyle: .schematic)
        case .thermistor:
            ExpansionRenderer.drawThermistor(component, rect: rect, in: ctx, theme: theme, renderStyle: .schematic)
        case .relaySPDT:
            ExpansionRenderer.drawRelay(rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .schematic)
        case .servoMotor:
            ExpansionRenderer.drawServo(component, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .schematic)

        case .lm7805, .ams1117, .lipoPack, .solarCell, .barrelJack,
             .slidePotentiometer, .rotaryEncoder, .joystick, .pirSensor, .ultrasonicSensor,
             .tmp36, .hallSensor, .ledBarGraph, .neoPixelStrip, .oledDisplay,
             .stepperMotor, .speaker, .l293d, .pc817, .levelShifter,
             .crystal:
            MegaComponentRenderer.draw(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, animationPhase: animationPhase, isSimulating: isSimulating, renderStyle: .schematic)
        case .ic74HC08, .ic74HC32, .ic74HC86, .ic74HC02, .ic74HC74, .ic74HC595, .ic74HC161, .ic74HC138, .cd4511,
             .lcd1602, .logicProbe, .clockGenerator:
            DigitalLogicRenderer.draw(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .schematic)
        case .cd4017, .ic74HC14, .lm358, .lm339, .lm386, .bridgeRectifier, .transformer, .solidStateRelay, .quadSevenSegment, .electretMicrophone:
            AnalogCommRenderer.draw(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .schematic)
        case .lm317, .schottkyDiode, .tl431, .acs712, .ic74HC4051, .ic74HC165, .irLED, .irPhotodiode, .eeprom24LC256, .ds3231:
            PowerInterfaceRenderer.draw(component, descriptor: descriptor, rect: rect, telemetry: telemetry, in: ctx, theme: theme, isSimulating: isSimulating, renderStyle: .schematic)

        case .buzzer:
            let active = isSimulating && (telemetry?.isActive == true)
            let r: CGFloat = 18
            ctx.setStrokeColor(active ? theme.electricCyan : stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy)); ctx.addLine(to: CGPoint(x: cx - r, y: cy))
            ctx.move(to: CGPoint(x: cx + r, y: cy)); ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            drawText("BZ", at: CGPoint(x: cx, y: cy), font: cachedMonospacedFont(size: 8.5, weight: .bold), color: active ? theme.electricCyan : stroke, in: ctx)

        case .dcMotor:
            let rpm = isSimulating ? (telemetry?.motorRPM ?? 0) : 0
            let r: CGFloat = 20
            ctx.setStrokeColor(abs(rpm) > 1 ? theme.accentBlue : stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy)); ctx.addLine(to: CGPoint(x: cx - r, y: cy))
            ctx.move(to: CGPoint(x: cx + r, y: cy)); ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            drawText("M", at: CGPoint(x: cx, y: cy), font: cachedSystemFont(size: 13, weight: .bold), color: abs(rpm) > 1 ? theme.accentBlue : stroke, in: ctx)

        case .voltmeter:
            let r: CGFloat = 20
            let text = isSimulating ? formatVoltage(telemetry?.voltageDrop ?? 0) : "V"
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy)); ctx.addLine(to: CGPoint(x: cx - r, y: cy))
            ctx.move(to: CGPoint(x: cx + r, y: cy)); ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            drawText(text, at: CGPoint(x: cx, y: cy), font: isSimulating ? cachedMonospacedDigitFont(size: 8.5, weight: .bold) : cachedSystemFont(size: 12, weight: .bold), color: stroke, in: ctx)

        case .ammeter:
            let r: CGFloat = 20
            let text = isSimulating ? EngineeringFormatter.format(telemetry?.current ?? 0, unit: "A", precision: 1) : "A"
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(2.0)
            ctx.move(to: CGPoint(x: 0, y: cy)); ctx.addLine(to: CGPoint(x: cx - r, y: cy))
            ctx.move(to: CGPoint(x: cx + r, y: cy)); ctx.addLine(to: CGPoint(x: rect.width, y: cy))
            ctx.strokePath()
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            drawText(text, at: CGPoint(x: cx, y: cy), font: isSimulating ? cachedMonospacedDigitFont(size: 8.5, weight: .bold) : cachedSystemFont(size: 12, weight: .bold), color: stroke, in: ctx)

        case .oscilloscopeProbe:
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.8)
            ctx.move(to: CGPoint(x: 0, y: cy)); ctx.addLine(to: CGPoint(x: 16, y: cy))
            ctx.strokePath()
            let box = CGRect(x: 16, y: cy - 11, width: rect.width - 16, height: 22)
            ctx.setFillColor(theme.componentBodyFill)
            ctx.fill(box)
            ctx.stroke(box)
            drawText("CH", at: CGPoint(x: box.midX, y: box.midY), font: cachedMonospacedFont(size: 8.5, weight: .bold), color: stroke, in: ctx)
        }

        ctx.restoreGState()
    }

    static func drawSchematicBoxPackage(rect: CGRect, title: String, subtitle: String, descriptor: ComponentDescriptor, in ctx: CGContext, theme: CanvasTheme) {
        let body = rect.insetBy(dx: 10, dy: 4)
        ctx.setStrokeColor(theme.textPrimary)
        ctx.setLineWidth(1.5)
        for pin in descriptor.pins {
            let py = CGFloat(pin.offset.y) * pitch
            if pin.offset.x == 0 {
                ctx.move(to: CGPoint(x: 0, y: py)); ctx.addLine(to: CGPoint(x: body.minX, y: py))
            } else {
                ctx.move(to: CGPoint(x: body.maxX, y: py)); ctx.addLine(to: CGPoint(x: rect.width, y: py))
            }
        }
        ctx.strokePath()
        ctx.setFillColor(theme.componentBodyFill)
        ctx.fill(body)
        ctx.stroke(body)
        drawText(title, at: CGPoint(x: body.midX, y: body.midY - 6), font: cachedMonospacedFont(size: 9.0, weight: .bold), color: theme.textPrimary, in: ctx)
        drawText(subtitle, at: CGPoint(x: body.midX, y: body.midY + 6), font: cachedSystemFont(size: 6.5, weight: .semibold), color: theme.textSecondary, in: ctx)
        let pinFont = cachedMonospacedFont(size: 6.5, weight: .semibold)
        for pin in descriptor.pins {
            let py = CGFloat(pin.offset.y) * pitch
            let x = pin.offset.x == 0 ? body.minX + 13 : body.maxX - 14
            drawText(pin.label, at: CGPoint(x: x, y: py), font: pinFont, color: theme.textSecondary, in: ctx)
        }
    }

    private static func drawSchematicBoard(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        title: String,
        subtitle: String,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        animationPhase: Double,
        isSimulating: Bool
    ) {
        let w = CGFloat(descriptor.bodySize.width) * pitch + (descriptor.symbolKind == .raspberryPiHeader ? 20 : 0)
        let h = CGFloat(descriptor.bodySize.height) * pitch
        let body = CGRect(x: 4, y: 0, width: w - 8, height: h)
        ctx.setFillColor(theme.componentBodyFill)
        ctx.fill(body)
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.5)
        ctx.stroke(body)
        drawText(title, at: CGPoint(x: body.midX, y: body.midY - 8), font: cachedMonospacedFont(size: 9.5, weight: .bold), color: theme.textPrimary, in: ctx)
        drawText(subtitle, at: CGPoint(x: body.midX, y: body.midY + 6), font: cachedMonospacedFont(size: 7.5, weight: .medium), color: theme.textSecondary, in: ctx)
        let pinFont = cachedMonospacedFont(size: 6.2, weight: .bold)
        let powered = c.boolProperty("powered", default: true)
        for pin in descriptor.pins {
            let px = CGFloat(pin.offset.x) * pitch
            let py = CGFloat(pin.offset.y) * pitch
            let isLeft = descriptor.symbolKind == .raspberryPiHeader ? (pin.offset.x == 6) : (pin.offset.x == 0)
            let labelX = descriptor.symbolKind == .raspberryPiHeader ? (isLeft ? px - 26 : px + 26) : (isLeft ? body.minX + 18 : body.maxX - 18)
            drawText(pin.label, at: CGPoint(x: labelX, y: py), font: pinFont, color: theme.textPrimary, in: ctx)
            if pin.role == .gpio {
                let dim = theme.componentBodyStroke.copy(alpha: 0.45) ?? theme.componentBodyStroke
                if isSimulating {
                    let mode = c.stringProperty("mode_\(pin.id)", default: "LOW")
                    let pinV = telemetry?.pinVoltages[pin.id] ?? 0
                    let isLit = (mode == "BLINK") ? (sin(animationPhase * 4.5) > 0 || pinV > 1.5) : (mode == "HIGH" || pinV > 1.5)
                    ctx.setFillColor(powered && isLit ? theme.accentBlue : dim)
                } else {
                    ctx.setFillColor(dim)
                }
                let dotX = descriptor.symbolKind == .raspberryPiHeader ? (isLeft ? px + 9 : px - 8) : (isLeft ? body.minX + 6 : body.maxX - 6)
                ctx.fillEllipse(in: CGRect(x: dotX - 2.2, y: py - 2.2, width: 4.4, height: 4.4))
            }
        }
    }

    // MARK: - Power & Sources

    private static func drawLeadsHorizontal(y: CGFloat, from x1: CGFloat, to x2: CGFloat, bodyStart: CGFloat, bodyEnd: CGFloat, in ctx: CGContext, theme: CanvasTheme) {
        ctx.setStrokeColor(theme.pinMetal)
        ctx.setLineWidth(2.4)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: x1, y: y))
        ctx.addLine(to: CGPoint(x: bodyStart, y: y))
        ctx.move(to: CGPoint(x: bodyEnd, y: y))
        ctx.addLine(to: CGPoint(x: x2, y: y))
        ctx.strokePath()
    }

    private static func drawDCPowerSupply(_ c: ComponentInstance, rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme) {
        let pinY = pitch
        drawLeadsHorizontal(y: pinY, from: 0, to: rect.width, bodyStart: 10, bodyEnd: rect.width - 10, in: ctx, theme: theme)

        let body = CGRect(x: 10, y: 4, width: rect.width - 20, height: rect.height - 8)
        let path = CGPath(roundedRect: body, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.2))
        ctx.addPath(path)
        ctx.setFillColor(theme.isDark ? CGColor(red: 0.16, green: 0.19, blue: 0.24, alpha: 1) : CGColor(red: 0.92, green: 0.94, blue: 0.97, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        // Mini blue LCD readout
        let lcd = CGRect(x: body.minX + 6, y: body.minY + 10, width: body.width - 12, height: 26)
        ctx.addPath(CGPath(roundedRect: lcd, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.setFillColor(theme.lcdBackground)
        ctx.fillPath()
        let v = c.doubleProperty("voltage", default: 5.0)
        drawText(String(format: "%.1f V", v), at: CGPoint(x: lcd.midX, y: lcd.midY), font: cachedMonospacedDigitFont(size: 12, weight: .bold), color: theme.lcdForeground, in: ctx)

        // Terminal jacks
        ctx.setFillColor(CGColor(red: 0.15, green: 0.16, blue: 0.19, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: body.minX + 12, y: body.maxY - 18, width: 10, height: 10))
        ctx.setFillColor(CGColor(red: 0.90, green: 0.22, blue: 0.20, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: body.maxX - 22, y: body.maxY - 18, width: 10, height: 10))
        drawText("DC PSU", at: CGPoint(x: body.midX, y: body.maxY - 13), font: cachedSystemFont(size: 7.5, weight: .bold), color: theme.textSecondary, in: ctx)
    }

    private static func drawBattery9V(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let pinY = pitch
        drawLeadsHorizontal(y: pinY, from: 0, to: rect.width, bodyStart: 12, bodyEnd: rect.width - 14, in: ctx, theme: theme)

        let body = CGRect(x: 12, y: 10, width: rect.width - 26, height: rect.height - 20)
        let rPath = CGPath(roundedRect: body, cornerWidth: 6, cornerHeight: 6, transform: nil)
        // Copper top + matte black lower half (iconic 9V aesthetic)
        ctx.saveGState()
        ctx.addPath(rPath)
        ctx.clip()
        ctx.setFillColor(CGColor(red: 0.14, green: 0.15, blue: 0.17, alpha: 1))
        ctx.fill(body)
        ctx.setFillColor(CGColor(red: 0.80, green: 0.50, blue: 0.20, alpha: 1))
        ctx.fill(CGRect(x: body.maxX - 24, y: body.minY, width: 24, height: body.height))
        ctx.restoreGState()

        ctx.addPath(rPath)
        ctx.setStrokeColor(CGColor(red: 0.45, green: 0.45, blue: 0.48, alpha: 0.8))
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        // Positive snap nub
        let nub = CGRect(x: body.maxX, y: pinY - 6, width: 6, height: 12)
        ctx.addPath(CGPath(roundedRect: nub, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(CGColor(red: 0.78, green: 0.80, blue: 0.84, alpha: 1))
        ctx.fillPath()

        let v = c.doubleProperty("voltage", default: 9.0)
        drawText(String(format: "%.0fV", v), at: CGPoint(x: body.minX + 24, y: body.midY), font: cachedSystemFont(size: 15, weight: .heavy), color: CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1), in: ctx)
        drawText("+", at: CGPoint(x: body.maxX - 12, y: body.midY), font: cachedSystemFont(size: 14, weight: .bold), color: CGColor(red: 0.12, green: 0.08, blue: 0.04, alpha: 1), in: ctx)
        drawText("−", at: CGPoint(x: body.minX + 8, y: body.midY), font: cachedSystemFont(size: 13, weight: .bold), color: CGColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1), in: ctx)
    }

    private static func drawBatteryPackAA(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        drawLeadsHorizontal(y: pitch, from: 0, to: rect.width, bodyStart: 10, bodyEnd: rect.width - 10, in: ctx, theme: theme)
        let body = CGRect(x: 10, y: 6, width: rect.width - 20, height: rect.height - 12)
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(CGColor(red: 0.12, green: 0.14, blue: 0.17, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        let count = max(1, min(6, c.intProperty("cellCount", default: 4)))
        let pad: CGFloat = 5
        let cellH = (body.height - pad * 2) / CGFloat(count) - 2
        for i in 0..<count {
            let cy = body.minY + pad + CGFloat(i) * (cellH + 2)
            let cr = CGRect(x: body.minX + 8, y: cy, width: body.width - 16, height: max(4, cellH))
            ctx.addPath(CGPath(roundedRect: cr, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.setFillColor(CGColor(red: 0.15, green: 0.56, blue: 0.34, alpha: 1))
            ctx.fillPath()
            ctx.setFillColor(CGColor(red: 0.88, green: 0.62, blue: 0.18, alpha: 1))
            ctx.fill(CGRect(x: cr.maxX - 10, y: cr.minY, width: 10, height: cr.height))
        }
        drawText("\(count)×AA", at: CGPoint(x: body.midX, y: body.midY), font: cachedSystemFont(size: 9.5, weight: .bold), color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.95), in: ctx)
    }

    private static func drawCoinCell(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        drawLeadsHorizontal(y: pitch, from: 0, to: rect.width, bodyStart: 8, bodyEnd: rect.width - 8, in: ctx, theme: theme)
        let r = min(rect.width, rect.height) * 0.42
        let cRect = CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
        ctx.setFillColor(CGColor(red: 0.80, green: 0.83, blue: 0.87, alpha: 1))
        ctx.fillEllipse(in: cRect)
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(red: 0.46, green: 0.49, blue: 0.54, alpha: 1))
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: cRect)
        ctx.strokeEllipse(in: cRect.insetBy(dx: 5, dy: 5))
        drawText("CR2032", at: CGPoint(x: rect.midX, y: rect.midY - 6), font: cachedSystemFont(size: 8.5, weight: .bold), color: CGColor(red: 0.18, green: 0.20, blue: 0.24, alpha: 1), in: ctx)
        drawText("3V +", at: CGPoint(x: rect.midX, y: rect.midY + 6), font: cachedSystemFont(size: 9.5, weight: .heavy), color: CGColor(red: 0.18, green: 0.20, blue: 0.24, alpha: 1), in: ctx)
    }

    private static func drawUSBPower(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let body = CGRect(x: 4, y: 4, width: rect.width - 14, height: rect.height - 8)
        // PCB green breakout
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.setFillColor(CGColor(red: 0.10, green: 0.44, blue: 0.25, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.20, green: 0.65, blue: 0.40, alpha: 1))
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        // Silver USB shell
        let usb = CGRect(x: -2, y: body.midY - 12, width: 22, height: 24)
        ctx.addPath(CGPath(roundedRect: usb, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.setFillColor(CGColor(red: 0.78, green: 0.81, blue: 0.86, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.42, green: 0.46, blue: 0.52, alpha: 1))
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        // Leads to pins at (3,0) and (3,2)
        ctx.setStrokeColor(theme.pinMetal)
        ctx.setLineWidth(2.2)
        ctx.move(to: CGPoint(x: body.maxX, y: 0))
        ctx.addLine(to: CGPoint(x: rect.width, y: 0))
        ctx.move(to: CGPoint(x: body.maxX, y: rect.height))
        ctx.addLine(to: CGPoint(x: rect.width, y: rect.height))
        ctx.strokePath()

        drawText("USB", at: CGPoint(x: usb.midX, y: usb.midY), font: cachedSystemFont(size: 7.5, weight: .heavy), color: CGColor(red: 0.22, green: 0.25, blue: 0.30, alpha: 1), in: ctx)
        drawText("5V", at: CGPoint(x: body.maxX - 16, y: body.midY), font: cachedSystemFont(size: 10, weight: .heavy), color: CGColor(red: 1, green: 1, blue: 1, alpha: 1), in: ctx)
    }

    private static func drawGround(rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let cx = rect.midX
        ctx.setStrokeColor(theme.textPrimary)
        ctx.setLineWidth(2.4)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: cx, y: 0))
        ctx.addLine(to: CGPoint(x: cx, y: pitch * 0.85))
        ctx.strokePath()

        let widths: [(CGFloat, CGFloat)] = [(16, pitch * 0.85), (10, pitch * 1.15), (4.5, pitch * 1.45)]
        for (hw, y) in widths {
            ctx.move(to: CGPoint(x: cx - hw, y: y))
            ctx.addLine(to: CGPoint(x: cx + hw, y: y))
            ctx.strokePath()
        }
    }

    private static func drawFunctionGenerator(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        drawLeadsHorizontal(y: pitch, from: 0, to: rect.width, bodyStart: 10, bodyEnd: rect.width - 10, in: ctx, theme: theme)
        let body = CGRect(x: 10, y: 4, width: rect.width - 20, height: rect.height - 8)
        let path = CGPath(roundedRect: body, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(theme.isDark ? CGColor(red: 0.14, green: 0.18, blue: 0.25, alpha: 1) : CGColor(red: 0.20, green: 0.24, blue: 0.31, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(theme.accentBlue.copy(alpha: 0.7) ?? theme.accentBlue)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        let screen = CGRect(x: body.minX + 6, y: body.minY + 7, width: body.width - 12, height: 30)
        ctx.addPath(CGPath(roundedRect: screen, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.setFillColor(theme.lcdBackground)
        ctx.fillPath()

        // Tiny waveform icon
        let wave = c.stringProperty("waveform", default: "Sine")
        ctx.saveGState()
        ctx.setStrokeColor(theme.electricCyan)
        ctx.setLineWidth(1.8)
        ctx.setLineJoin(.round)
        let sx = screen.minX + 6
        let ex = screen.maxX - 6
        let midY = screen.midY
        let amp: CGFloat = 9
        let steps = 28
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = sx + (ex - sx) * t
            let y: CGFloat
            switch wave {
            case "Square":
                y = (t < 0.25 || (t >= 0.5 && t < 0.75)) ? midY - amp : midY + amp
            case "Triangle":
                let phase = (t * 2).truncatingRemainder(dividingBy: 1.0)
                y = phase < 0.5 ? midY + amp - 4 * amp * phase : midY - amp + 4 * amp * (phase - 0.5)
            default:
                y = midY - sin(t * 2 * .pi * 2) * amp
            }
            if i == 0 { ctx.move(to: CGPoint(x: x, y: y)) } else { ctx.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.strokePath()
        ctx.restoreGState()

        drawText("FUNC GEN", at: CGPoint(x: body.midX, y: body.maxY - 12), font: cachedSystemFont(size: 7.5, weight: .bold), color: CGColor(red: 0.75, green: 0.82, blue: 0.92, alpha: 1), in: ctx)
    }

    // MARK: - Passives

    private static func drawResistor(_ c: ComponentInstance, rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        let bodyW: CGFloat = 52
        let bodyH: CGFloat = 20
        let bx = (rect.width - bodyW) / 2
        let by = cy - bodyH / 2
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: bx, bodyEnd: bx + bodyW, in: ctx, theme: theme)

        let bodyRect = CGRect(x: bx, y: by, width: bodyW, height: bodyH)
        let path = CGPath(roundedRect: bodyRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        if telemetry?.isOvercurrent == true {
            ctx.setShadow(offset: .zero, blur: 10, color: theme.dangerRed)
        } else {
            ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22))
        }
        ctx.addPath(path)
        ctx.setFillColor(CGColor(red: 0.87, green: 0.77, blue: 0.60, alpha: 1)) // classic beige axial body
        ctx.fillPath()
        ctx.restoreGState()

        // Authentic 4-band EIA color code clipped inside resistor body
        let bands = ResistorColorCode.fourBands(for: c.doubleProperty("resistance", default: 330))
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let xs: [CGFloat] = [bx + 9, bx + 18, bx + 27, bx + 40]
        for (i, bandColor) in bands.enumerated() {
            ctx.setFillColor(bandColor)
            ctx.fill(CGRect(x: xs[i], y: by, width: 5, height: bodyH))
        }
        // Glossy specular strip
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.fill(CGRect(x: bx, y: by + 2, width: bodyW, height: 4))
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 0.55, green: 0.45, blue: 0.30, alpha: 0.85))
        ctx.setLineWidth(1.1)
        ctx.strokePath()
    }

    private static func drawPotentiometer(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let leadY = pitch * 2
        drawLeadsHorizontal(y: leadY, from: 0, to: rect.width, bodyStart: rect.midX - 24, bodyEnd: rect.midX + 24, in: ctx, theme: theme)
        // Wiper pin lead at top center (2, 0)
        ctx.setStrokeColor(theme.pinMetal)
        ctx.setLineWidth(2.4)
        ctx.move(to: CGPoint(x: rect.midX, y: 0))
        ctx.addLine(to: CGPoint(x: rect.midX, y: rect.midY - 12))
        ctx.strokePath()

        let base = CGRect(x: rect.midX - 26, y: rect.midY - 22, width: 52, height: 48)
        ctx.addPath(CGPath(roundedRect: base, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(CGColor(red: 0.14, green: 0.40, blue: 0.72, alpha: 1)) // classic blue trimpot
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.08, green: 0.26, blue: 0.50, alpha: 1))
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        // Rotating dial knob matching wiper (0.01..0.99 mapped across 270 deg)
        let center = CGPoint(x: base.midX, y: base.midY)
        let knobR: CGFloat = 16
        ctx.setFillColor(CGColor(red: 0.90, green: 0.92, blue: 0.95, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: center.x - knobR, y: center.y - knobR, width: knobR * 2, height: knobR * 2))
        ctx.setStrokeColor(CGColor(red: 0.30, green: 0.34, blue: 0.40, alpha: 1))
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: CGRect(x: center.x - knobR, y: center.y - knobR, width: knobR * 2, height: knobR * 2))

        let wiper = max(0, min(1, c.doubleProperty("wiper", default: 0.5)))
        let angle = (135.0 + wiper * 270.0) * .pi / 180.0
        ctx.setStrokeColor(theme.accentBlue)
        ctx.setLineWidth(3.0)
        ctx.setLineCap(.round)
        ctx.move(to: center)
        ctx.addLine(to: CGPoint(x: center.x + CGFloat(cos(angle)) * (knobR - 3), y: center.y + CGFloat(sin(angle)) * (knobR - 3)))
        ctx.strokePath()
    }

    private static func drawElectrolyticCap(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        let bodyW: CGFloat = 46
        let bodyH: CGFloat = 28
        let bx = (rect.width - bodyW) / 2
        let by = cy - bodyH / 2
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: bx, bodyEnd: bx + bodyW, in: ctx, theme: theme)

        let bodyRect = CGRect(x: bx, y: by, width: bodyW, height: bodyH)
        let path = CGPath(roundedRect: bodyRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        // Teal electrolytic cylinder
        ctx.setFillColor(CGColor(red: 0.08, green: 0.38, blue: 0.62, alpha: 1))
        ctx.fill(bodyRect)
        // White/silver negative polarity stripe on right side
        ctx.setFillColor(CGColor(red: 0.88, green: 0.91, blue: 0.95, alpha: 0.92))
        ctx.fill(CGRect(x: bx + bodyW - 11, y: by, width: 11, height: bodyH))
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 0.06, green: 0.25, blue: 0.44, alpha: 1))
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        drawText("+", at: CGPoint(x: bx + 10, y: cy), font: cachedSystemFont(size: 12, weight: .heavy), color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.95), in: ctx)
        drawText("−", at: CGPoint(x: bx + bodyW - 5.5, y: cy), font: cachedSystemFont(size: 11, weight: .heavy), color: CGColor(red: 0.14, green: 0.20, blue: 0.28, alpha: 1), in: ctx)
    }

    private static func drawCeramicCap(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: rect.midX - 16, bodyEnd: rect.midX + 16, in: ctx, theme: theme)
        let disc = CGRect(x: rect.midX - 16, y: cy - 16, width: 32, height: 32)
        ctx.setFillColor(CGColor(red: 0.88, green: 0.56, blue: 0.24, alpha: 1)) // classic orange ceramic disc
        ctx.fillEllipse(in: disc)
        ctx.setStrokeColor(CGColor(red: 0.62, green: 0.36, blue: 0.12, alpha: 1))
        ctx.setLineWidth(1.4)
        ctx.strokeEllipse(in: disc)
        let uf = c.doubleProperty("capacitance", default: 1e-6)
        let code = uf < 1e-6 ? "102" : "104"
        drawText(code, at: CGPoint(x: disc.midX, y: disc.midY), font: cachedMonospacedFont(size: 9, weight: .bold), color: CGColor(red: 0.28, green: 0.14, blue: 0.04, alpha: 1), in: ctx)
    }

    private static func drawInductor(rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        let startX: CGFloat = 18
        let coils = 4
        let coilW = (rect.width - startX * 2) / CGFloat(coils)
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: startX, bodyEnd: rect.width - startX, in: ctx, theme: theme)

        // Core bar
        ctx.setStrokeColor(theme.textSecondary.copy(alpha: 0.5) ?? theme.textSecondary)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: startX, y: cy - 14))
        ctx.addLine(to: CGPoint(x: rect.width - startX, y: cy - 14))
        ctx.strokePath()

        // Copper coils (clockwise: false arches upward in flipped Y-down coords)
        ctx.setStrokeColor(CGColor(red: 0.82, green: 0.48, blue: 0.22, alpha: 1))
        ctx.setLineWidth(3.0)
        ctx.setLineCap(.round)
        for i in 0..<coils {
            let cx = startX + coilW * (CGFloat(i) + 0.5)
            ctx.addArc(center: CGPoint(x: cx, y: cy), radius: coilW * 0.5, startAngle: .pi, endAngle: 0, clockwise: false)
            ctx.strokePath()
        }
    }

    private static func drawFuse(_ c: ComponentInstance, rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        let bx: CGFloat = 18
        let bw = rect.width - bx * 2
        let bh: CGFloat = 18
        let by = cy - bh / 2
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: bx, bodyEnd: bx + bw, in: ctx, theme: theme)

        let glass = CGRect(x: bx + 8, y: by, width: bw - 16, height: bh)
        ctx.setFillColor(CGColor(red: 0.85, green: 0.93, blue: 1.0, alpha: theme.isDark ? 0.20 : 0.55))
        ctx.fill(glass)
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.2)
        ctx.stroke(glass)

        // End caps
        ctx.setFillColor(CGColor(red: 0.78, green: 0.80, blue: 0.84, alpha: 1))
        ctx.fill(CGRect(x: bx, y: by - 1, width: 10, height: bh + 2))
        ctx.fill(CGRect(x: bx + bw - 10, y: by - 1, width: 10, height: bh + 2))

        let isBlown = (telemetry?.isBlown == true) || c.boolProperty("blown", default: false)
        ctx.setLineWidth(1.8)
        if isBlown {
            ctx.setStrokeColor(theme.dangerRed)
            ctx.move(to: CGPoint(x: glass.minX, y: cy))
            ctx.addLine(to: CGPoint(x: glass.midX - 5, y: cy - 3))
            ctx.move(to: CGPoint(x: glass.midX + 5, y: cy + 3))
            ctx.addLine(to: CGPoint(x: glass.maxX, y: cy))
            ctx.strokePath()
        } else {
            ctx.setStrokeColor(theme.textPrimary)
            ctx.move(to: CGPoint(x: glass.minX, y: cy))
            ctx.addLine(to: CGPoint(x: glass.maxX, y: cy))
            ctx.strokePath()
        }
    }

    // MARK: - Diodes & LEDs

    private static func drawDiode(rect: CGRect, isZener: Bool, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        let cx = rect.midX
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: cx - 12, bodyEnd: cx + 12, in: ctx, theme: theme)

        ctx.setFillColor(theme.componentBodyFill)
        ctx.setStrokeColor(theme.textPrimary)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: cx - 12, y: cy - 11))
        ctx.addLine(to: CGPoint(x: cx - 12, y: cy + 11))
        ctx.addLine(to: CGPoint(x: cx + 10, y: cy))
        ctx.closePath()
        ctx.drawPath(using: .fillStroke)

        // Cathode bar
        ctx.move(to: CGPoint(x: cx + 11, y: cy - 11))
        ctx.addLine(to: CGPoint(x: cx + 11, y: cy + 11))
        if isZener {
            ctx.move(to: CGPoint(x: cx + 6, y: cy - 13))
            ctx.addLine(to: CGPoint(x: cx + 11, y: cy - 11))
            ctx.move(to: CGPoint(x: cx + 11, y: cy + 11))
            ctx.addLine(to: CGPoint(x: cx + 16, y: cy + 13))
        }
        ctx.strokePath()
    }

    private static func ledCGColor(for name: String) -> CGColor {
        switch name.lowercased() {
        case "green":  return CGColor(red: 0.16, green: 0.90, blue: 0.36, alpha: 1)
        case "blue":   return CGColor(red: 0.10, green: 0.56, blue: 1.00, alpha: 1)
        case "yellow": return CGColor(red: 1.00, green: 0.86, blue: 0.14, alpha: 1)
        case "white":  return CGColor(red: 0.96, green: 0.98, blue: 1.00, alpha: 1)
        default:       return CGColor(red: 1.00, green: 0.20, blue: 0.22, alpha: 1)
        }
    }

    // MARK: LED light

    /// Maps linear current brightness (1.0 = 20 mA) to perceived light output, so a
    /// 1–2 mA LED is visibly dim and 10 mA already reads as fully on. Zero means off.
    private static func ledGlowLevel(_ brightness: Double) -> CGFloat {
        guard brightness > 0.02 else { return 0 }
        return CGFloat(pow(min(brightness, 1), 0.45))
    }

    /// A white halo vanishes on a light canvas, and pale yellow nearly does, so use deeper tints there.
    private static func ledHaloColor(for name: String, theme: CanvasTheme) -> CGColor {
        if !theme.isDark {
            switch name.lowercased() {
            case "white":  return CGColor(red: 0.45, green: 0.66, blue: 1.00, alpha: 1)
            case "yellow": return CGColor(red: 1.00, green: 0.72, blue: 0.00, alpha: 1)
            default: break
            }
        }
        return ledCGColor(for: name)
    }

    /// Mixed colour and glow level of an RGB LED.
    private static func rgbGlow(_ rgb: (r: Double, g: Double, b: Double)?) -> (color: CGColor, level: CGFloat) {
        let r = max(0, rgb?.r ?? 0), g = max(0, rgb?.g ?? 0), b = max(0, rgb?.b ?? 0)
        let peak = max(r, g, b)
        let level = ledGlowLevel(peak)
        guard level > 0 else { return (CGColor(red: 0.85, green: 0.88, blue: 0.92, alpha: 1), 0) }
        return (CGColor(red: CGFloat(r / peak), green: CGFloat(g / peak), blue: CGFloat(b / peak), alpha: 1), level)
    }

    /// Soft multi-stop radial halo around a lit emitter.
    private static func drawLEDHalo(at center: CGPoint, innerRadius: CGFloat, outerRadius: CGFloat, color: CGColor, level: CGFloat, in ctx: CGContext, theme: CanvasTheme) {
        guard level > 0 else { return }
        let rgb = theme.rgbTuple(for: color)
        let stops: [(location: CGFloat, alpha: CGFloat)] = [(0, 0.95), (0.25, 0.70), (0.50, 0.36), (0.75, 0.13), (1, 0)]
        let colors = stops.map { CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: $0.alpha * level) } as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: stops.map(\.location)) else { return }
        ctx.saveGState()
        // Additive-style light on dark canvases; screen would wash out to nothing on white.
        if theme.isDark { ctx.setBlendMode(.screen) }
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: innerRadius, endCenter: center, endRadius: outerRadius, options: [.drawsBeforeStartLocation])
        ctx.restoreGState()
    }

    /// White-hot centre of a lit die.
    private static func drawLEDHotSpot(at center: CGPoint, radius: CGFloat, level: CGFloat, in ctx: CGContext) {
        guard level > 0 else { return }
        let colors = [
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: level),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: level * 0.75),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)
        ] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.35, 1]) else { return }
        ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius * (0.55 + level * 0.45), options: [])
    }

    private static func drawSchematicLED(colorName: String, level: CGFloat, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        let cx = rect.midX
        let lit = level > 0
        let color = ledCGColor(for: colorName)
        let halo = ledHaloColor(for: colorName, theme: theme)
        drawLEDHalo(at: CGPoint(x: cx, y: cy), innerRadius: 6, outerRadius: 30 + level * 26, color: halo, level: level, in: ctx, theme: theme)

        drawDiode(rect: rect, isZener: false, in: ctx, theme: theme)

        if lit {
            ctx.move(to: CGPoint(x: cx - 12, y: cy - 11))
            ctx.addLine(to: CGPoint(x: cx - 12, y: cy + 11))
            ctx.addLine(to: CGPoint(x: cx + 10, y: cy))
            ctx.closePath()
            ctx.setFillColor(color.copy(alpha: 0.45 + level * 0.55) ?? color)
            ctx.setStrokeColor(theme.textPrimary)
            ctx.setLineWidth(2.0)
            ctx.drawPath(using: .fillStroke)
            drawLEDHotSpot(at: CGPoint(x: cx - 5, y: cy), radius: 8, level: level, in: ctx)
        }

        // Two outward photon arrows
        let rayColor = lit ? halo : theme.textPrimary
        ctx.setStrokeColor(rayColor)
        ctx.setFillColor(rayColor)
        ctx.setLineWidth(lit ? 1.5 + level : 1.5)
        for start in [CGPoint(x: cx - 2, y: cy - 15), CGPoint(x: cx + 7, y: cy - 12)] {
            let reach = 9 + level * 4
            let end = CGPoint(x: start.x + reach, y: start.y - reach - 1)
            ctx.move(to: start)
            ctx.addLine(to: end)
            ctx.strokePath()
            drawArrowHead(tip: end, from: start, size: 5.0 + level * 1.5, in: ctx)
        }
    }

    private static func drawLED(_ c: ComponentInstance, rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme, animationPhase: Double, isSimulating: Bool) {
        let cy = pitch
        let cx = rect.midX
        let center = CGPoint(x: cx, y: cy)
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: cx - 16, bodyEnd: cx + 16, in: ctx, theme: theme)

        let colorName = c.stringProperty("color", default: "Red")
        let baseColor = ledCGColor(for: colorName)
        let level = ledGlowLevel(isSimulating ? (telemetry?.brightness ?? 0) : 0)
        drawLEDHalo(at: center, innerRadius: 12, outerRadius: 30 + level * 34, color: ledHaloColor(for: colorName, theme: theme), level: level, in: ctx, theme: theme)

        // Dome housing with flat cathode side
        let domeR: CGFloat = 15
        let domeRect = CGRect(x: cx - domeR, y: cy - domeR, width: domeR * 2, height: domeR * 2)
        let rgb = theme.rgbTuple(for: baseColor)
        ctx.setFillColor(CGColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: level > 0 ? 0.55 + level * 0.45 : 0.28))
        ctx.fillEllipse(in: domeRect)
        ctx.setStrokeColor(CGColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.95))
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: domeRect)
        drawLEDHotSpot(at: center, radius: domeR - 2, level: level, in: ctx)

        // Flat cathode notch bar on right
        ctx.setStrokeColor(theme.textPrimary)
        ctx.setLineWidth(2.4)
        ctx.move(to: CGPoint(x: cx + domeR, y: cy - 8))
        ctx.addLine(to: CGPoint(x: cx + domeR, y: cy + 8))
        ctx.strokePath()

        // Specular lens glint
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.55 + level * 0.35))
        ctx.fillEllipse(in: CGRect(x: cx - 8, y: cy - 9, width: 7, height: 5))
    }

    private static func drawRGBLED(rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme, isSimulating: Bool) {
        let cx = rect.midX - pitch * 0.5
        let cy = pitch * 1.35

        // Legs to pins (0,3), (1,3), (2,3), (3,3)
        ctx.setStrokeColor(theme.pinMetal)
        ctx.setLineWidth(2.2)
        for col in 0..<4 {
            let px = CGFloat(col) * pitch
            ctx.move(to: CGPoint(x: px, y: rect.height))
            ctx.addLine(to: CGPoint(x: px, y: cy + 12))
        }
        ctx.strokePath()

        let rgb = isSimulating ? (telemetry?.rgbBrightness ?? (r: 0, g: 0, b: 0)) : (r: 0, g: 0, b: 0)
        let glow = rgbGlow(rgb)
        let center = CGPoint(x: cx, y: cy)
        drawLEDHalo(at: center, innerRadius: 18, outerRadius: 40 + glow.level * 34, color: glow.color, level: glow.level, in: ctx, theme: theme)

        let dome = CGRect(x: cx - 22, y: cy - 22, width: 44, height: 44)
        ctx.setFillColor(glow.color.copy(alpha: glow.level > 0 ? 0.55 + glow.level * 0.45 : 0.25) ?? glow.color)
        ctx.fillEllipse(in: dome)
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: dome)
        drawLEDHotSpot(at: center, radius: 18, level: glow.level, in: ctx)

        let r = ledGlowLevel(rgb.r)
        let g = ledGlowLevel(rgb.g)
        let b = ledGlowLevel(rgb.b)

        // Tiny R / G / B internal dots
        let dots: [(CGFloat, CGColor)] = [
            (-10, CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 0.3 + r * 0.7)),
            (0, CGColor(red: 0.15, green: 0.92, blue: 0.35, alpha: 0.3 + g * 0.7)),
            (10, CGColor(red: 0.15, green: 0.56, blue: 1, alpha: 0.3 + b * 0.7))
        ]
        for (dx, c) in dots {
            ctx.setFillColor(c)
            ctx.fillEllipse(in: CGRect(x: cx + dx - 3.5, y: cy - 3.5, width: 7, height: 7))
        }
    }

    private static func drawSevenSegment(_ c: ComponentInstance, rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme, isSimulating: Bool) {
        let body = rect.insetBy(dx: 6, dy: 8)
        // Metallic pin leads at top & bottom (columns 1..4)
        ctx.setFillColor(CGColor(red: 0.76, green: 0.79, blue: 0.84, alpha: 1))
        for col in 1...4 {
            let px = CGFloat(col) * pitch
            ctx.fill(CGRect(x: px - 2.5, y: 0, width: 5, height: 10))
            ctx.fill(CGRect(x: px - 2.5, y: rect.height - 10, width: 5, height: 10))
        }
        let path = CGPath(roundedRect: body, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        drawSegmentDigit(
            colorName: c.stringProperty("color", default: "Red"),
            levels: isSimulating ? (telemetry?.segmentBrightness ?? [:]) : [:],
            center: CGPoint(x: body.midX, y: body.midY),
            width: 40, halfHeight: 42, thickness: 7,
            offColor: CGColor(red: 0.20, green: 0.22, blue: 0.25, alpha: 0.65),
            in: ctx, theme: theme
        )
    }

    private static func drawSegmentDigit(colorName: String, levels: [String: Double], center: CGPoint, width sw: CGFloat, halfHeight sh: CGFloat, thickness t: CGFloat, offColor: CGColor, in ctx: CGContext, theme: CanvasTheme) {
        let rgb = theme.rgbTuple(for: ledHaloColor(for: colorName, theme: theme))
        let sx = center.x
        let sy = center.y

        func drawSeg(_ key: String, _ segRect: CGRect) {
            let lvl = ledGlowLevel(levels[key] ?? 0)
            ctx.saveGState()
            if lvl > 0 {
                ctx.setShadow(offset: .zero, blur: 12 * lvl, color: CGColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: lvl))
            }
            ctx.addPath(CGPath(roundedRect: segRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
            ctx.setFillColor(lvl > 0 ? CGColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.35 + lvl * 0.65) : offColor)
            ctx.fillPath()
            ctx.restoreGState()
        }

        drawSeg("a", CGRect(x: sx - sw / 2 + 3, y: sy - sh - t / 2, width: sw - 6, height: t))
        drawSeg("g", CGRect(x: sx - sw / 2 + 3, y: sy - t / 2, width: sw - 6, height: t))
        drawSeg("d", CGRect(x: sx - sw / 2 + 3, y: sy + sh - t / 2, width: sw - 6, height: t))
        drawSeg("f", CGRect(x: sx - sw / 2 - t / 2, y: sy - sh + 3, width: t, height: sh - 6))
        drawSeg("b", CGRect(x: sx + sw / 2 - t / 2, y: sy - sh + 3, width: t, height: sh - 6))
        drawSeg("e", CGRect(x: sx - sw / 2 - t / 2, y: sy + 3, width: t, height: sh - 6))
        drawSeg("c", CGRect(x: sx + sw / 2 - t / 2, y: sy + 3, width: t, height: sh - 6))
    }

    // MARK: - Switches

    private static func drawSwitchSPST(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        let x1: CGFloat = 18
        let x2: CGFloat = rect.width - 18
        let isClosed = c.boolProperty("closed", default: true)

        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: x1, bodyEnd: x2, in: ctx, theme: theme)

        // Tactile backing pill
        let bg = CGRect(x: 8, y: 4, width: rect.width - 16, height: rect.height - 8)
        ctx.addPath(CGPath(roundedRect: bg, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.setFillColor(isClosed
            ? (theme.okGreen.copy(alpha: theme.isDark ? 0.16 : 0.12) ?? theme.componentBodyFill)
            : theme.componentBodyFill)
        ctx.fillPath()
        ctx.setStrokeColor(isClosed ? theme.okGreen : theme.componentBodyStroke)
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        // Pivot lever
        ctx.setStrokeColor(isClosed ? theme.okGreen : theme.textPrimary)
        ctx.setLineWidth(3.2)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: x1, y: cy))
        ctx.addLine(to: isClosed ? CGPoint(x: x2, y: cy) : CGPoint(x: x2 - 4, y: cy - 15))
        ctx.strokePath()

        // Contacts
        ctx.setFillColor(theme.textPrimary)
        ctx.fillEllipse(in: CGRect(x: x1 - 4, y: cy - 4, width: 8, height: 8))
        ctx.fillEllipse(in: CGRect(x: x2 - 4, y: cy - 4, width: 8, height: 8))
    }

    private static func drawPushbutton(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        let isPressed = c.boolProperty("closed", default: false)
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: 14, bodyEnd: rect.width - 14, in: ctx, theme: theme)

        let housing = CGRect(x: rect.midX - 20, y: rect.midY - 20, width: 40, height: 40)
        ctx.addPath(CGPath(roundedRect: housing, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(CGColor(red: 0.72, green: 0.75, blue: 0.80, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.36, green: 0.40, blue: 0.46, alpha: 1))
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        // Inner circular cap (depresses visually when pressed)
        let capR: CGFloat = isPressed ? 11.5 : 13.0
        let capRect = CGRect(x: rect.midX - capR, y: rect.midY - capR + (isPressed ? 1.5 : 0), width: capR * 2, height: capR * 2)
        ctx.setFillColor(isPressed ? theme.accentBlue : CGColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1))
        ctx.fillEllipse(in: capRect)
        ctx.setStrokeColor(isPressed ? theme.electricCyan : CGColor(red: 0.38, green: 0.42, blue: 0.48, alpha: 1))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: capRect)
    }

    private static func drawSwitchSPDT(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let com = CGPoint(x: 0, y: pitch)
        let a = CGPoint(x: rect.width, y: 0)
        let b = CGPoint(x: rect.width, y: pitch * 2)
        let pos = c.stringProperty("position", default: "A")

        let body = CGRect(x: 10, y: -4, width: rect.width - 20, height: pitch * 2 + 8)
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.setFillColor(theme.componentBodyFill)
        ctx.fillPath()
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        let pCom = CGPoint(x: 18, y: com.y)
        let pA = CGPoint(x: rect.width - 18, y: a.y + 8)
        let pB = CGPoint(x: rect.width - 18, y: b.y - 8)

        ctx.setStrokeColor(theme.pinMetal)
        ctx.setLineWidth(2.2)
        ctx.move(to: com); ctx.addLine(to: pCom)
        ctx.move(to: a); ctx.addLine(to: pA)
        ctx.move(to: b); ctx.addLine(to: pB)
        ctx.strokePath()

        ctx.setStrokeColor(theme.accentBlue)
        ctx.setLineWidth(3.2)
        ctx.setLineCap(.round)
        ctx.move(to: pCom)
        ctx.addLine(to: pos == "A" ? pA : pB)
        ctx.strokePath()

        ctx.setFillColor(theme.textPrimary)
        for pt in [pCom, pA, pB] {
            ctx.fillEllipse(in: CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7))
        }
    }

    private static func drawDIPSwitch4(_ c: ComponentInstance, rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let body = CGRect(x: 6, y: 10, width: rect.width - 12, height: rect.height - 20)
        // Silver DIP legs connecting to pins (1..4, y=0 and y=3)
        ctx.setFillColor(CGColor(red: 0.76, green: 0.79, blue: 0.84, alpha: 1))
        for i in 1...4 {
            let x = CGFloat(i) * pitch
            ctx.fill(CGRect(x: x - 2.5, y: 0, width: 5, height: 12))
            ctx.fill(CGRect(x: x - 2.5, y: rect.height - 12, width: 5, height: 12))
        }
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.setFillColor(CGColor(red: 0.78, green: 0.16, blue: 0.16, alpha: 1)) // iconic red DIP block
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.48, green: 0.08, blue: 0.08, alpha: 1))
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        drawText("ON", at: CGPoint(x: body.midX, y: body.minY + 6), font: cachedSystemFont(size: 6.5, weight: .heavy), color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.9), in: ctx)

        for i in 1...4 {
            let x = CGFloat(i) * pitch
            let isOn = c.boolProperty("sw\(i)", default: i == 1)
            let slot = CGRect(x: x - 6, y: body.minY + 13, width: 12, height: body.height - 24)
            ctx.setFillColor(CGColor(red: 0.15, green: 0.05, blue: 0.05, alpha: 1))
            ctx.fill(slot)

            let rockerY = isOn ? slot.minY + 1 : slot.midY
            let rocker = CGRect(x: slot.minX + 1, y: rockerY, width: slot.width - 2, height: slot.height / 2 - 1)
            ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1))
            ctx.fill(rocker)
            drawText("\(i)", at: CGPoint(x: x, y: body.maxY - 6), font: cachedSystemFont(size: 7, weight: .bold), color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.9), in: ctx)
        }
    }

    // MARK: - Semiconductors

    private static func drawBJT(rect: CGRect, isPNP: Bool, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme) {
        let cx = pitch * 1.45
        let cy = pitch * 1.35
        let r: CGFloat = 22

        ctx.setFillColor(theme.componentBodyFill)
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(telemetry?.isActive == true ? theme.accentBlue : theme.componentBodyStroke)
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))

        ctx.setStrokeColor(theme.textPrimary)
        ctx.setLineWidth(2.2)
        ctx.setLineCap(.round)
        // Base lead
        ctx.move(to: CGPoint(x: 0, y: pitch))
        ctx.addLine(to: CGPoint(x: cx - 7, y: cy))
        ctx.strokePath()
        // Base vertical bar
        ctx.setLineWidth(3.0)
        ctx.move(to: CGPoint(x: cx - 7, y: cy - 12))
        ctx.addLine(to: CGPoint(x: cx - 7, y: cy + 12))
        ctx.strokePath()
        // Collector & Emitter legs
        ctx.setLineWidth(2.2)
        ctx.move(to: CGPoint(x: cx - 7, y: cy - 6))
        ctx.addLine(to: CGPoint(x: pitch * 2, y: 0))
        ctx.move(to: CGPoint(x: cx - 7, y: cy + 6))
        ctx.addLine(to: CGPoint(x: pitch * 2, y: pitch * 3))
        ctx.strokePath()

        // Arrow indicator
        ctx.setFillColor(theme.textPrimary)
        if isPNP {
            // Arrow pointing inward on top emitter
            drawArrowHead(tip: CGPoint(x: cx - 3, y: cy - 9), from: CGPoint(x: cx + 10, y: cy - 18), size: 6.5, in: ctx)
        } else {
            // Arrow pointing outward on bottom emitter
            drawArrowHead(tip: CGPoint(x: cx + 9, y: cy + 20), from: CGPoint(x: cx - 7, y: cy + 6), size: 6.5, in: ctx)
        }
    }

    private static func drawMOSFET(isPChannel: Bool, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme) {
        let cx = pitch * 1.45
        let cy = pitch * 1.35
        let r: CGFloat = 22
        ctx.setFillColor(theme.componentBodyFill)
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(telemetry?.isActive == true ? theme.accentBlue : theme.componentBodyStroke)
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))

        ctx.setStrokeColor(theme.textPrimary)
        ctx.setLineWidth(2.2)
        // Gate lead
        ctx.move(to: CGPoint(x: 0, y: pitch))
        ctx.addLine(to: CGPoint(x: cx - 10, y: cy))
        ctx.move(to: CGPoint(x: cx - 10, y: cy - 11))
        ctx.addLine(to: CGPoint(x: cx - 10, y: cy + 11))
        // Oxide gap broken channel
        ctx.move(to: CGPoint(x: cx - 4, y: cy - 12))
        ctx.addLine(to: CGPoint(x: cx - 4, y: cy - 5))
        ctx.move(to: CGPoint(x: cx - 4, y: cy - 2))
        ctx.addLine(to: CGPoint(x: cx - 4, y: cy + 3))
        ctx.move(to: CGPoint(x: cx - 4, y: cy + 6))
        ctx.addLine(to: CGPoint(x: cx - 4, y: cy + 12))
        // Drain & Source
        ctx.move(to: CGPoint(x: cx - 4, y: cy - 9))
        ctx.addLine(to: CGPoint(x: pitch * 2, y: cy - 9))
        ctx.addLine(to: CGPoint(x: pitch * 2, y: 0))
        ctx.move(to: CGPoint(x: cx - 4, y: cy + 9))
        ctx.addLine(to: CGPoint(x: pitch * 2, y: cy + 9))
        ctx.addLine(to: CGPoint(x: pitch * 2, y: pitch * 3))
        // Body lead, tied to the source: drawn at the bottom on N-channel parts and the top on P-channel.
        ctx.move(to: CGPoint(x: cx - 4, y: cy))
        ctx.addLine(to: CGPoint(x: pitch * 2, y: cy))
        ctx.addLine(to: CGPoint(x: pitch * 2, y: isPChannel ? cy - 9 : cy + 9))
        ctx.strokePath()

        // The body arrow points into an N channel and out of a P channel.
        let tip = isPChannel ? cx + 10 : cx - 3
        let tail: CGFloat = isPChannel ? -6 : 6
        ctx.setFillColor(theme.textPrimary)
        ctx.move(to: CGPoint(x: tip, y: cy))
        ctx.addLine(to: CGPoint(x: tip + tail, y: cy - 4))
        ctx.addLine(to: CGPoint(x: tip + tail, y: cy + 4))
        ctx.closePath()
        ctx.fillPath()
    }

    private static func drawOpAmp(rect: CGRect, in ctx: CGContext, theme: CanvasTheme) {
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: 10, y: 10))
        tri.addLine(to: CGPoint(x: 10, y: rect.height - 10))
        tri.addLine(to: CGPoint(x: rect.width - 10, y: rect.midY))
        tri.closeSubpath()

        ctx.addPath(tri)
        ctx.setFillColor(theme.componentBodyFill)
        ctx.fillPath()
        ctx.addPath(tri)
        ctx.setStrokeColor(theme.componentBodyStroke)
        ctx.setLineWidth(2.0)
        ctx.strokePath()

        // Leads
        ctx.setStrokeColor(theme.pinMetal)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: 0, y: pitch)); ctx.addLine(to: CGPoint(x: 10, y: pitch))
        ctx.move(to: CGPoint(x: 0, y: pitch * 3)); ctx.addLine(to: CGPoint(x: 10, y: pitch * 3))
        ctx.move(to: CGPoint(x: rect.width - 10, y: rect.midY)); ctx.addLine(to: CGPoint(x: rect.width, y: rect.midY))
        ctx.move(to: CGPoint(x: rect.midX, y: 0)); ctx.addLine(to: CGPoint(x: rect.midX, y: rect.height * 0.28))
        ctx.move(to: CGPoint(x: rect.midX, y: rect.height)); ctx.addLine(to: CGPoint(x: rect.midX, y: rect.height * 0.72))
        ctx.strokePath()

        drawText("+", at: CGPoint(x: 20, y: pitch), font: cachedSystemFont(size: 13, weight: .bold), color: theme.textPrimary, in: ctx)
        drawText("−", at: CGPoint(x: 20, y: pitch * 3), font: cachedSystemFont(size: 13, weight: .bold), color: theme.textPrimary, in: ctx)
    }

    private static func drawTimer555(rect: CGRect, descriptor: ComponentDescriptor, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme) {
        drawDIPPackage(rect: rect, title: "NE555", subtitle: "TIMER", descriptor: descriptor, in: ctx, theme: theme)
    }

    private static func drawCustomIC(_ c: ComponentInstance, descriptor: ComponentDescriptor, in ctx: CGContext, theme: CanvasTheme) {
        let w = CGFloat(descriptor.bodySize.width) * pitch
        let h = CGFloat(descriptor.bodySize.height) * pitch
        drawDIPPackage(rect: CGRect(x: 0, y: 0, width: w, height: h), title: descriptor.displayName, subtitle: "CUSTOM IC", descriptor: descriptor, in: ctx, theme: theme)
    }

    static func drawDIPPackage(rect: CGRect, title: String, subtitle: String, descriptor: ComponentDescriptor, in ctx: CGContext, theme: CanvasTheme) {
        let body = rect.insetBy(dx: 10, dy: 4)
        // Metallic pins sticking out
        ctx.setFillColor(CGColor(red: 0.76, green: 0.79, blue: 0.84, alpha: 1))
        for pin in descriptor.pins {
            let py = CGFloat(pin.offset.y) * pitch
            if pin.offset.x == 0 {
                ctx.fill(CGRect(x: 0, y: py - 3, width: 12, height: 6))
            } else {
                ctx.fill(CGRect(x: rect.width - 12, y: py - 3, width: 12, height: 6))
            }
        }

        let path = CGPath(roundedRect: body, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(CGColor(red: 0.13, green: 0.14, blue: 0.16, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.34, green: 0.38, blue: 0.44, alpha: 1))
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        // Orientation notch at top
        ctx.addArc(center: CGPoint(x: body.midX, y: body.minY), radius: 7, startAngle: 0, endAngle: .pi, clockwise: false)
        ctx.setFillColor(CGColor(red: 0.24, green: 0.26, blue: 0.30, alpha: 1))
        ctx.fillPath()

        drawText(title, at: CGPoint(x: body.midX, y: body.midY - 6), font: cachedMonospacedFont(size: 9.5, weight: .bold), color: CGColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1), in: ctx)
        drawText(subtitle, at: CGPoint(x: body.midX, y: body.midY + 6), font: cachedSystemFont(size: 6.5, weight: .semibold), color: CGColor(red: 0.56, green: 0.62, blue: 0.72, alpha: 1), in: ctx)

        let pinFont = cachedMonospacedFont(size: 6.8, weight: .semibold)
        for pin in descriptor.pins {
            let py = CGFloat(pin.offset.y) * pitch
            if pin.offset.x == 0 {
                drawText(pin.label, at: CGPoint(x: body.minX + 13, y: py), font: pinFont, color: CGColor(red: 0.72, green: 0.78, blue: 0.86, alpha: 1), in: ctx)
            } else {
                drawText(pin.label, at: CGPoint(x: body.maxX - 14, y: py), font: pinFont, color: CGColor(red: 0.72, green: 0.78, blue: 0.86, alpha: 1), in: ctx)
            }
        }
    }

    // MARK: - Raspberry Pi 4 (40-Pin GPIO) & Raspberry Pi Pico

    private static func drawRaspberryPi4(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        animationPhase: Double,
        isSimulating: Bool
    ) {
        let w = CGFloat(descriptor.bodySize.width) * pitch + 20
        let h = CGFloat(descriptor.bodySize.height) * pitch
        let pcb = CGRect(x: 0, y: 0, width: w, height: h)
        let pcbPath = CGPath(roundedRect: pcb, cornerWidth: 10, cornerHeight: 10, transform: nil)

        // Deep Raspberry Pi PCB green with shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 10, color: CGColor(red: 0, green: 0, blue: 0, alpha: theme.isDark ? 0.5 : 0.22))
        ctx.addPath(pcbPath)
        ctx.setFillColor(CGColor(red: 0.08, green: 0.42, blue: 0.22, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.addPath(pcbPath)
        ctx.setStrokeColor(CGColor(red: 0.16, green: 0.62, blue: 0.34, alpha: 1))
        ctx.setLineWidth(1.6)
        ctx.strokePath()

        // 4 gold mounting holes
        let holeOffsets = [
            CGPoint(x: 16, y: 16),
            CGPoint(x: w - 16, y: 16),
            CGPoint(x: 16, y: h - 16),
            CGPoint(x: w - 16, y: h - 16)
        ]
        for ho in holeOffsets {
            ctx.setFillColor(CGColor(red: 0.85, green: 0.70, blue: 0.26, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: ho.x - 8, y: ho.y - 8, width: 16, height: 16))
            ctx.setFillColor(theme.canvasBackground)
            ctx.fillEllipse(in: CGRect(x: ho.x - 4.2, y: ho.y - 4.2, width: 8.4, height: 8.4))
        }

        // Silver Ethernet & Dual USB 3/2 ports on left edge
        let ports: [(CGFloat, CGFloat, String)] = [
            (pitch * 2.5, pitch * 3.2, "ETH"),
            (pitch * 6.5, pitch * 2.8, "USB3"),
            (pitch * 10.2, pitch * 2.8, "USB2")
        ]
        for (py, ph, lbl) in ports {
            let pr = CGRect(x: -5, y: py, width: 42, height: ph)
            ctx.addPath(CGPath(roundedRect: pr, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.setFillColor(CGColor(red: 0.76, green: 0.79, blue: 0.83, alpha: 1))
            ctx.fillPath()
            ctx.setStrokeColor(CGColor(red: 0.42, green: 0.46, blue: 0.50, alpha: 1))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
            drawText(lbl, at: CGPoint(x: pr.midX, y: pr.midY), font: cachedMonospacedFont(size: 8, weight: .bold), color: CGColor(red: 0.20, green: 0.22, blue: 0.26, alpha: 1), in: ctx)
        }

        // Broadcom SoC silver shield
        let soc = CGRect(x: pitch * 2.3, y: pitch * 8.2, width: 52, height: 52)
        ctx.addPath(CGPath(roundedRect: soc, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.setFillColor(CGColor(red: 0.74, green: 0.77, blue: 0.82, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.44, green: 0.48, blue: 0.52, alpha: 1))
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        drawText("BCM2711", at: CGPoint(x: soc.midX, y: soc.midY - 5), font: cachedMonospacedFont(size: 7.5, weight: .bold), color: CGColor(red: 0.20, green: 0.22, blue: 0.26, alpha: 1), in: ctx)
        drawText("ARM64", at: CGPoint(x: soc.midX, y: soc.midY + 6), font: cachedSystemFont(size: 6.5, weight: .semibold), color: CGColor(red: 0.34, green: 0.36, blue: 0.40, alpha: 1), in: ctx)

        // RAM chip
        let ram = CGRect(x: pitch * 2.5, y: pitch * 11.4, width: 42, height: 28)
        ctx.addPath(CGPath(roundedRect: ram, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(CGColor(red: 0.14, green: 0.15, blue: 0.17, alpha: 1))
        ctx.fillPath()
        drawText("4GB", at: CGPoint(x: ram.midX, y: ram.midY), font: cachedMonospacedFont(size: 7, weight: .bold), color: CGColor(red: 0.70, green: 0.74, blue: 0.80, alpha: 1), in: ctx)

        // Power LED indicator
        let powered = c.boolProperty("powered", default: true)
        ctx.setFillColor(powered ? CGColor(red: 1.0, green: 0.24, blue: 0.20, alpha: 1) : CGColor(red: 0.30, green: 0.10, blue: 0.10, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 20, y: h - 46, width: 7, height: 7))
        drawText("PWR", at: CGPoint(x: 23.5, y: h - 32), font: cachedSystemFont(size: 6, weight: .bold), color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.85), in: ctx)

        // Silkscreen branding
        drawText("Raspberry Pi 4", at: CGPoint(x: pitch * 2.6, y: pitch * 15.2), font: cachedSystemFont(size: 10.5, weight: .bold), color: CGColor(red: 0.94, green: 0.98, blue: 0.95, alpha: 0.92), in: ctx)
        drawText("40-PIN GPIO", at: CGPoint(x: pitch * 2.6, y: pitch * 16.0), font: cachedMonospacedFont(size: 7.5, weight: .semibold), color: CGColor(red: 0.78, green: 0.92, blue: 0.82, alpha: 0.85), in: ctx)

        // Black 40-pin header shroud on the right (x: 5.5..8.5, y: 0.5..20.5)
        let headerRect = CGRect(x: pitch * 5.45, y: pitch * 0.45, width: pitch * 3.1, height: pitch * 20.1)
        ctx.addPath(CGPath(roundedRect: headerRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.setFillColor(CGColor(red: 0.10, green: 0.12, blue: 0.14, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.28, green: 0.32, blue: 0.36, alpha: 1))
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        // Color-coded pin labels & live HIGH/LOW/BLINK LED dots
        let lblFont = cachedMonospacedFont(size: 6.4, weight: .bold)
        for pin in descriptor.pins {
            let px = CGFloat(pin.offset.x) * pitch
            let py = CGFloat(pin.offset.y) * pitch
            let isLeftCol = pin.offset.x == 6
            let badgeColor: CGColor
            switch pin.label {
            case "5V": badgeColor = CGColor(red: 0.95, green: 0.26, blue: 0.22, alpha: 1)
            case "3V3": badgeColor = CGColor(red: 0.98, green: 0.62, blue: 0.14, alpha: 1)
            case "GND": badgeColor = CGColor(red: 0.62, green: 0.66, blue: 0.72, alpha: 1)
            default: badgeColor = CGColor(red: 0.42, green: 0.80, blue: 1.0, alpha: 1)
            }
            let labelX = isLeftCol ? px - 27 : px + 26
            drawText(pin.label, at: CGPoint(x: labelX, y: py), font: lblFont, color: badgeColor, in: ctx)

            if pin.role == .gpio {
                let dotColor: CGColor
                if !isSimulating || !powered {
                    dotColor = CGColor(red: 0.25, green: 0.28, blue: 0.30, alpha: 1)
                } else {
                    let mode = c.stringProperty("mode_\(pin.id)", default: "LOW")
                    let pinV = telemetry?.pinVoltages[pin.id] ?? 0
                    let isLit: Bool
                    if mode == "BLINK" {
                        isLit = sin(animationPhase * 4.5) > 0 || pinV > 1.5
                    } else {
                        isLit = (mode == "HIGH") || pinV > 1.5
                    }
                    if mode == "BLINK" {
                        dotColor = isLit ? theme.accentBlue : CGColor(red: 0.18, green: 0.30, blue: 0.44, alpha: 1)
                    } else if mode == "HIGH" || isLit {
                        dotColor = theme.okGreen
                    } else if mode == "INPUT" {
                        dotColor = theme.warningAmber
                    } else {
                        dotColor = CGColor(red: 0.28, green: 0.32, blue: 0.36, alpha: 1)
                    }
                }
                let dotX = isLeftCol ? px + 9 : px - 8
                ctx.setFillColor(dotColor)
                ctx.fillEllipse(in: CGRect(x: dotX - 2.6, y: py - 2.6, width: 5.2, height: 5.2))
            }
        }
    }

    private static func drawRaspberryPiPico(
        _ c: ComponentInstance,
        descriptor: ComponentDescriptor,
        telemetry: ComponentTelemetry?,
        in ctx: CGContext,
        theme: CanvasTheme,
        animationPhase: Double,
        isSimulating: Bool
    ) {
        let w = CGFloat(descriptor.bodySize.width) * pitch
        let h = CGFloat(descriptor.bodySize.height) * pitch
        let pcb = CGRect(x: 4, y: 0, width: w - 8, height: h)
        let path = CGPath(roundedRect: pcb, cornerWidth: 6, cornerHeight: 6, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 7, color: CGColor(red: 0, green: 0, blue: 0, alpha: theme.isDark ? 0.42 : 0.18))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(red: 0.08, green: 0.48, blue: 0.24, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 0.20, green: 0.68, blue: 0.38, alpha: 1))
        ctx.setLineWidth(1.4)
        ctx.strokePath()

        // Micro-USB port at top center
        let usb = CGRect(x: pcb.midX - 15, y: -5, width: 30, height: 18)
        ctx.addPath(CGPath(roundedRect: usb, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.setFillColor(CGColor(red: 0.78, green: 0.81, blue: 0.86, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.40, green: 0.44, blue: 0.50, alpha: 1))
        ctx.setLineWidth(1.1)
        ctx.strokePath()

        // White BOOTSEL button
        let btn = CGRect(x: pcb.midX - 8, y: 26, width: 16, height: 12)
        ctx.addPath(CGPath(roundedRect: btn, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(CGColor(red: 0.94, green: 0.94, blue: 0.96, alpha: 1))
        ctx.fillPath()

        // RP2040 chip
        let chip = CGRect(x: pcb.midX - 16, y: pcb.midY - 22, width: 32, height: 32)
        ctx.addPath(CGPath(roundedRect: chip, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.setFillColor(CGColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 1))
        ctx.fillPath()
        drawText("RP2040", at: CGPoint(x: chip.midX, y: chip.midY), font: cachedMonospacedFont(size: 6.0, weight: .bold), color: CGColor(red: 0.82, green: 0.86, blue: 0.92, alpha: 1), in: ctx)

        drawText("PICO", at: CGPoint(x: pcb.midX, y: pcb.maxY - 26), font: cachedSystemFont(size: 8.5, weight: .heavy), color: CGColor(red: 0.95, green: 0.98, blue: 0.95, alpha: 0.9), in: ctx)

        // Pin labels & live GPIO indicator dots
        let pinFont = cachedMonospacedFont(size: 6.2, weight: .bold)
        let powered = c.boolProperty("powered", default: true)
        for pin in descriptor.pins {
            let py = CGFloat(pin.offset.y) * pitch
            let isLeft = pin.offset.x == 0
            drawText(pin.label, at: CGPoint(x: isLeft ? pcb.minX + 14 : pcb.maxX - 14, y: py), font: pinFont, color: CGColor(red: 0.90, green: 0.98, blue: 0.92, alpha: 0.9), in: ctx)

            if pin.role == .gpio {
                let dotColor: CGColor
                if !isSimulating || !powered {
                    dotColor = CGColor(red: 0.25, green: 0.28, blue: 0.30, alpha: 1)
                } else {
                    let mode = c.stringProperty("mode_\(pin.id)", default: "LOW")
                    let pinV = telemetry?.pinVoltages[pin.id] ?? 0
                    let isLit = (mode == "BLINK") ? (sin(animationPhase * 4.5) > 0 || pinV > 1.5) : (mode == "HIGH" || pinV > 1.5)
                    dotColor = isLit ? theme.electricCyan : CGColor(red: 0.20, green: 0.28, blue: 0.30, alpha: 1)
                }
                ctx.setFillColor(dotColor)
                ctx.fillEllipse(in: CGRect(x: (isLeft ? pcb.minX + 4 : pcb.maxX - 8), y: py - 2, width: 4, height: 4))
            }
        }
    }

    // MARK: - Outputs & Instruments

    private static func drawBuzzer(rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme, animationPhase: Double, isSimulating: Bool) {
        let cy = pitch
        let cx = rect.midX
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: cx - 22, bodyEnd: cx + 22, in: ctx, theme: theme)

        let active = isSimulating && (telemetry?.isActive == true)
        if active {
            for k in 0..<2 {
                let wave = ((animationPhase * 2.4 + Double(k) * 0.5).truncatingRemainder(dividingBy: 1.0))
                let r = 24 + CGFloat(wave) * 18
                ctx.setStrokeColor(theme.electricCyan.copy(alpha: CGFloat(1.0 - wave) * 0.75) ?? theme.electricCyan)
                ctx.setLineWidth(2.0)
                ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            }
        }

        let r: CGFloat = 22
        ctx.setFillColor(CGColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(active ? theme.electricCyan : CGColor(red: 0.42, green: 0.46, blue: 0.52, alpha: 1))
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))

        // Sound hole
        ctx.setFillColor(CGColor(red: 0.80, green: 0.82, blue: 0.86, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: cx - 6, y: cy - 6, width: 12, height: 12))
    }

    private static func drawDCMotor(rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme, animationPhase: Double, isSimulating: Bool) {
        let cy = pitch
        let cx = rect.midX
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: cx - 26, bodyEnd: cx + 26, in: ctx, theme: theme)

        let r: CGFloat = 25
        ctx.setFillColor(CGColor(red: 0.72, green: 0.76, blue: 0.82, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(CGColor(red: 0.36, green: 0.40, blue: 0.46, alpha: 1))
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))

        // Rotating rotor blades driven by motorRPM (static when not simulating)
        let rpm = isSimulating ? (telemetry?.motorRPM ?? 0) : 0
        let angle = isSimulating ? (rpm * 0.015 * animationPhase) : 0
        ctx.saveGState()
        ctx.translateBy(x: cx, y: cy)
        ctx.rotate(by: CGFloat(angle))
        ctx.setStrokeColor(abs(rpm) > 1 ? theme.accentBlue : CGColor(red: 0.25, green: 0.28, blue: 0.34, alpha: 1))
        ctx.setLineWidth(4.0)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: -16, y: 0)); ctx.addLine(to: CGPoint(x: 16, y: 0))
        ctx.move(to: CGPoint(x: 0, y: -16)); ctx.addLine(to: CGPoint(x: 0, y: 16))
        ctx.strokePath()
        ctx.restoreGState()

        ctx.setFillColor(CGColor(red: 0.22, green: 0.25, blue: 0.30, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: cx - 6, y: cy - 6, width: 12, height: 12))
    }

    private static func drawMeter(rect: CGRect, label: String, valueText: String, accent: CGColor, in ctx: CGContext, theme: CanvasTheme) {
        let cy = pitch
        drawLeadsHorizontal(y: cy, from: 0, to: rect.width, bodyStart: 6, bodyEnd: rect.width - 6, in: ctx, theme: theme)
        let body = CGRect(x: 6, y: 4, width: rect.width - 12, height: rect.height - 8)
        let path = CGPath(roundedRect: body, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(theme.isDark ? CGColor(red: 0.14, green: 0.17, blue: 0.22, alpha: 1) : CGColor(red: 0.20, green: 0.24, blue: 0.30, alpha: 1))
        ctx.fillPath()
        ctx.setStrokeColor(accent.copy(alpha: 0.85) ?? accent)
        ctx.setLineWidth(1.6)
        ctx.strokePath()

        let lcd = CGRect(x: body.minX + 5, y: body.minY + 12, width: body.width - 10, height: 28)
        ctx.addPath(CGPath(roundedRect: lcd, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.setFillColor(theme.lcdBackground)
        ctx.fillPath()

        drawText(valueText, at: CGPoint(x: lcd.midX, y: lcd.midY), font: cachedMonospacedDigitFont(size: 10.5, weight: .bold), color: accent, in: ctx)
        drawText(label, at: CGPoint(x: body.midX, y: body.maxY - 12), font: cachedSystemFont(size: 6.2, weight: .heavy), color: CGColor(red: 0.78, green: 0.84, blue: 0.92, alpha: 1), in: ctx)
    }

    private static func drawScopeProbe(_ c: ComponentInstance, rect: CGRect, telemetry: ComponentTelemetry?, in ctx: CGContext, theme: CanvasTheme) {
        let traceColor: CGColor
        switch c.stringProperty("channelColor", default: "Blue").lowercased() {
        case "green": traceColor = theme.okGreen
        case "yellow": traceColor = CGColor(red: 0.98, green: 0.80, blue: 0.16, alpha: 1)
        case "red": traceColor = theme.dangerRed
        case "cyan": traceColor = theme.electricCyan
        default: traceColor = theme.accentBlue
        }

        // Probe tip to pin (0, 1)
        ctx.setStrokeColor(theme.pinMetal)
        ctx.setLineWidth(2.6)
        ctx.move(to: CGPoint(x: 0, y: pitch))
        ctx.addLine(to: CGPoint(x: 16, y: pitch))
        ctx.strokePath()

        // Pill body
        let body = CGRect(x: 14, y: pitch - 14, width: rect.width - 14, height: 28)
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(traceColor)
        ctx.fillPath()
        drawText("CH", at: CGPoint(x: body.midX, y: body.midY), font: cachedSystemFont(size: 9.5, weight: .heavy), color: CGColor(red: 1, green: 1, blue: 1, alpha: 1), in: ctx)
    }

    // MARK: - Helpers

    private static func drawArrowHead(tip: CGPoint, from tail: CGPoint, size: CGFloat, in ctx: CGContext) {
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        let left = CGPoint(x: tip.x - size * cos(angle - 0.5), y: tip.y - size * sin(angle - 0.5))
        let right = CGPoint(x: tip.x - size * cos(angle + 0.5), y: tip.y - size * sin(angle + 0.5))
        ctx.move(to: tip)
        ctx.addLine(to: left)
        ctx.addLine(to: right)
        ctx.closePath()
        ctx.fillPath()
    }

    /// Every font that has been used to draw text, kept alive for the life of the process.
    /// On macOS 27.4, letting these be deallocated and re-created between frames makes CoreText
    /// throw `NSInvalidArgumentException` (nil in `TAttributes::ApplyFont`), killing the app.
    private nonisolated(unsafe) static var retainedFonts: [String: NSFont] = [:]
    private static let retainedFontsLock = NSLock()

    static func cachedSystemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = "sys|\(size)|\(weight.rawValue)"
        retainedFontsLock.lock()
        defer { retainedFontsLock.unlock() }
        if let existing = retainedFonts[key] { return existing }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        retainedFonts[key] = font
        return font
    }

    static func cachedMonospacedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = "mono|\(size)|\(weight.rawValue)"
        retainedFontsLock.lock()
        defer { retainedFontsLock.unlock() }
        if let existing = retainedFonts[key] { return existing }
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        retainedFonts[key] = font
        return font
    }

    static func cachedMonospacedDigitFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = "mdig|\(size)|\(weight.rawValue)"
        retainedFontsLock.lock()
        defer { retainedFontsLock.unlock() }
        if let existing = retainedFonts[key] { return existing }
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        retainedFonts[key] = font
        return font
    }

    static func retained(_ font: NSFont) -> NSFont {
        retainedFontsLock.lock()
        defer { retainedFontsLock.unlock() }
        let key = "\(font.fontName)|\(font.pointSize)"
        if let existing = retainedFonts[key] { return existing }
        retainedFonts[key] = font
        return font
    }

    public static func drawText(
        _ text: String,
        at center: CGPoint,
        font: NSFont,
        color: CGColor,
        in ctx: CGContext
    ) {
#if os(macOS)
        let textColor = NSColor(cgColor: color) ?? .labelColor
#else
        let textColor = UIColor(cgColor: color)
#endif
        let attrs: [NSAttributedString.Key: Any] = [
            .font: retained(font),
            .foregroundColor: textColor
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let drawRect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width + 2, height: size.height + 1)

        ctx.saveGState()
        defer { ctx.restoreGState() }
        if textMirror.horizontal || textMirror.vertical {
            ctx.translateBy(x: center.x, y: center.y)
            ctx.scaleBy(x: textMirror.horizontal ? -1 : 1, y: textMirror.vertical ? -1 : 1)
            ctx.translateBy(x: -center.x, y: -center.y)
        }

#if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        let gfx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.current = gfx
        (text as NSString).draw(in: drawRect, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
#else
        UIGraphicsPushContext(ctx)
        (text as NSString).draw(in: drawRect, withAttributes: attrs)
        UIGraphicsPopContext()
#endif
    }

    private static func formatVoltage(_ v: Double) -> String {
        if abs(v) < 0.0005 { return "0.00 V" }
        if abs(v) < 1.0 { return String(format: "%.0f mV", v * 1000.0) }
        return String(format: "%.2f V", v)
    }

    // MARK: - Hovered Wiring Node Ring

    public static func drawHoveredNodeRing(
        at point: CGPoint,
        isPin: Bool,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        let glowR: CGFloat = isPin ? 11.5 : 10.5
        ctx.setFillColor(theme.accentBlue.copy(alpha: 0.20) ?? theme.accentBlue)
        ctx.fillEllipse(in: CGRect(x: point.x - glowR, y: point.y - glowR, width: glowR * 2, height: glowR * 2))

        let ringR: CGFloat = isPin ? 8.2 : 7.2
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 7, color: theme.accentBlue.copy(alpha: 0.85) ?? theme.accentBlue)
        ctx.setStrokeColor(theme.accentBlue)
        ctx.setLineWidth(2.1)
        ctx.strokeEllipse(in: CGRect(x: point.x - ringR, y: point.y - ringR, width: ringR * 2, height: ringR * 2))
        ctx.restoreGState()

        let innerR: CGFloat = 2.1
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
        ctx.fillEllipse(in: CGRect(x: point.x - innerR, y: point.y - innerR, width: innerR * 2, height: innerR * 2))
        ctx.restoreGState()
    }

    // MARK: - Multimeter Probe Rendering

    public static func drawProbeTargetRing(
        at point: CGPoint,
        isRed: Bool,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        let primary = isRed
            ? CGColor(red: 1.0, green: 0.231, blue: 0.188, alpha: 1.0) // #FF3B30
            : CGColor(red: 0.173, green: 0.173, blue: 0.180, alpha: 1.0) // #2C2C2E
        let haloColor = isRed
            ? primary.copy(alpha: 0.26) ?? primary
            : (theme.isDark ? CGColor(red: 0.82, green: 0.84, blue: 0.88, alpha: 0.30) : primary.copy(alpha: 0.20) ?? primary)
        let ringColor = isRed
            ? primary
            : (theme.isDark ? CGColor(red: 0.85, green: 0.87, blue: 0.91, alpha: 0.95) : primary)

        ctx.saveGState()

        // Outer translucent halo
        let glowR: CGFloat = 13.0
        ctx.setFillColor(haloColor)
        ctx.fillEllipse(in: CGRect(x: point.x - glowR, y: point.y - glowR, width: glowR * 2, height: glowR * 2))

        // Crisp target ring
        let ringR: CGFloat = 9.0
        if !isRed && theme.isDark {
            ctx.setStrokeColor(primary)
            ctx.setLineWidth(4.2)
            ctx.strokeEllipse(in: CGRect(x: point.x - ringR, y: point.y - ringR, width: ringR * 2, height: ringR * 2))
        }
        ctx.setStrokeColor(ringColor)
        ctx.setLineWidth(2.2)
        ctx.strokeEllipse(in: CGRect(x: point.x - ringR, y: point.y - ringR, width: ringR * 2, height: ringR * 2))

        // Precision crosshair ticks
        let tickIn: CGFloat = 10.5
        let tickOut: CGFloat = 14.5
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: point.x - tickOut, y: point.y)); ctx.addLine(to: CGPoint(x: point.x - tickIn, y: point.y))
        ctx.move(to: CGPoint(x: point.x + tickIn, y: point.y)); ctx.addLine(to: CGPoint(x: point.x + tickOut, y: point.y))
        ctx.move(to: CGPoint(x: point.x, y: point.y - tickOut)); ctx.addLine(to: CGPoint(x: point.x, y: point.y - tickIn))
        ctx.move(to: CGPoint(x: point.x, y: point.y + tickIn)); ctx.addLine(to: CGPoint(x: point.x, y: point.y + tickOut))
        ctx.strokePath()

        // Center contact dot
        let dotR: CGFloat = 2.4
        ctx.setFillColor(ringColor)
        ctx.fillEllipse(in: CGRect(x: point.x - dotR, y: point.y - dotR, width: dotR * 2, height: dotR * 2))

        // Small polarity badge (+ / −) near top-right of ring
        let badgeCenter = CGPoint(x: point.x + 12.0, y: point.y - 12.0)
        let badgeR: CGFloat = 6.5
        ctx.setFillColor(primary)
        ctx.fillEllipse(in: CGRect(x: badgeCenter.x - badgeR, y: badgeCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2))
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.90))
        ctx.setLineWidth(1.1)
        ctx.strokeEllipse(in: CGRect(x: badgeCenter.x - badgeR, y: badgeCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2))
        drawText(
            isRed ? "+" : "−",
            at: badgeCenter,
            font: cachedSystemFont(size: 10.0, weight: .heavy),
            color: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            in: ctx
        )

        ctx.restoreGState()
    }

    /// Draws an authentic physical multimeter probe needle + color-coded insulated handle
    /// whose needle tip touches `point` accurately.
    public static func drawMultimeterProbe(
        at point: CGPoint,
        isRed: Bool,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        let bodyBase = isRed
            ? CGColor(red: 1.0, green: 0.231, blue: 0.188, alpha: 1.0) // #FF3B30
            : CGColor(red: 0.173, green: 0.173, blue: 0.180, alpha: 1.0) // #2C2C2E
        let bodyDark = isRed
            ? CGColor(red: 0.72, green: 0.11, blue: 0.09, alpha: 1.0)
            : CGColor(red: 0.09, green: 0.09, blue: 0.10, alpha: 1.0)
        let bodyHighlight = isRed
            ? CGColor(red: 1.0, green: 0.56, blue: 0.52, alpha: 0.55)
            : CGColor(red: 0.56, green: 0.58, blue: 0.64, alpha: 0.38)
        let rimStroke = isRed
            ? CGColor(red: 0.58, green: 0.08, blue: 0.07, alpha: 0.90)
            : (theme.isDark
                ? CGColor(red: 0.68, green: 0.71, blue: 0.77, alpha: 0.85)
                : CGColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 0.90))

        // Fan Red (+) up-right and Black (−) up-left so probes on adjacent pins never collide
        let angle: CGFloat = isRed ? (-54.0 * .pi / 180.0) : (-126.0 * .pi / 180.0)
        let badgeLocalX: CGFloat = 35.0
        let badgeWorld = CGPoint(
            x: point.x + cos(angle) * badgeLocalX,
            y: point.y + sin(angle) * badgeLocalX
        )

        ctx.saveGState()

        // Contact ring anchored right on the electrical point
        let contactR: CGFloat = 5.2
        ctx.setFillColor(bodyBase.copy(alpha: 0.25) ?? bodyBase)
        ctx.fillEllipse(in: CGRect(x: point.x - contactR, y: point.y - contactR, width: contactR * 2, height: contactR * 2))
        ctx.setStrokeColor(isRed ? bodyBase : (theme.isDark ? CGColor(red: 0.88, green: 0.90, blue: 0.94, alpha: 0.95) : bodyBase))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: point.x - 3.6, y: point.y - 3.6, width: 7.2, height: 7.2))

        // Transform so +X runs along the probe shaft away from the tip at (0, 0)
        ctx.saveGState()
        ctx.translateBy(x: point.x, y: point.y)
        ctx.rotate(by: angle)
        ctx.setShadow(
            offset: CGSize(width: 0, height: 2),
            blur: 5,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: theme.isDark ? 0.50 : 0.28)
        )

        // 1. Stainless-steel needle shaft (0 -> 16 pt)
        let needle = CGMutablePath()
        needle.move(to: .zero)
        needle.addLine(to: CGPoint(x: 16.5, y: -1.7))
        needle.addLine(to: CGPoint(x: 16.5, y: 1.7))
        needle.closeSubpath()
        ctx.addPath(needle)
        ctx.setFillColor(CGColor(red: 0.84, green: 0.87, blue: 0.91, alpha: 1.0))
        ctx.fillPath()
        ctx.addPath(needle)
        ctx.setStrokeColor(CGColor(red: 0.36, green: 0.40, blue: 0.46, alpha: 0.90))
        ctx.setLineWidth(0.7)
        ctx.strokePath()

        // Specular line along needle
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        ctx.setLineWidth(0.75)
        ctx.move(to: CGPoint(x: 2.0, y: -0.35))
        ctx.addLine(to: CGPoint(x: 15.5, y: -0.8))
        ctx.strokePath()

        // 2. Insulator nose cone & flared finger guard (16 -> 22.5 pt)
        let guardPath = CGMutablePath()
        guardPath.move(to: CGPoint(x: 15.8, y: -3.2))
        guardPath.addLine(to: CGPoint(x: 19.6, y: -4.2))
        guardPath.addLine(to: CGPoint(x: 20.4, y: -7.8))
        guardPath.addLine(to: CGPoint(x: 23.0, y: -7.8))
        guardPath.addLine(to: CGPoint(x: 23.8, y: -5.4))
        guardPath.addLine(to: CGPoint(x: 23.8, y: 5.4))
        guardPath.addLine(to: CGPoint(x: 23.0, y: 7.8))
        guardPath.addLine(to: CGPoint(x: 20.4, y: 7.8))
        guardPath.addLine(to: CGPoint(x: 19.6, y: 4.2))
        guardPath.addLine(to: CGPoint(x: 15.8, y: 3.2))
        guardPath.closeSubpath()
        ctx.addPath(guardPath)
        ctx.setFillColor(bodyDark)
        ctx.fillPath()
        ctx.addPath(guardPath)
        ctx.setStrokeColor(rimStroke)
        ctx.setLineWidth(0.9)
        ctx.strokePath()

        // 3. Insulated ergonomic handle barrel (23 -> 52 pt)
        let handleRect = CGRect(x: 22.8, y: -6.2, width: 28.5, height: 12.4)
        let handlePath = CGPath(roundedRect: handleRect, cornerWidth: 3.2, cornerHeight: 3.2, transform: nil)
        ctx.addPath(handlePath)
        ctx.setFillColor(bodyBase)
        ctx.fillPath()

        // Subtle cylindrical shading & top specular highlight
        let shadeRect = CGRect(x: 23.5, y: 1.8, width: 27.0, height: 3.8)
        ctx.addPath(CGPath(roundedRect: shadeRect, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil))
        ctx.setFillColor(bodyDark.copy(alpha: 0.45) ?? bodyDark)
        ctx.fillPath()

        let hiRect = CGRect(x: 24.0, y: -4.8, width: 26.0, height: 2.3)
        ctx.addPath(CGPath(roundedRect: hiRect, cornerWidth: 1.1, cornerHeight: 1.1, transform: nil))
        ctx.setFillColor(bodyHighlight)
        ctx.fillPath()

        // Tactile grip ribs near finger guard & tail
        ctx.setStrokeColor(bodyDark.copy(alpha: 0.65) ?? bodyDark)
        ctx.setLineWidth(1.0)
        for rx: CGFloat in [26.0, 28.4, 44.6, 47.0] {
            ctx.move(to: CGPoint(x: rx, y: -5.6))
            ctx.addLine(to: CGPoint(x: rx, y: 5.6))
        }
        ctx.strokePath()

        // Crisp barrel outline
        ctx.addPath(handlePath)
        ctx.setStrokeColor(rimStroke)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        // 4. Tail strain-relief boot (51 -> 58 pt)
        let bootPath = CGMutablePath()
        bootPath.move(to: CGPoint(x: 50.8, y: -4.2))
        bootPath.addLine(to: CGPoint(x: 57.5, y: -2.4))
        bootPath.addLine(to: CGPoint(x: 57.5, y: 2.4))
        bootPath.addLine(to: CGPoint(x: 50.8, y: 4.2))
        bootPath.closeSubpath()
        ctx.addPath(bootPath)
        ctx.setFillColor(bodyDark)
        ctx.fillPath()
        ctx.addPath(bootPath)
        ctx.setStrokeColor(rimStroke)
        ctx.setLineWidth(0.8)
        ctx.strokePath()

        // Short trailing insulated lead stub
        ctx.setStrokeColor(bodyBase)
        ctx.setLineWidth(2.1)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 57.5, y: 0))
        ctx.addCurve(
            to: CGPoint(x: 68.0, y: isRed ? 5.5 : -5.5),
            control1: CGPoint(x: 61.5, y: 0),
            control2: CGPoint(x: 64.5, y: isRed ? 4.5 : -4.5)
        )
        ctx.strokePath()

        ctx.restoreGState()

        // 5. Upright high-contrast polarity emblem (+ / −) on handle center
        let emblemR: CGFloat = 5.6
        ctx.setFillColor(bodyDark.copy(alpha: 0.85) ?? bodyDark)
        ctx.fillEllipse(in: CGRect(x: badgeWorld.x - emblemR, y: badgeWorld.y - emblemR, width: emblemR * 2, height: emblemR * 2))
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.88))
        ctx.setLineWidth(0.9)
        ctx.strokeEllipse(in: CGRect(x: badgeWorld.x - emblemR, y: badgeWorld.y - emblemR, width: emblemR * 2, height: emblemR * 2))
        drawText(
            isRed ? "+" : "−",
            at: badgeWorld,
            font: cachedSystemFont(size: 10.5, weight: .heavy),
            color: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            in: ctx
        )

        ctx.restoreGState()
    }

    // MARK: - Wire Rendering

    public static func drawWire(
        points: [CGPoint],
        style: WireRoutingStyle,
        baseColor: CGColor,
        voltageColor: CGColor? = nil,
        current: Double = 0,
        showCurrentFlow: Bool = true,
        isSelected: Bool = false,
        isHovered: Bool = false,
        isNetHighlighted: Bool = false,
        isPreview: Bool = false,
        animationPhase: Double = 0,
        wireThickness: CGFloat = 2.6,
        currentDotSpeed: Double = 1.0,
        isSimulating: Bool = true,
        renderStyle: ComponentRenderStyle = .physical,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        guard points.count >= 2 else { return }

        let baseW = max(0.8, min(10.0, wireThickness))
        ctx.saveGState()
        let path = makeWirePath(points: points, style: style)
        let strokeColor = (isSimulating ? voltageColor : nil) ?? baseColor

        if isSelected || isHovered || isNetHighlighted {
            ctx.addPath(path)
            let haloAlpha: CGFloat = isSelected ? 0.45 : (isHovered ? 0.30 : 0.24)
            let haloWidth: CGFloat = baseW + (isSelected ? 5.6 : 3.8)
            ctx.setStrokeColor(theme.accentBlue.copy(alpha: haloAlpha) ?? theme.accentBlue)
            ctx.setLineWidth(haloWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }

        // Subtle shadow beneath jumper wires for depth (physical mode only)
        if renderStyle == .physical && style == .jumperCurved && !isPreview {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: 2.5)
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: theme.isDark ? 0.35 : 0.14))
            ctx.setLineWidth(baseW + 0.8)
            ctx.setLineCap(.round)
            ctx.strokePath()
            ctx.restoreGState()
        }

        ctx.addPath(path)
        ctx.setStrokeColor(isPreview ? (strokeColor.copy(alpha: 0.78) ?? strokeColor) : strokeColor)
        ctx.setLineWidth(isSelected ? baseW + 0.8 : baseW)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if isPreview {
            ctx.setLineDash(phase: 0, lengths: [6, 5])
        }
        ctx.strokePath()

        // Animated current flow dots scaled by current magnitude & user speed (ONLY while simulating)
        if isSimulating && showCurrentFlow && !isPreview && abs(current) > 1e-6 && currentDotSpeed > 0.01 {
            let dir: Double = current >= 0 ? 1.0 : -1.0
            let speed = min(4.5, max(0.35, log10(1.0 + abs(current) * 1000.0) * 1.4)) * currentDotSpeed
            let spacing: CGFloat = 28.0
            let samples = samplePointsAlongWire(points: points, style: style, spacing: spacing, phase: animationPhase * speed * dir)
            ctx.setLineDash(phase: 0, lengths: [])
            for sp in samples {
                ctx.setFillColor(theme.electricCyan.copy(alpha: 0.38) ?? theme.electricCyan)
                ctx.fillEllipse(in: CGRect(x: sp.point.x - 5.2, y: sp.point.y - 5.2, width: 10.4, height: 10.4))
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
                ctx.fillEllipse(in: CGRect(x: sp.point.x - 2.3, y: sp.point.y - 2.3, width: 4.6, height: 4.6))
            }
        }

        ctx.restoreGState()
    }

    public static func makeWirePath(points: [CGPoint], style: WireRoutingStyle) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)

        if style == .jumperCurved && points.count == 2 {
            let a = points[0]
            let b = points[1]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let dist = hypot(dx, dy)
            let lift = min(56.0, max(16.0, dist * 0.24))
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - lift)
            path.addQuadCurve(to: b, control: mid)
            return path
        }

        if style == .orthogonal && points.count > 2 {
            let cornerR: CGFloat = 5.0
            for i in 1..<(points.count - 1) {
                path.addArc(tangent1End: points[i], tangent2End: points[i + 1], radius: cornerR)
            }
            path.addLine(to: points.last!)
            return path
        }

        for p in points.dropFirst() {
            path.addLine(to: p)
        }
        return path
    }

    private struct SamplePoint {
        let point: CGPoint
    }

    private static func samplePointsAlongWire(points: [CGPoint], style: WireRoutingStyle, spacing: CGFloat, phase: Double) -> [SamplePoint] {
        var polyline: [CGPoint] = []
        if style == .jumperCurved && points.count == 2 {
            let a = points[0]
            let b = points[1]
            let dist = hypot(b.x - a.x, b.y - a.y)
            let lift = min(56.0, max(16.0, dist * 0.24))
            let ctrl = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - lift)
            let steps = 20
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let mt = 1 - t
                polyline.append(CGPoint(
                    x: mt * mt * a.x + 2 * mt * t * ctrl.x + t * t * b.x,
                    y: mt * mt * a.y + 2 * mt * t * ctrl.y + t * t * b.y
                ))
            }
        } else {
            polyline = points
        }

        var lengths: [CGFloat] = [0]
        var total: CGFloat = 0
        for i in 1..<polyline.count {
            total += hypot(polyline[i].x - polyline[i - 1].x, polyline[i].y - polyline[i - 1].y)
            lengths.append(total)
        }
        guard total > 10 else { return [] }

        let offset = CGFloat((phase * Double(spacing)).truncatingRemainder(dividingBy: Double(spacing)))
        var d = offset >= 0 ? offset : offset + spacing
        var out: [SamplePoint] = []
        var segIdx = 0
        while d < total {
            while segIdx + 1 < lengths.count && lengths[segIdx + 1] < d {
                segIdx += 1
            }
            if segIdx + 1 < polyline.count {
                let segLen = max(0.001, lengths[segIdx + 1] - lengths[segIdx])
                let t = (d - lengths[segIdx]) / segLen
                let a = polyline[segIdx]
                let b = polyline[segIdx + 1]
                out.append(SamplePoint(point: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)))
            }
            d += spacing
        }
        return out
    }

    // MARK: - Wire Endpoint Handles

    /// Ring-and-dot grab handle on the ends of a selected wire.
    public static func drawWireEndpointHandle(
        at center: CGPoint,
        isActive: Bool,
        scale: CGFloat,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        let r = (isActive ? 7.0 : 6.0) * scale
        let dotR = 2.2 * scale
        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: scale), blur: 3.5 * scale, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28))
        ctx.setFillColor(isActive ? theme.accentBlue : white)
        ctx.fillEllipse(in: rect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(isActive ? white : theme.accentBlue)
        ctx.setLineWidth(2.0 * scale)
        ctx.strokeEllipse(in: rect)
        ctx.setFillColor(isActive ? white : theme.accentBlue)
        ctx.fillEllipse(in: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))
        ctx.restoreGState()
    }

    // MARK: - Solder Junction Dots

    /// Draws crisp solder junction dots at every `GridPoint` where 3 or more wire endpoints meet.
    public static func drawSolderJunctionDots(
        for document: CircuitDocument,
        nodeVoltages: [GridPoint: Double] = [:],
        showVoltageColors: Bool = false,
        wireThickness: CGFloat = 2.6,
        isSimulating: Bool = false,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        var counts: [GridPoint: Int] = [:]
        var colorVotes: [GridPoint: [WireColor: Int]] = [:]

        for wire in document.wires {
            let endpoints = [wire.start, wire.end]
            for ep in endpoints {
                guard let gp = document.worldPosition(for: ep) else { continue }
                counts[gp, default: 0] += 1
                colorVotes[gp, default: [:]][wire.color, default: 0] += 1
            }
        }

        let radius = max(4.2, min(9.0, wireThickness * 1.48))
        for (gp, count) in counts where count >= 3 {
            let fillColor: CGColor
            if isSimulating && showVoltageColors, let v = nodeVoltages[gp] {
                fillColor = theme.voltageColor(for: v)
            } else if let dominant = colorVotes[gp]?.max(by: { $0.value < $1.value })?.key {
                fillColor = theme.color(for: dominant)
            } else {
                fillColor = theme.textPrimary
            }
            drawSolderJunctionDot(
                at: gp.toCanvasPoint(),
                color: fillColor,
                radius: radius,
                theme: theme,
                in: ctx
            )
        }
    }

    /// Draws a single crisp solder junction dot with a subtle separating ring.
    public static func drawSolderJunctionDot(
        at center: CGPoint,
        color: CGColor,
        radius: CGFloat = 4.4,
        theme: CanvasTheme,
        in ctx: CGContext
    ) {
        let dotRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        ctx.saveGState()
        ctx.setFillColor(color)
        ctx.fillEllipse(in: dotRect)
        ctx.setStrokeColor(theme.canvasBackground.copy(alpha: 0.92) ?? theme.canvasBackground)
        ctx.setLineWidth(1.1)
        ctx.strokeEllipse(in: dotRect)
        ctx.restoreGState()
    }
}
