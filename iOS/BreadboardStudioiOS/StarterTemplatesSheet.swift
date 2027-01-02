import CircuitCore
import SwiftUI

/// Modal picker for creating a real `.breadboard` document from any built-in starter template.
struct StarterTemplatesSheet: View {
    let onSelect: (CircuitTemplate) -> Void
    let onCancel: () -> Void

    @State private var searchText = ""
    @State private var selectedCategory: String?

    private var categories: [String] {
        var seen: Set<String> = []
        return TemplateLibrary.all.compactMap { template in
            seen.insert(template.category).inserted ? template.category : nil
        }
    }

    private var filteredTemplates: [CircuitTemplate] {
        TemplateLibrary.all.filter { template in
            let matchesCategory = selectedCategory == nil || template.category == selectedCategory
            guard matchesCategory else { return false }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            return template.title.localizedCaseInsensitiveContains(query)
                || template.subtitle.localizedCaseInsensitiveContains(query)
                || template.category.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(filteredTemplates) { template in
                        Button {
                            onSelect(template)
                        } label: {
                            TemplateRow(template: template)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    if !filteredTemplates.isEmpty { Text("Choose a circuit to create") }
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 8, for: .scrollContent)
            .sidebarTopBar { categoryBar }
            .overlay {
                if filteredTemplates.isEmpty { ContentUnavailableView.search(text: searchText) }
            }
            .navigationTitle("Starter Templates")
            .navigationBarTitleDisplayMode(.inline)
            // In the bar, because a floating field covers the list on a phone.
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search circuits & PCB templates"
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
    }

    /// Every category is on screen where there is height for rows of them. A phone scrolls one
    /// row, which runs to the edges of the sheet so chips slide off it.
    @ViewBuilder
    private var categoryBar: some View {
        Group {
            // A form sheet calls itself compact on an iPad too, so the device decides.
            if UIDevice.current.userInterfaceIdiom == .pad {
                WrappingRow(spacing: 8) { categoryChips }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { categoryChips }
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .frame(height: StudioUI.touch)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    @ViewBuilder
    private var categoryChips: some View {
        categoryChip(title: "All", isSelected: selectedCategory == nil) {
            selectedCategory = nil
        }
        ForEach(categories, id: \.self) { category in
            categoryChip(title: category, isSelected: selectedCategory == category) {
                selectedCategory = category
            }
        }
    }

    private func categoryChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? Color.accentColor : Color.secondary.opacity(0.14),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .frame(minWidth: StudioUI.touch, minHeight: StudioUI.touch)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Lays views out left to right, starting a new row when the next one does not fit.
private struct WrappingRow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        return subviews.map { subview in
            let size = subview.sizeThatFits(.unspecified)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight)
                rowHeight = 0
            }
            let frame = CGRect(origin: origin, size: size)
            origin.x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            return frame
        }
    }
}

private struct TemplateRow: View {
    let template: CircuitTemplate

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous)
                    .fill(accentColor.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: symbolName)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(accentColor)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    Text(template.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Text(template.category)
                        .font(.caption2.weight(.semibold))
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(accentColor)
                }
                Text(template.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var symbolName: String {
        switch template.category.lowercased() {
        case "pcb": "cpu.fill"
        case "boards": "memorychip"
        case "analog": "waveform.path.ecg"
        case "semiconductors": "bolt.circle.fill"
        case "free-form": "point.3.connected.trianglepath.dotted"
        case "digital": "square.grid.3x3.topleft.filled"
        case "power": "bolt.fill"
        default: "lightbulb.led.fill"
        }
    }

    private var accentColor: Color {
        switch template.category.lowercased() {
        case "pcb": .green
        case "boards": .indigo
        case "analog": .orange
        case "semiconductors": .teal
        case "free-form": .purple
        case "digital": .blue
        case "power": .red
        default: .accentColor
        }
    }
}
