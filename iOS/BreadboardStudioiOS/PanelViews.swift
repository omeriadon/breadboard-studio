import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

// MARK: - Component Library Sidebar

struct ComponentLibraryView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: SyncedSettingsStore
    @State private var query = ""
    /// Groups start closed, as on the Mac.
    @State private var openSections: Set<String> = []
    @FocusState private var isSearching: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredDescriptors: [ComponentDescriptor] {
        trimmedQuery.isEmpty
            ? ComponentCatalog.shared.allDescriptors
            : ComponentCatalog.shared.search(trimmedQuery)
    }

    private var filteredBreadboards: [BreadboardKind] {
        let all = BreadboardKind.allCases.filter { $0 != .custom }
        guard !trimmedQuery.isEmpty else { return all }
        let q = trimmedQuery.lowercased()
        return all.filter {
            $0.displayName.lowercased().contains(q)
                || $0.shortName.lowercased().contains(q)
                || "breadboard".contains(q)
                || "protoboard".contains(q)
        }
    }

    var body: some View {
        let descriptors = filteredDescriptors
        let boards = filteredBreadboards
        let favorites = trimmedQuery.isEmpty
            ? store.favoriteComponentIDs.compactMap(ComponentCatalog.shared.descriptor(for:))
            : []
        let hasAnyResults = !favorites.isEmpty || !boards.isEmpty || !descriptors.isEmpty

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if !favorites.isEmpty {
                    sectionHeader(id: "favorites", title: "Favorites", count: favorites.count, showDivider: false)
                    if isExpanded("favorites") {
                        ForEach(favorites, content: componentRow)
                    }
                }

                if !boards.isEmpty {
                    sectionHeader(
                        id: "breadboards",
                        title: "Breadboards",
                        count: boards.count,
                        showDivider: !favorites.isEmpty
                    )
                    if isExpanded("breadboards") {
                        ForEach(boards, content: breadboardRow)
                    }
                }

                let nonEmptyCategories = ComponentCategory.allCases.compactMap { category -> (ComponentCategory, [ComponentDescriptor])? in
                    let parts = descriptors.filter { $0.category == category }
                    return parts.isEmpty ? nil : (category, parts)
                }

                ForEach(Array(nonEmptyCategories.enumerated()), id: \.element.0.id) { index, entry in
                    let (category, parts) = entry
                    let showDivider = !favorites.isEmpty || !boards.isEmpty || index > 0
                    sectionHeader(id: category.rawValue, title: category.rawValue, count: parts.count, showDivider: showDivider)
                    if isExpanded(category.rawValue) {
                        ForEach(parts, content: componentRow)
                    }
                }

                if !hasAnyResults {
                    VStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.title3)
                            .foregroundStyle(Color.studioSecondary)
                        Text("No parts match “\(trimmedQuery)”")
                            .font(.caption)
                            .foregroundStyle(Color.studioSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .padding(.horizontal, 12)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .sidebarTopBar {
            libraryHeader
        }
    }

    private var libraryHeader: some View {
        SearchField(prompt: "Search parts, MCUs…", query: $query)
            .focused($isSearching)
            .onChange(of: model.wantsComponentSearch, initial: true) { _, wanted in
                guard wanted else { return }
                isSearching = true
                model.wantsComponentSearch = false
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
    }

    private func isExpanded(_ id: String) -> Bool {
        !trimmedQuery.isEmpty || openSections.contains(id)
    }

    private func toggleSection(_ id: String) {
        withAnimation(.snappy(duration: 0.2)) {
            if openSections.contains(id) {
                openSections.remove(id)
            } else {
                openSections.insert(id)
            }
        }
    }

    private func sectionHeader(id: String, title: String, count: Int, showDivider: Bool) -> some View {
        let expanded = isExpanded(id)
        return VStack(spacing: 0) {
            if showDivider {
                Divider()
                    .opacity(0.45)
                    .padding(.horizontal, 6)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
            }
            Button {
                toggleSection(id)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.studioSecondary)
                        .frame(width: 10)
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.studioSecondary)
                }
                .padding(.horizontal, 6)
                .frame(minHeight: StudioUI.touch)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(count) items, \(expanded ? "expanded" : "collapsed")")
        }
    }

    private func breadboardRow(_ kind: BreadboardKind) -> some View {
        let isSelected = model.placement == .breadboard(kind)
        return Button {
            model.placement = isSelected ? nil : .breadboard(kind)
        } label: {
            libraryRowContent(
                subject: .breadboard(kind),
                title: kind.shortName,
                subtitle: Self.breadboardSubtitle(for: kind),
                isFavorite: false,
                isSelected: isSelected
            )
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }

    private func componentRow(_ descriptor: ComponentDescriptor) -> some View {
        let isSelected = model.placement == .component(typeID: descriptor.typeID)
        let isFav = store.isFavorite(descriptor.typeID)
        return Button {
            model.placement = isSelected ? nil : .component(typeID: descriptor.typeID)
        } label: {
            libraryRowContent(
                subject: .component(typeID: descriptor.typeID, kind: descriptor.symbolKind),
                title: descriptor.displayName,
                subtitle: Self.componentSubtitle(for: descriptor),
                isFavorite: isFav,
                isSelected: isSelected
            )
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .contextMenu {
            Button(
                isFav ? "Remove Favorite" : "Add Favorite",
                systemImage: isFav ? "star.slash" : "star"
            ) {
                store.toggleFavorite(descriptor.typeID)
            }
        }
    }

    private func libraryRowContent(
        subject: SchematicThumbnailRenderer.Subject,
        title: String,
        subtitle: String,
        isFavorite: Bool,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: 8) {
            SchematicThumbnailView(subject: subject)
            VStack(alignment: .leading, spacing: 1.5) {
                StudioUI.markupText(title, baseSize: 15, weight: .semibold)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.studioSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 2)
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.yellow)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(minHeight: StudioUI.touch)
        .background(
            RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous)
                .fill(isSelected ? Color.studioAccent.opacity(0.18) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous)
                .strokeBorder(isSelected ? Color.studioAccent.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous))
    }

    private static func breadboardSubtitle(for kind: BreadboardKind) -> String {
        "\(kind.spec.holes.count) tie-points · \(kind.spec.columns) cols"
    }

    private static func componentSubtitle(for descriptor: ComponentDescriptor) -> String {
        let valueKeys = ["resistance": "Ω", "capacitance": "F", "inductance": "H", "voltage": "V"]
        for property in descriptor.properties {
            if let unit = valueKeys[property.key], let value = property.defaultValue.doubleValue {
                return EngineeringFormatter.format(value, unit: unit)
            }
        }
        var summary = descriptor.summary
        for separator in [". ", ": ", "; ", ", ", " (", " with "] {
            if let range = summary.range(of: separator) {
                summary = String(summary[..<range.lowerBound])
            }
        }
        return summary.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
}

// MARK: - Inspector Sidebar

struct InspectorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let id = model.selection.componentIDs.first,
                   let component = model.document.component(id: id),
                   let descriptor = model.document.descriptor(for: component.typeID) {
                    componentInspector(id: id, component: component, descriptor: descriptor)
                } else if let id = model.selection.wireIDs.first,
                          let wire = model.document.wires.first(where: { $0.id == id }) {
                    wireInspector(id: id, wire: wire)
                } else {
                    circuitInspector
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 14)
        }
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .sidebarTopBar {
            // With nothing chosen the panel's own heading says enough.
            if !model.selection.componentIDs.isEmpty || !model.selection.wireIDs.isEmpty {
                inspectorHeader
            }
        }
    }

    private var inspectorHeader: some View {
        let (icon, title, badge): (String, String, String?) = {
            if let id = model.selection.componentIDs.first,
               let component = model.document.component(id: id),
               let descriptor = model.document.descriptor(for: component.typeID) {
                return ("slider.horizontal.3", descriptor.displayName, component.label.isEmpty ? nil : component.label)
            }
            if model.selection.wireIDs.first != nil {
                return ("point.topleft.down.to.point.bottomright.curvepath", "Wire", nil)
            }
            return ("info.circle", "Inspector", nil)
        }()

        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.studioSecondary)
            StudioUI.markupText(title, baseSize: 17, weight: .semibold)
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let badge {
                StudioUI.markupText(badge, baseSize: 11, weight: .semibold, design: .monospaced)
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(Color.studioSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func componentInspector(
        id: UUID,
        component: ComponentInstance,
        descriptor: ComponentDescriptor
    ) -> some View {
        InspectorCard(title: "Properties") {
            CommitField(title: "Reference", value: component.label) { label in
                edit { document in
                    guard let index = document.components.firstIndex(where: { $0.id == id }) else { return }
                    document.components[index].label = label
                }
            }
            .disabled(!model.canEdit)
            ForEach(descriptor.properties) { property in
                Divider().opacity(0.45)
                PropertyRow(model: model, component: component, property: property)
                    // A view-only window still works the knobs and switches.
                    .disabled(!model.canEdit && !property.isInteractive)
            }
        }

        Button {
            model.savePart(componentID: id)
        } label: {
            Label("Save Part", systemImage: "bookmark")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: StudioUI.touch)
                .background(Color.primary.opacity(0.07), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)

        if model.isSimulating, let temperature = model.snapshot.temperatureLabel(for: id) {
            // Refreshed by the model's readingsRevision.
            let _ = model.readingsRevision
            InspectorCard(title: "Thermal") {
                inspectorStatRow("Junction Temp", value: temperature)
                if let failure = model.snapshot.failureLabel(for: id) {
                    Divider().opacity(0.45)
                    HStack {
                        Text("Status")
                            .font(.subheadline)
                            .foregroundStyle(Color.studioSecondary)
                        Spacer()
                        Text(failure)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func wireInspector(id: UUID, wire: Wire) -> some View {
        InspectorCard(title: "Appearance & Routing") {
            HStack {
                Text("Color")
                    .font(.subheadline)
                    .foregroundStyle(Color.studioSecondary)
                Spacer()
                Picker("Color", selection: wireBinding(id, \.color, wire.color)) {
                    ForEach(WireColor.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .tint(Color.studioAccent)
            }
            Divider().opacity(0.45)
            HStack {
                Text("Routing")
                    .font(.subheadline)
                    .foregroundStyle(Color.studioSecondary)
                Spacer()
                Picker("Routing", selection: wireBinding(id, \.routingStyle, wire.routingStyle)) {
                    ForEach(WireRoutingStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .tint(Color.studioAccent)
            }
        }
        .disabled(!model.canEdit)
    }

    @ViewBuilder
    private var circuitInspector: some View {
        InspectorCard(title: "Circuit") {
            inspectorStatRow("Parts", value: "\(model.document.components.count)")
            Divider().opacity(0.45)
            inspectorStatRow("Wires", value: "\(model.document.wires.count)")
            Divider().opacity(0.45)
            inspectorStatRow("Breadboards", value: "\(model.document.breadboards.count)")
        }

        InspectorCard(title: "Notes") {
            CommitField(title: "Notes", value: model.document.notes, placeholder: "Add circuit notes…") { notes in
                edit { $0.notes = notes }
            }
            .disabled(!model.canEdit)
        }
    }

    private func inspectorStatRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Color.studioSecondary)
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit().weight(.medium))
                .foregroundStyle(.primary)
        }
        .padding(.vertical, 2)
    }

    private func edit(_ change: (inout CircuitDocument) -> Void) {
        var updated = model.document
        change(&updated)
        model.apply(updated)
    }

    private func wireBinding<Value>(_ id: UUID, _ path: WritableKeyPath<Wire, Value>, _ current: Value) -> Binding<Value> {
        Binding(get: { current }) { value in
            edit { document in
                guard let index = document.wires.firstIndex(where: { $0.id == id }) else { return }
                document.wires[index][keyPath: path] = value
            }
        }
    }
}

/// Translucent neutral grouped card inside the Liquid Glass inspector.
private struct InspectorCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.studioSecondary)
                .textCase(.uppercase)
                .tracking(0.4)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 8) {
                content
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
        }
    }
}

/// A text field that edits the circuit when submitted or left, not on every keystroke.
private struct CommitField: View {
    let title: String
    let value: String
    var placeholder: String? = nil
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.studioSecondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            TextField(placeholder ?? title, text: $draft)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .textFieldStyle(.plain)
                .padding(.horizontal, 8)
                .frame(minHeight: StudioUI.touch)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous))
                .focused($focused)
                .onSubmit(submit)
                .frame(maxWidth: 132)
        }
        .onChange(of: value, initial: true) { _, new in draft = new }
        .onChange(of: focused) { _, isFocused in if !isFocused { submit() } }
    }

    private func submit() {
        if draft != value { commit(draft) }
    }
}

struct PropertyRow: View {
    @ObservedObject var model: EditorModel
    let component: ComponentInstance
    let property: PropertySpec

    var body: some View {
        let value = component.properties[property.key] ?? property.defaultValue
        switch property.control {
        case .numeric(let min, let max, _, let unit):
            CommitField(
                title: "\(property.label) (\(unit))",
                value: (value.doubleValue ?? 0).formatted(.number.grouping(.never))
            ) { text in
                if let number = try? Double(text, format: .number) {
                    set(.double(Swift.min(max, Swift.max(min, number))))
                }
            }
        case .slider(let min, let max, _):
            let current = value.doubleValue ?? min
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(property.label)
                        .font(.subheadline)
                        .foregroundStyle(Color.studioSecondary)
                    Spacer()
                    Text(current.formatted(.number.precision(.fractionLength(0...2))))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.primary)
                }
                Slider(
                    value: Binding(
                        get: { current },
                        set: { set(.double($0), recordUndo: false) }
                    ),
                    in: min...max
                ) { editing in
                    if editing { model.beginUndoGroup() } else { model.commitUndoGroup() }
                }
                .tint(Color.studioAccent)
            }
        case .toggle:
            Toggle(isOn: Binding(get: { value.boolValue ?? false }, set: { set(.bool($0)) })) {
                Text(property.label)
                    .font(.subheadline)
                    .foregroundStyle(Color.studioSecondary)
            }
            .tint(Color.studioAccent)
        case .picker(let options):
            HStack {
                Text(property.label)
                    .font(.subheadline)
                    .foregroundStyle(Color.studioSecondary)
                Spacer()
                Picker(property.label, selection: Binding(get: { value.stringValue ?? "" }, set: { set(.string($0)) })) {
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Color.studioAccent)
            }
        case .text, .code:
            CommitField(title: property.label, value: value.stringValue ?? "") { set(.string($0)) }
        }
    }

    private func set(_ value: PropertyValue, recordUndo: Bool = true) {
        model.setProperty(value, key: property.key, of: component.id, recordUndo: recordUndo)
    }
}

/// The probe readout: live values, traces and, for a probed part, its knobs.
struct ScopeView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        // Reading the revision redraws the traces as samples arrive.
        let _ = model.readingsRevision
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.recorder.channels.isEmpty {
                    EmptyNote(text: "Tap a wire, pin or part to probe it.")
                }
                ForEach(model.recorder.channels) { channel in
                    trace(channel)
                    knobs(channel.quantity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .sidebarTopBar {
            PanelHeader(title: "Scope", symbol: "waveform.path.ecg") { model.showsProbe = false }
                .padding(.horizontal, 12)
        }
    }

    private func trace(_ channel: ProbeChannel) -> some View {
        let color = Self.color(channel.colorName)
        let values = channel.samples.map(\.value)
        let low = min(values.min() ?? 0, 0)
        let high = max(values.max() ?? 0, low + 0.001)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(color).frame(width: 8, height: 8)
                StudioUI.markupText(channel.quantity.title(in: model.document), baseSize: 16)
                Spacer()
                Text(values.last.map { EngineeringFormatter.format($0, unit: channel.quantity.unit) } ?? "—")
                    .monospacedDigit()
                Button("Remove", systemImage: "minus.circle") { model.removeProbe(channel.id) }
                    .labelStyle(.iconOnly)
                    .frame(width: StudioUI.touch, height: StudioUI.touch)
                    .contentShape(.rect)
            }
            .font(.callout)
            HStack(spacing: 6) {
                if !values.isEmpty {
                    scale(high: high, low: low, unit: channel.quantity.unit)
                }
                plot(values, low: low, high: high, color: color)
            }
            .accessibilityHidden(true)
        }
    }

    /// The values the plot's two guide lines stand for.
    private func scale(high: Double, low: Double, unit: String) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(EngineeringFormatter.format(high, unit: unit))
            Spacer(minLength: 0)
            Text(EngineeringFormatter.format(low, unit: unit))
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(Color.studioSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(width: 52, height: Self.plotHeight, alignment: .trailing)
    }

    private static let plotHeight: CGFloat = 60

    private func plot(_ values: [Double], low: Double, high: Double, color: Color) -> some View {
        Canvas { context, size in
            // Keeps a steady trace off the plot's edge.
            let margin: CGFloat = 8
            let height = size.height - margin * 2
            var guides = Path()
            for y in [margin, size.height - margin] {
                guides.move(to: CGPoint(x: 0, y: y))
                guides.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(guides, with: .color(.primary.opacity(0.18)), lineWidth: 0.5)

            guard values.count > 1 else { return }
            var path = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: size.width * CGFloat(index) / CGFloat(values.count - 1),
                    y: margin + height * (1 - CGFloat((value - low) / (high - low)))
                )
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(color), lineWidth: 1.5)
        }
        .frame(height: Self.plotHeight)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: StudioUI.rowRadius, style: .continuous))
    }

    @ViewBuilder
    private func knobs(_ quantity: ProbeQuantity) -> some View {
        if case .current(let id) = quantity, let component = model.document.component(id: id),
           let descriptor = model.document.descriptor(for: component.typeID), descriptor.isInteractive {
            ForEach(descriptor.properties) { property in
                if case .slider = property.control {
                    PropertyRow(model: model, component: component, property: property)
                }
            }
        }
    }

    private static func color(_ name: String) -> Color {
        switch name {
        case "Yellow": .yellow
        case "Green": .green
        case "Red": .red
        case "Cyan": .cyan
        default: .blue
        }
    }
}

private extension PropertySpec {
    /// What a person works by hand on the bench: a knob or a switch.
    var isInteractive: Bool {
        switch control {
        case .slider, .toggle: true
        default: false
        }
    }
}
