import SwiftUI

enum StudioUI {
    /// The one corner radius of every floating panel.
    static let panelRadius: CGFloat = 22
    /// The smallest touch target.
    static let touch: CGFloat = 44
    /// How far the drawn chrome sits inside a touch target, on each side. It leaves 36 points showing.
    static let trim: CGFloat = 4
}

extension Color {
    static let studioAccent = Color(red: 0, green: 0.478, blue: 1.0)
}

extension View {
    /// Liquid Glass on iOS 26+, with a material fallback on iOS 17–25.
    @ViewBuilder
    func glassSurface(_ shape: some InsettableShape) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        }
    }

    /// Glass drawn slimmer than the view it sits behind, so that controls look light
    /// while everything in them still answers to a full 44 points.
    func glassChrome(
        _ shape: some InsettableShape,
        trimming edges: Edge.Set,
        by amount: CGFloat = StudioUI.trim
    ) -> some View {
        background {
            Color.clear
                .glassSurface(shape)
                .padding(edges, amount)
        }
    }

    /// A floating panel: sidebars, instruments and control bars.
    func glassPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: StudioUI.panelRadius, style: .continuous)
        return clipShape(shape).glassSurface(shape)
    }

    /// Native iOS 26+ `.safeAreaBar` + soft scroll edge effect, with `.safeAreaInset` fallback on iOS 17–25.
    @ViewBuilder
    func sidebarTopBar<BarContent: View>(@ViewBuilder content: () -> BarContent) -> some View {
        if #available(iOS 26.0, *) {
            self
                .safeAreaBar(edge: .top, spacing: 0, content: content)
                // A soft top edge lets rows show through the controls pinned there.
                .scrollEdgeEffectStyle(.hard, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            self.safeAreaInset(edge: .top, spacing: 0, content: content)
        }
    }
}

/// The app's segmented control: a glass capsule with the chosen segment filled.
struct GlassSegmented<Value: Hashable>: View {
    struct Segment {
        let value: Value
        let title: String
        var symbol: String? = nil
    }

    let label: String
    let segments: [Segment]
    @Binding var selection: Value
    /// Sidebar tabs show symbols alone; their names are the panel's heading.
    var symbolsOnly = false

    var body: some View {
        Group {
            if symbolsOnly {
                row(showsTitles: false)
            } else if segments.allSatisfy({ $0.symbol != nil }) {
                // Falls back to symbols when the titles do not fit.
                ViewThatFits(in: .horizontal) {
                    row(showsTitles: true)
                    row(showsTitles: false)
                }
            } else {
                row(showsTitles: true)
            }
        }
        .padding(3)
        .frame(minHeight: StudioUI.touch)
        .glassChrome(Capsule(), trimming: .vertical)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func row(showsTitles: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(segments, id: \.value) { segment in
                let isSelected = segment.value == selection
                Button {
                    selection = segment.value
                } label: {
                    Group {
                        if showsTitles {
                            Text(segment.title)
                                .lineLimit(1)
                                .fixedSize()
                        } else if let symbol = segment.symbol {
                            Image(systemName: symbol)
                        }
                    }
                    .font(.footnote.weight(isSelected ? .semibold : .medium))
                    .padding(.horizontal, showsTitles ? 8 : 4)
                    .frame(minWidth: 30, maxWidth: .infinity, minHeight: StudioUI.touch - 6)
                    .background {
                        Capsule()
                            .fill(isSelected ? Color.primary.opacity(0.14) : .clear)
                            .padding(.vertical, StudioUI.trim)
                    }
                    // The whole height of the control answers, not only the filled capsule.
                    .padding(.vertical, 3)
                    .contentShape(.rect)
                    .padding(.vertical, -3)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(segment.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

/// A square button on a floating panel, filled while on.
struct PanelButton: View {
    let title: String
    let symbol: String
    var isOn = false
    var showsTitle = false
    var tint: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 18)
                if showsTitle {
                    Text(title)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(isOn ? Color.white : tint)
            .padding(.horizontal, showsTitle ? 6 : 0)
            .frame(minWidth: StudioUI.touch, minHeight: StudioUI.touch)
            .background {
                RoundedRectangle(cornerRadius: StudioUI.panelRadius - 10, style: .continuous)
                    .fill(isOn ? Color.studioAccent : .clear)
                    .padding(StudioUI.trim)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
