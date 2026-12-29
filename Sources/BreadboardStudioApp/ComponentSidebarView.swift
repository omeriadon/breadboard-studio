import CircuitCore
import SwiftUI

public struct ComponentSidebarView: View {
    @ObservedObject var viewModel: StudioViewModel
    @State private var searchText: String = ""
    @State private var expandedSections: Set<String> = Set(
        ["breadboards", "custom_ics"] + ComponentCategory.allCases.map(\.rawValue)
    )

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredBreadboards: [BreadboardKind] {
        guard !trimmedQuery.isEmpty else { return BreadboardKind.allCases }
        return BreadboardKind.allCases.filter {
            $0.displayName.lowercased().contains(trimmedQuery)
            || $0.shortName.lowercased().contains(trimmedQuery)
            || "breadboard".contains(trimmedQuery)
            || "protoboard".contains(trimmedQuery)
        }
    }

    private var filteredCustomICs: [ComponentDescriptor] {
        let all = viewModel.document.subcircuits.map { $0.makeDescriptor() }
        guard !trimmedQuery.isEmpty else { return all }
        return all.filter {
            $0.displayName.lowercased().contains(trimmedQuery)
            || $0.summary.lowercased().contains(trimmedQuery)
            || "custom".contains(trimmedQuery)
        }
    }

    private var componentCategories: [ComponentCategory] {
        [.power, .passives, .diodesLEDs, .switches, .semiconductors, .boards, .outputs]
    }

    private func filteredComponents(in category: ComponentCategory) -> [ComponentDescriptor] {
        let all = ComponentCatalog.shared.descriptors(in: category)
        guard !trimmedQuery.isEmpty else { return all }
        return all.filter {
            $0.displayName.lowercased().contains(trimmedQuery)
            || $0.typeID.lowercased().contains(trimmedQuery)
            || $0.summary.lowercased().contains(trimmedQuery)
            || category.rawValue.lowercased().contains(trimmedQuery)
        }
    }

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header + Search Bar
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "cpu.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(StudioTheme.xcodeBlue)
                    Text("Components")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(ComponentCatalog.shared.allDescriptors.count + viewModel.document.subcircuits.count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.07)))
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("Search parts, MCUs…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                        )
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()

            // Scrollable Palette
            ScrollView {
                LazyVStack(spacing: 4) {
                    // Breadboards section
                    if !filteredBreadboards.isEmpty {
                        sectionHeader(
                            id: "breadboards",
                            title: "Breadboards",
                            systemImage: ComponentCategory.breadboards.systemImage,
                            tint: StudioTheme.categoryTint(.breadboards),
                            count: filteredBreadboards.count
                        )
                        if isExpanded("breadboards") {
                            VStack(spacing: 2) {
                                ForEach(filteredBreadboards) { kind in
                                    BreadboardPaletteRow(kind: kind) {
                                        viewModel.addBreadboard(kind: kind)
                                    }
                                    .onDrag({
                                        NSItemProvider(object: "breadboard:\(kind.rawValue)" as NSString)
                                    }, preview: {
                                        // The canvas draws its own to-scale preview.
                                        Color.clear.frame(width: 1, height: 1)
                                    })
                                }
                            }
                            .padding(.bottom, 6)
                        }
                    }

                    // Built-in component categories
                    ForEach(componentCategories) { category in
                        let items = filteredComponents(in: category)
                        if !items.isEmpty {
                            sectionHeader(
                                id: category.rawValue,
                                title: category.rawValue,
                                systemImage: category.systemImage,
                                tint: StudioTheme.categoryTint(category),
                                count: items.count
                            )
                            if isExpanded(category.rawValue) {
                                VStack(spacing: 2) {
                                    ForEach(items) { desc in
                                        ComponentPaletteRow(descriptor: desc) {
                                            viewModel.addComponent(typeID: desc.typeID)
                                        }
                                        .onDrag({
                                            NSItemProvider(object: "component:\(desc.typeID)" as NSString)
                                        }, preview: {
                                            // The canvas draws its own to-scale preview.
                                            Color.clear.frame(width: 1, height: 1)
                                        })
                                    }
                                }
                                .padding(.bottom, 6)
                            }
                        }
                    }

                    // Custom ICs section
                    if !filteredCustomICs.isEmpty || trimmedQuery.isEmpty {
                        sectionHeader(
                            id: "custom_ics",
                            title: "Custom ICs",
                            systemImage: ComponentCategory.customICs.systemImage,
                            tint: StudioTheme.categoryTint(.customICs),
                            count: filteredCustomICs.count
                        )
                        if isExpanded("custom_ics") {
                            if filteredCustomICs.isEmpty {
                                Text("Select parts and choose “Package as Custom IC…” to build reusable chips.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                            } else {
                                VStack(spacing: 2) {
                                    ForEach(filteredCustomICs) { desc in
                                        ComponentPaletteRow(descriptor: desc) {
                                            viewModel.addComponent(typeID: desc.typeID)
                                        }
                                        .onDrag({
                                            NSItemProvider(object: "component:\(desc.typeID)" as NSString)
                                        }, preview: {
                                            // The canvas draws its own to-scale preview.
                                            Color.clear.frame(width: 1, height: 1)
                                        })
                                    }
                                }
                                .padding(.bottom, 6)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }

            Divider()

            // Pinned Starter Templates CTA
            Button {
                viewModel.showTemplatesSheet = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Starter Templates…")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .opacity(0.8)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(StudioTheme.xcodeBlue)
                )
            }
            .buttonStyle(.plain)
            .padding(10)
        }
    }

    private func isExpanded(_ id: String) -> Bool {
        !trimmedQuery.isEmpty || expandedSections.contains(id)
    }

    private func sectionHeader(id: String, title: String, systemImage: String, tint: Color, count: Int) -> some View {
        let expanded = isExpanded(id)
        return Button {
            if expandedSections.contains(id) {
                expandedSections.remove(id)
            } else {
                expandedSections.insert(id)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 10)
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct BreadboardPaletteRow: View {
    let kind: BreadboardKind
    let onPlace: () -> Void
    @State private var isHovered = false

    private var subtitle: String {
        "\(kind.spec.holes.count) tie-points • \(kind.spec.columns) cols"
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(StudioTheme.categoryTint(.breadboards).opacity(0.16))
                    Image(systemName: "square.grid.3x3.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(StudioTheme.categoryTint(.breadboards))
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.shortName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(StudioTheme.xcodeBlue)
                    .opacity(isHovered ? 1 : 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? StudioTheme.xcodeBlue.opacity(0.10) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .onHover { isHovered = $0 }
        // Not a Button: on macOS a Button swallows the drag gesture.
        .onTapGesture(perform: onPlace)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onPlace)
        .help("Click or drag \(kind.displayName) onto the canvas")
    }
}

private struct ComponentPaletteRow: View {
    let descriptor: ComponentDescriptor
    let onPlace: () -> Void
    @State private var isHovered = false

    private var badgeTint: Color {
        if descriptor.typeID.hasPrefix("led_") {
            let colorName = descriptor.typeID.replacingOccurrences(of: "led_", with: "")
            return StudioTheme.ledDisplayColor(for: colorName)
        }
        return StudioTheme.categoryTint(descriptor.category)
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(badgeTint.opacity(0.16))
                    Image(systemName: StudioTheme.symbolName(for: descriptor.symbolKind))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(badgeTint)
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text(descriptor.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(descriptor.summary)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(StudioTheme.xcodeBlue)
                    .opacity(isHovered ? 1 : 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? StudioTheme.xcodeBlue.opacity(0.10) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .onHover { isHovered = $0 }
        // Not a Button: on macOS a Button swallows the drag gesture.
        .onTapGesture(perform: onPlace)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onPlace)
        .help("\(descriptor.displayName) — \(descriptor.summary)\nClick or drag onto the canvas.")
    }
}
