import AppKit
import CircuitCanvas
import CircuitCore
import SwiftUI

/// A small circuit drawn by the canvas itself, with whatever the setting changes outlined.
///
/// The outline comes from drawing the circuit a second time with the setting the other way and
/// comparing the two, so it always marks exactly what differs.
struct CanvasSettingPreview: NSViewRepresentable {
    private let scene: CanvasPreviewScene
    private let options: CanvasDisplayOptions
    private let alternative: CanvasDisplayOptions?
    private let isOn: Bool

    /// - Parameters:
    ///   - options: what the canvas draws with now.
    ///   - toggled: turns those into the options to compare against; `nil` outlines nothing.
    ///   - isOn: an outline is solid for something shown, dashed for where it would be.
    init(
        scene: CanvasPreviewScene, options: CanvasDisplayOptions, isOn: Bool = true,
        toggled: ((inout CanvasDisplayOptions) -> Void)? = nil
    ) {
        self.scene = scene
        self.options = options
        self.isOn = isOn
        alternative = toggled.map { change in
            var copy = options
            change(&copy)
            return copy
        }
    }

    func makeNSView(context: Context) -> CanvasSettingPreviewView { CanvasSettingPreviewView() }

    func updateNSView(_ view: CanvasSettingPreviewView, context: Context) {
        view.show(scene: scene, options: options, alternative: alternative, isOn: isOn)
    }
}

/// Two tracks as close as the clearance allows, and a via, drawn as the board draws them.
struct PCBRulesPreview: View {
    private let rules: PCBRules

    init(rules: PCBRules) {
        self.rules = rules
    }

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: PCBRenderer.maskColor(.classicGreen))))
            context.withCGContext { ctx in
                let perMM = PCBRenderer.pointsPerMillimetre
                // Fixed, so a wider track looks wider.
                let zoom = size.width / (9 * perMM)
                ctx.scaleBy(x: zoom, y: zoom)
                let width = size.width / zoom / perMM
                let height = size.height / zoom / perMM
                let first = height * 0.36
                let second = first + rules.trackWidthMM + rules.clearanceMM
                for y in [first, second] {
                    PCBRenderer.strokeTrack(
                        [PCBPointMM(x: 0.6, y: y), PCBPointMM(x: width - 2.2, y: y)],
                        widthMM: rules.trackWidthMM, color: PCBRenderer.copperColor(.frontCopper), in: ctx)
                }
                let via = CGPoint(x: (width - 1.3) * perMM, y: (first + second) / 2 * perMM)
                PCBRenderer.fillCircle(via, radius: rules.viaDiameterMM / 2 * perMM,
                                       color: PCBRenderer.color(0.74, 0.74, 0.76), in: ctx)
                PCBRenderer.fillCircle(via, radius: rules.viaDrillMM / 2 * perMM,
                                       color: PCBRenderer.color(0.05, 0.05, 0.06), in: ctx)
            }
        }
        .accessibilityHidden(true)
    }
}
