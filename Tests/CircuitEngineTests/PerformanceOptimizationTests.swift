import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import CircuitCanvas
import CircuitCore
@testable import CircuitEngine

struct PerformanceOptimizationTests {
    @Test @MainActor
    func benchmarkBreadboardRendering() throws {
        ComponentRenderer.clearBreadboardCache()
        let bb = BreadboardInstance(kind: .full830, label: "BB1", position: GridPoint(x: 2, y: 2))
        let theme = CanvasTheme(isDark: true, themePreset: .xcodeBlue)
        let width = 1600
        let height = 600
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to create bitmap CGContext")
            return
        }
        // Flipped Retina-like scale
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 2.0, y: -2.0)

        let frames = 60
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<frames {
            ComponentRenderer.drawBreadboard(
                bb,
                in: ctx,
                theme: theme,
                isSelected: false,
                renderStyle: .physical
            )
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        print(String(format: "[BENCH] Breadboard 830-hole render (%d frames @ 2x): %.2f ms (%.3f ms/frame)", frames, elapsedMs, elapsedMs / Double(frames)))
        #expect(ComponentRenderer.breadboardCacheCount == 1)
    }

    @Test @MainActor
    func breadboardCacheIsBoundedAndEvictsLRU() throws {
        ComponentRenderer.clearBreadboardCache()
        let theme = CanvasTheme(isDark: false, themePreset: .xcodeBlue)
        guard let ctx = CGContext(
            data: nil,
            width: 800,
            height: 400,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to create bitmap CGContext")
            return
        }
        ctx.translateBy(x: 0, y: 400)
        ctx.scaleBy(x: 1.0, y: -1.0)

        // Render 22 distinct custom column counts; LRU must stay bounded at 16.
        for cols in 10..<32 {
            let bb = BreadboardInstance(
                kind: .custom,
                label: "BB\(cols)",
                position: .zero,
                customColumns: cols
            )
            ComponentRenderer.drawBreadboard(bb, in: ctx, theme: theme, isSelected: false)
        }
        #expect(ComponentRenderer.breadboardCacheCount == 16)
    }

    @Test @MainActor
    func benchmarkGridRendering() throws {
        let view = CircuitCanvasNSView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        view.document = CircuitDocument()
        let styles: [CanvasGridStyle] = [.blueprintLines, .dots, .crosshairs]
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1440,
            pixelsHigh: 900,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            Issue.record("Failed to create NSBitmapImageRep")
            return
        }

        let framesPerStyle = 20
        for style in styles {
            view.displayOptions.gridStyle = style
            view.displayOptions.showGrid = true
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<framesPerStyle {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsCtx
                view.draw(view.bounds)
                NSGraphicsContext.restoreGraphicsState()
            }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            print(String(format: "[BENCH] Grid %@ (%d frames 1440x900): %.2f ms (%.3f ms/frame)", style.rawValue, framesPerStyle, elapsedMs, elapsedMs / Double(framesPerStyle)))
        }
    }

    @Test
    func flatLinearSolverAccuracyAndBufferReuse() throws {
        let n = 4
        var a: [Double] = [
            4, -1, 0, 0,
            -1, 4, -1, 0,
            0, -1, 4, -1,
            0, 0, -1, 3
        ]
        var b: [Double] = [15, 10, 10, 10]
        var x = [Double](repeating: 0, count: n)
        var singular: [Int] = []

        LinearSolver.solve(&a, &b, size: n, into: &x, singular: &singular)
        #expect(singular.isEmpty)
        #expect(abs(x[0] - 5.0) < 1e-12)
        #expect(abs(x[1] - 5.0) < 1e-12)
        #expect(abs(x[2] - 5.0) < 1e-12)
        #expect(abs(x[3] - 5.0) < 1e-12)

        // Reuse the same buffers on a singular matrix
        a = [
            1, 2, 0, 0,
            2, 4, 0, 0,
            0, 0, 3, 0,
            0, 0, 0, 5
        ]
        b = [3, 6, 9, 10]
        LinearSolver.solve(&a, &b, size: n, into: &x, singular: &singular)
        #expect(singular == [1])
        #expect(abs(x[2] - 3.0) < 1e-12)
        #expect(abs(x[3] - 2.0) < 1e-12)
    }

    @Test
    func benchmarkTransientSimulation() throws {
        let documents = ExpansionTemplates.all.map { $0.build() }
        let frames = 120
        let start = CFAbsoluteTimeGetCurrent()
        for doc in documents {
            let sim = CircuitSimulator()
            for _ in 0..<frames {
                let snap = sim.step(document: doc, dt: 1.0 / 60.0)
                #expect(snap.isConverged)
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        print(String(format: "[BENCH] Transient simulation (%d templates x %d frames): %.2f ms", documents.count, frames, elapsedMs))
        #expect(elapsedMs >= 0)
    }
}
