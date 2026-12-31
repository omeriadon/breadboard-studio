import AppKit
import CircuitCanvas
import SwiftUI

/// One searchable setting: its row, and what the search field matches.
struct SettingItem: Identifiable {
    let title: String
    var words = ""
    /// What "Reset This Page" puts back.
    var settings: [SyncedSetting] = []
    let view: AnyView

    var id: String { title }

    init(_ title: String, words: String = "", settings: [SyncedSetting] = [], @ViewBuilder view: () -> some View) {
        self.title = title
        self.words = words
        self.settings = settings
        self.view = AnyView(view())
    }

    /// Every word of the query has to appear somewhere.
    func matches(_ query: String, context: String) -> Bool {
        let text = "\(title) \(words) \(context)"
        return query.split(separator: " ").allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }
}

struct SettingGroup: Identifiable {
    let title: String
    let items: [SettingItem]
    var id: String { title }
}

enum SettingsMetrics {
    static let radius = StudioMetrics.paneRadius
    /// Concentric with the card around it.
    static let previewRadius = radius - 8
    static let stroke: CGFloat = 2
    static let previewSize = CGSize(width: 270, height: 124)
}

/// A titled, rounded group of rows.
struct SettingsCard: View {
    let title: String
    let items: [SettingItem]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsMetrics.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.horizontal, 14) }
                    item.view
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
            }
            .padding(.vertical, 2)
            .background(shape.fill(Color(nsColor: .controlBackgroundColor).opacity(0.55)))
            .overlay(shape.strokeBorder(.quaternary, lineWidth: SettingsMetrics.stroke))
        }
    }
}

/// The rounded box on the left of a row that shows what the option does.
struct PreviewBox<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsMetrics.previewRadius, style: .continuous)
        content()
            .environment(\.wiringPreviewHeight, SettingsMetrics.previewSize.height)
            .frame(width: SettingsMetrics.previewSize.width, height: SettingsMetrics.previewSize.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.quaternary, lineWidth: 1))
    }
}

/// The studio's glass segmented control, for SwiftUI.
struct GlassSegments<Value: Hashable>: NSViewRepresentable {
    let values: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    var label = ""

    func makeNSView(context: Context) -> GlassSegmentedControl {
        let control = GlassSegmentedControl(values.map { .init(title($0)) }, fillsEqually: true)
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    func updateNSView(_ control: GlassSegmentedControl, context: Context) {
        control.onSelect = { index in
            if values.indices.contains(index) { selection = values[index] }
        }
        // A value set elsewhere that matches no segment leaves none lit.
        control.selectedSegment = values.firstIndex(of: selection) ?? -1
        control.isEnabled = context.environment.isEnabled
        control.setAccessibilityLabel(label)
    }
}
