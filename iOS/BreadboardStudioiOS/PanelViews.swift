import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

struct ComponentLibraryView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: SyncedSettingsStore
    @State private var query = ""

    var body: some View {
        let descriptors = query.isEmpty ? ComponentCatalog.shared.allDescriptors : ComponentCatalog.shared.search(query)
        VStack(spacing: 0) {
            TextField("Search parts", text: $query)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .padding(8)
            List {
                if query.isEmpty {
                    let favorites = store.favoriteComponentIDs.compactMap(ComponentCatalog.shared.descriptor(for:))
                    if !favorites.isEmpty {
                        Section("Favorites") { ForEach(favorites, content: row) }
                    }
                    Section("Breadboards") {
                        ForEach(BreadboardKind.allCases.filter { $0 != .custom }) { kind in
                            Button(kind.displayName) { model.placement = .breadboard(kind) }
                        }
                    }
                }
                ForEach(ComponentCategory.allCases) { category in
                    let parts = descriptors.filter { $0.category == category }
                    if !parts.isEmpty {
                        Section(category.rawValue) { ForEach(parts, content: row) }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func row(_ descriptor: ComponentDescriptor) -> some View {
        Button {
            model.placement = .component(typeID: descriptor.typeID)
        } label: {
            Label(descriptor.displayName, systemImage: descriptor.category.systemImage)
        }
        .contextMenu {
            Button(store.isFavorite(descriptor.typeID) ? "Remove Favorite" : "Add Favorite",
                   systemImage: "star") {
                store.toggleFavorite(descriptor.typeID)
            }
        }
    }
}

struct InspectorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Form {
            if let id = model.selection.componentIDs.first, let component = model.document.component(id: id),
               let descriptor = model.document.descriptor(for: component.typeID) {
                Section(descriptor.displayName) {
                    CommitField(title: "Reference", value: component.label) { label in
                        edit { document in
                            guard let index = document.components.firstIndex(where: { $0.id == id }) else { return }
                            document.components[index].label = label
                        }
                    }
                    ForEach(descriptor.properties) { property in
                        PropertyRow(model: model, component: component, property: property)
                    }
                }
                if model.isSimulating, let temperature = model.snapshot.temperatureLabel(for: id) {
                    // Refreshed by the model's readingsRevision.
                    Section("Thermal") {
                        LabeledContent("Junction Temp", value: temperature)
                        if let failure = model.snapshot.failureLabel(for: id) {
                            LabeledContent("Status", value: failure)
                                .foregroundStyle(.red)
                        }
                    }
                }
            } else if let id = model.selection.wireIDs.first,
                      let wire = model.document.wires.first(where: { $0.id == id }) {
                Section("Wire") {
                    Picker("Color", selection: wireBinding(id, \.color, wire.color)) {
                        ForEach(WireColor.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Routing", selection: wireBinding(id, \.routingStyle, wire.routingStyle)) {
                        ForEach(WireRoutingStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            } else {
                Section("Circuit") {
                    CommitField(title: "Notes", value: model.document.notes) { notes in
                        edit { $0.notes = notes }
                    }
                    LabeledContent("Parts", value: "\(model.document.components.count)")
                    LabeledContent("Wires", value: "\(model.document.wires.count)")
                }
            }
        }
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

/// A text field that edits the circuit when submitted or left, not on every keystroke.
private struct CommitField: View {
    let title: String
    let value: String
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $draft)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .focused($focused)
                .onSubmit(submit)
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
            VStack(alignment: .leading) {
                Text(property.label)
                Slider(
                    value: Binding(
                        get: { value.doubleValue ?? min },
                        set: { set(.double($0), recordUndo: false) }
                    ),
                    in: min...max
                ) { editing in
                    if editing { model.beginUndoGroup() } else { model.commitUndoGroup() }
                }
            }
        case .toggle:
            Toggle(property.label, isOn: Binding(get: { value.boolValue ?? false }, set: { set(.bool($0)) }))
        case .picker(let options):
            Picker(property.label, selection: Binding(get: { value.stringValue ?? "" }, set: { set(.string($0)) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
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
            .padding()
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
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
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
