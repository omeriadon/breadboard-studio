import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

// MARK: - Liquid Glass Surface Helpers

extension Color {
    static let studioAccent = Color(red: 0, green: 0.478, blue: 1.0)
}

extension View {
    /// Floating Liquid Glass rounded panel on iOS 26+, with an ultra-thin material fallback on iOS 17–25.
    @ViewBuilder
    func liquidGlassPanel(cornerRadius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            self
                .clipShape(shape)
                .glassEffect(.regular, in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
        }
    }

    /// Floating Liquid Glass capsule on iOS 26+, with an ultra-thin material fallback on iOS 17–25.
    @ViewBuilder
    func liquidGlassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        }
    }

    /// Native iOS 26+ `.safeAreaBar` + soft scroll edge effect, with `.safeAreaInset` fallback on iOS 17–25.
    @ViewBuilder
    func sidebarTopBar<BarContent: View>(@ViewBuilder content: () -> BarContent) -> some View {
        if #available(iOS 26.0, *) {
            self
                .safeAreaBar(edge: .top, spacing: 0, content: content)
                .scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self.safeAreaInset(edge: .top, spacing: 0, content: content)
        }
    }
}

// MARK: - Component Library Sidebar

struct ComponentLibraryView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: SyncedSettingsStore
    @State private var query = ""
    @State private var collapsedSections: Set<String> = []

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
                            .foregroundStyle(.tertiary)
                        Text("No parts match “\(trimmedQuery)”")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .padding(.horizontal, 12)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .sidebarTopBar {
            libraryHeader
        }
    }

    private var libraryHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Components")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(ComponentCatalog.shared.allDescriptors.count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Search parts, MCUs…", text: $query)
                    .font(.subheadline)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
            )
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private func isExpanded(_ id: String) -> Bool {
        !trimmedQuery.isEmpty || !collapsedSections.contains(id)
    }

    private func toggleSection(_ id: String) {
        withAnimation(.snappy(duration: 0.2)) {
            if collapsedSections.contains(id) {
                collapsedSections.remove(id)
            } else {
                collapsedSections.insert(id)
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
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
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
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.studioAccent.opacity(0.18) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.studioAccent.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
            inspectorHeader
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
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let badge {
                Text(badge)
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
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
            ForEach(descriptor.properties) { property in
                Divider().opacity(0.45)
                PropertyRow(model: model, component: component, property: property)
            }
        }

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
                            .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Color", selection: wireBinding(id, \.color, wire.color)) {
                    ForEach(WireColor.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Color.studioAccent)
            }
            Divider().opacity(0.45)
            HStack {
                Text("Routing")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Routing", selection: wireBinding(id, \.routingStyle, wire.routingStyle)) {
                    ForEach(WireRoutingStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Color.studioAccent)
            }
        }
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
        }
    }

    private func inspectorStatRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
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
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .tracking(0.4)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 8) {
                content
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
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
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            TextField(placeholder ?? title, text: $draft)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .textFieldStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
                        .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
            }
            .tint(Color.studioAccent)
        case .picker(let options):
            HStack {
                Text(property.label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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
                HStack {
                    Image(systemName: "waveform.path.ecg")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("Scope").font(.headline)
                    Spacer()
                    Button("Close", systemImage: "xmark.circle.fill") { model.showsProbe = false }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.recorder.channels) { channel in
                    trace(channel)
                    knobs(channel.quantity)
                }
            }
            .padding(14)
        }
        .scrollContentBackground(.hidden)
        .background(Color.clear)
    }

    private func trace(_ channel: ProbeChannel) -> some View {
        let color = Self.color(channel.colorName)
        let values = channel.samples.map(\.value)
        let low = min(values.min() ?? 0, 0)
        let high = max(values.max() ?? 0, low + 0.001)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(channel.quantity.title(in: model.document))
                Spacer()
                Text(values.last.map { EngineeringFormatter.format($0, unit: channel.quantity.unit) } ?? "—")
                    .monospacedDigit()
                if model.canEdit {
                    Button("Remove", systemImage: "minus.circle") { model.removeProbe(channel.id) }
                        .labelStyle(.iconOnly)
                }
            }
            .font(.callout)
            Canvas { context, size in
                guard values.count > 1 else { return }
                var path = Path()
                for (index, value) in values.enumerated() {
                    let point = CGPoint(
                        x: size.width * CGFloat(index) / CGFloat(values.count - 1),
                        y: size.height * (1 - CGFloat((value - low) / (high - low)))
                    )
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(color), lineWidth: 1.5)
            }
            .frame(height: 60)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
        }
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

struct OutlineView: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0

    var body: some View {
        NavigationStack {
            List {
                switch tab {
                case 0:
                    ForEach(model.document.components) { component in
                        LabeledContent(
                            component.label,
                            value: model.document.descriptor(for: component.typeID)?.displayName ?? component.typeID
                        )
                    }
                case 1:
                    Text(BOMExporter.exportMarkdown(document: model.document))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                default:
                    ForEach(CircuitSimulator.applyingVoltages(
                        to: CircuitSimulator.electricalNets(document: model.document),
                        snapshot: model.snapshot
                    ), id: \.id) { net in
                        LabeledContent(
                            net.name,
                            value: net.voltage.map { EngineeringFormatter.format($0, unit: "V") } ?? "\(net.pinCount) pins"
                        )
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                Picker("Section", selection: $tab) {
                    Text("Outline").tag(0)
                    Text("BOM").tag(1)
                    Text("Nets").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
            }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
