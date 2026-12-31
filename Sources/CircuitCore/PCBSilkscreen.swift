import CoreGraphics
import Foundation

/// A reference designator placed on the silkscreen.
public struct PCBSilkLabel: Hashable, Sendable {
    public var componentID: UUID
    public var text: String
    public var side: PCBCopperLayer
    public var center: PCBPointMM
    /// The room it takes on the board, after any turn.
    public var widthMM: Double
    public var heightMM: Double
    /// Reads bottom to top.
    public var isVertical: Bool
}

/// Where silkscreen lettering goes. The board view, the 3D preview and the Gerber files all use
/// this one layout, so a board looks the same in each.
public enum PCBSilkscreen {
    /// Height of a capital.
    public static let capHeightMM = 1.0
    /// SF Mono and the Gerber stroke font are both set on this character pitch.
    public static let advanceMM = 0.85
    public static let scriptScale = 0.72
    public static let lineWidthMM = 0.15
    /// Capitals plus room for a raised or lowered run.
    public static let lineHeightMM = 1.4

    public static func widthMM(of text: String) -> Double {
        LabelMarkup.runs(text).reduce(0) {
            $0 + Double($1.text.count) * advanceMM * ($1.script == .normal ? 1 : scriptScale)
        }
    }

    /// Labels for every part that has somewhere to put one without covering a pad, a mounting
    /// hole, another part or another label. The rest go unlabelled.
    public static func labels(boards: [PCBBoardInstance], model: PCBCopperModel) -> [PCBSilkLabel] {
        // The shared placer works in points; tenths of a millimetre keep its tolerances sensible.
        let scale = 10.0
        func rect(_ minX: Double, _ minY: Double, _ width: Double, _ height: Double) -> CGRect {
            CGRect(x: minX * scale, y: minY * scale, width: width * scale, height: height * scale)
        }
        let boardRects = boards.map { board in
            let origin = PCBPointMM(board.position)
            return rect(
                origin.x, origin.y,
                Double(board.size.width) * PCBGeometry.millimetresPerGridUnit,
                Double(board.size.height) * PCBGeometry.millimetresPerGridUnit
            ).insetBy(dx: 2, dy: 2)
        }

        var result: [PCBSilkLabel] = []
        for side in PCBCopperLayer.allCases {
            let markings = model.markings.filter { $0.side == side && !$0.outline.isEmpty }
            guard !markings.isEmpty else { continue }
            let pads = model.pads.filter { $0.layers.contains(side) }.map {
                rect($0.center.x - $0.halfWidthMM, $0.center.y - $0.halfHeightMM, $0.halfWidthMM * 2, $0.halfHeightMM * 2)
            }
            let holes = model.holes.map {
                let radius = PCBGeometry.mountingHoleDrillMM / 2 + 0.9
                return rect($0.center.x - radius, $0.center.y - radius, radius * 2, radius * 2)
            }

            let items = markings.map { marking -> (body: CGRect, candidates: [CGRect]) in
                let xs = marking.outline.map(\.x)
                let ys = marking.outline.map(\.y)
                let (minX, maxX) = (xs.min()!, xs.max()!)
                let (minY, maxY) = (ys.min()!, ys.max()!)
                let body = rect(minX, minY, maxX - minX, maxY - minY)
                let width = widthMM(of: marking.reference)
                let height = lineHeightMM
                let midX = (minX + maxX) / 2
                let midY = (minY + maxY) / 2
                var candidates: [CGRect] = []
                for gap in [0.25, 1.5, 2.8] {
                    candidates += [
                        rect(midX - width / 2, minY - gap - height, width, height),
                        rect(midX - width / 2, maxY + gap, width, height),
                        rect(maxX + gap, midY - height / 2, width, height),
                        rect(minX - gap - width, midY - height / 2, width, height),
                        // Turned to run up the side.
                        rect(maxX + gap, midY - width / 2, height, width),
                        rect(minX - gap - height, midY - width / 2, height, width)
                    ]
                    if gap == 0.25 {
                        // Inside the outline, between the pads.
                        if width <= maxX - minX, height <= maxY - minY {
                            candidates.append(rect(midX - width / 2, midY - height / 2, width, height))
                        }
                        if height <= maxX - minX, width <= maxY - minY {
                            candidates.append(rect(midX - height / 2, midY - width / 2, height, width))
                        }
                    }
                }
                if !boardRects.isEmpty {
                    candidates.removeAll { candidate in !boardRects.contains { $0.contains(candidate) } }
                }
                return (body, candidates)
            }

            for (marking, choice) in zip(markings, LabelPlacer.free(items, obstacles: pads + holes)) {
                guard let choice else { continue }
                let width = Double(choice.width) / scale
                let height = Double(choice.height) / scale
                result.append(PCBSilkLabel(
                    componentID: marking.componentID,
                    text: marking.reference,
                    side: side,
                    center: PCBPointMM(x: Double(choice.midX) / scale, y: Double(choice.midY) / scale),
                    widthMM: width,
                    heightMM: height,
                    isVertical: height > width
                ))
            }
        }
        return result
    }

    /// The label as polylines in board millimetres, for plotting.
    public static func strokes(for label: PCBSilkLabel) -> [[PCBPointMM]] {
        var lines: [[PCBPointMM]] = []
        var cursor = -widthMM(of: label.text) / 2
        for run in LabelMarkup.runs(label.text) {
            let size = run.script == .normal ? 1 : scriptScale
            // Baseline relative to the middle of the line, Y up.
            let baseline = -capHeightMM / 2
                + (run.script == .superscript ? 0.45 : run.script == .subscripted ? -0.2 : 0)
            for line in PCBStrokeFont.strokes(run.text, heightMM: capHeightMM * size, advanceMM: advanceMM * size) {
                lines.append(line.map { point in
                    let along = cursor + point.x
                    let up = baseline + point.y
                    return label.isVertical
                        ? PCBPointMM(x: label.center.x - up, y: label.center.y - along)
                        : PCBPointMM(x: label.center.x + along, y: label.center.y - up)
                })
            }
            cursor += Double(run.text.count) * advanceMM * size
        }
        return lines
    }
}
