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
                if !categories.isEmpty {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                categoryChip(title: "All", isSelected: selectedCategory == nil) {
                                    selectedCategory = nil
                                }
                                ForEach(categories, id: \.self) { category in
                                    categoryChip(title: category, isSelected: selectedCategory == category) {
                                        selectedCategory = category
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                    }
                }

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
                    Text("Choose a circuit to create")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Starter Templates")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search circuits & PCB templates")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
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
        }
        .buttonStyle(.plain)
    }
}

private struct TemplateRow: View {
    let template: CircuitTemplate

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(accentColor.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: symbolName)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(accentColor)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(template.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(template.category)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(accentColor)
                }
                Text(template.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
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
