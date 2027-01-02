import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI
import UIKit

/// A sidebar with its pages, named and drawn as on the Mac.
struct TabbedPanel: View {
    let tabs: [SidebarTab]
    @Binding var selection: SidebarTab
    @ObservedObject var model: EditorModel
    var onClose: (() -> Void)?

    /// The chosen page, or the first one when this window does not offer it.
    private var page: SidebarTab { tabs.contains(selection) ? selection : tabs[0] }

    var body: some View {
        VStack(spacing: 0) {
            GlassSegmented(
                label: "Sidebar page",
                segments: tabs.map { .init(value: $0, title: $0.title, symbol: $0.symbol) },
                selection: Binding(get: { page }, set: { selection = $0 }),
                symbolsOnly: true
            )
            .padding([.horizontal, .top], 10)
            HStack {
                Text(page.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let onClose {
                    Button("Close", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.primary)
                        .frame(width: StudioUI.touch, height: StudioUI.touch)
                        .contentShape(.rect)
                        .buttonStyle(.plain)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .frame(minHeight: StudioUI.touch)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .components: ComponentLibraryView(model: model, store: model.settings.syncedStore)
        case .savedParts: SavedPartsList(model: model, store: model.savedParts)
        case .outline: OutlineList(model: model)
        case .properties: InspectorView(model: model)
        case .billOfMaterials: BillOfMaterialsList(model: model)
        case .netlist: NetlistText(model: model)
        }
    }
}

struct EmptyNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Color.studioSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(24)
    }
}

struct SearchField: View {
    let prompt: String
    @Binding var query: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.studioSecondary)
            TextField(prompt, text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Color.studioSecondary)
                    .frame(width: StudioUI.touch, height: StudioUI.touch)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
            }
        }
        .font(.subheadline)
        .padding(.leading, 12)
        .padding(.trailing, query.isEmpty ? 12 : 2)
        .frame(minHeight: StudioUI.touch)
        .background {
            Capsule()
                .fill(Color.primary.opacity(0.07))
                .padding(.vertical, StudioUI.trim)
        }
    }
}

// MARK: - Saved Parts

private struct SavedPartsList: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var store: SavedPartsStore
    @State private var query = ""
    @State private var renaming: SavedPart?
    @State private var name = ""

    var body: some View {
        let parts = store.parts.filter {
            query.isEmpty || $0.name.localizedStandardContains(query)
                || StudioUI.plainMarkup($0.name).localizedStandardContains(query)
                || $0.summary(in: model.document).localizedStandardContains(query)
        }
        ScrollView {
            LazyVStack(spacing: 2) {
                if !store.parts.isEmpty {
                    SearchField(prompt: "Filter saved parts", query: $query)
                        .padding(.bottom, 6)
                }
                ForEach(parts, content: row)
                if store.parts.isEmpty {
                    EmptyNote(text: "No saved parts. Save one from its properties.")
                } else if parts.isEmpty {
                    EmptyNote(text: "No matches")
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .alert("Rename Saved Part", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let renaming { store.rename(id: renaming.id, to: name) }
            }
        }
    }

    private func row(_ part: SavedPart) -> some View {
        let descriptor = part.installingDefinitions(in: model.document).descriptor(for: part.typeID)
        let isSelected = model.placement == .savedPart(part)
        return HStack(spacing: 4) {
            Button {
                model.placement = isSelected ? nil : .savedPart(part)
            } label: {
                HStack(spacing: 8) {
                    if let descriptor {
                        SchematicThumbnailView(subject: .component(typeID: part.typeID, kind: descriptor.symbolKind))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        StudioUI.markupText(part.name, baseSize: 15, weight: .semibold)
                            .font(.subheadline.weight(.semibold))
                        Text(part.summary(in: model.document))
                            .font(.caption)
                            .foregroundStyle(Color.studioSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: StudioUI.touch)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!model.canEdit)
            Menu {
                Button("Rename", systemImage: "pencil") {
                    name = part.name
                    renaming = part
                }
                Button("Delete", systemImage: "trash", role: .destructive) { store.delete(id: part.id) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: StudioUI.touch, height: StudioUI.touch)
                    .contentShape(.rect)
            }
            .tint(.primary)
            .accessibilityLabel("Actions for \(StudioUI.plainMarkup(part.name))")
        }
        .padding(.leading, 6)
        .background(isSelected ? Color.studioAccent.opacity(0.18) : .clear, in: .rect(cornerRadius: StudioUI.rowRadius))
    }
}

// MARK: - Outline & Connections

private struct OutlineList: View {
    private enum Section: Hashable { case parts, connections }

    @ObservedObject var model: EditorModel
    @State private var section = Section.parts
    @State private var query = ""

    var body: some View {
        // Live voltages are refreshed by the revision.
        let _ = model.readingsRevision
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                GlassSegmented(
                    label: "Outline section",
                    segments: [.init(value: Section.parts, title: "Parts"),
                               .init(value: .connections, title: "Connections")],
                    selection: $section
                )
                SearchField(prompt: section == .parts ? "Filter parts and boards" : "Filter connections", query: $query)
                    .padding(.vertical, 6)
                if section == .parts { parts } else { connections }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder private var parts: some View {
        let groups = CircuitOutline.groups(of: model.document, matching: query)
        ForEach(groups) { group in
            heading(group.name, count: group.entries.count)
            ForEach(group.entries) { entry in
                row(
                    title: entry.title, subtitle: entry.subtitle, trailing: entry.trailing,
                    symbol: symbol(for: entry), isSelected: isSelected(entry.target)
                ) { model.select(entry.target) }
            }
        }
        if groups.isEmpty { EmptyNote(text: query.isEmpty ? "Nothing on the bench yet." : "No matches") }
    }

    @ViewBuilder private var connections: some View {
        let all = model.nets
        let nets = all.filter {
            query.isEmpty || $0.name.localizedStandardContains(query)
                || StudioUI.plainMarkup($0.name).localizedStandardContains(query)
        }
        ForEach(nets, id: \.id) { net in
            row(
                title: net.name,
                subtitle: net.pinCount == 1 ? "1 pin" : "\(net.pinCount) pins",
                trailing: model.isSimulating ? net.voltage.map { EngineeringFormatter.format($0, unit: "V") } ?? "" : "",
                symbol: "point.3.connected.trianglepath.dotted",
                isSelected: !net.wireIDs.isEmpty && net.wireIDs == model.selection.wireIDs
            ) { model.select(net: net) }
        }
        if nets.isEmpty { EmptyNote(text: all.isEmpty ? "Nothing is connected yet." : "No matches") }
    }

    private func heading(_ name: String, count: Int) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text("\(count)").monospacedDigit()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Color.studioSecondary)
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(
        title: String, subtitle: String, trailing: String, symbol: String, isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(Color.studioSecondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    StudioUI.markupText(title, baseSize: 15, weight: .medium)
                        .font(.subheadline.weight(.medium))
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(Color.studioSecondary)
                    }
                }
                Spacer(minLength: 4)
                Text(trailing)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.studioSecondary)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: StudioUI.touch)
            .background(isSelected ? Color.studioAccent.opacity(0.22) : .clear, in: .rect(cornerRadius: StudioUI.rowRadius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func isSelected(_ target: CircuitOutline.Target) -> Bool {
        let selection = model.selection
        return switch target {
        case .breadboard(let id): selection.breadboardIDs.contains(id)
        case .component(let id): selection.componentIDs.contains(id)
        case .label(let id): selection.labelIDs.contains(id)
        case .netLabel(let id): selection.netLabelIDs.contains(id)
        }
    }

    private func symbol(for entry: CircuitOutline.Entry) -> String {
        switch entry.target {
        case .breadboard: "rectangle.grid.3x2"
        case .component: "cpu"
        case .label: "textformat"
        case .netLabel: entry.netLabelStyle?.symbol ?? "tag"
        }
    }
}

// MARK: - Bill of Materials

private struct BillOfMaterialsList: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let lines = BOMLine.parse(csv: BOMExporter.exportCSV(document: model.document))
        let total = lines.reduce(0) { $0 + $1.quantity }
        // The buttons come after the list, so its rows never run under them.
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if lines.isEmpty {
                        EmptyNote(text: "No parts on the board yet.")
                    } else {
                        Text(total == 1 ? "1 part" : "\(total) parts")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.studioSecondary)
                        ForEach(lines, id: \.designators) { line in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    StudioUI.markupText(
                                        line.value.isEmpty ? line.part : "\(line.part) · \(line.value)",
                                        baseSize: 15,
                                        weight: .medium
                                    )
                                    .font(.subheadline.weight(.medium))
                                    StudioUI.markupText(line.designators, baseSize: 12)
                                        .font(.caption)
                                        .foregroundStyle(Color.studioSecondary)
                                }
                                Spacer(minLength: 0)
                                Text("×\(line.quantity)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.studioSecondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            if !lines.isEmpty {
                ExportBar(
                    name: StudioUI.plainMarkup(model.title) + " BOM",
                    formats: [("Markdown", "md", { BOMExporter.exportMarkdown(document: model.document) }),
                              ("CSV", "csv", { BOMExporter.exportCSV(document: model.document) })]
                )
            }
        }
    }
}

// MARK: - SPICE Netlist

private struct NetlistText: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let netlist = SPICEExporter.export(document: model.document)
        VStack(spacing: 0) {
            // Netlist lines never wrap.
            ScrollView([.vertical, .horizontal]) {
                Text(netlist)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .defaultScrollAnchor(.topLeading)
            ExportBar(name: StudioUI.plainMarkup(model.title), formats: [("Netlist", "cir", { netlist })])
        }
    }
}

/// Copy and share actions under a list.
private struct ExportBar: View {
    let name: String
    let formats: [(title: String, fileExtension: String, text: () -> String)]

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(formats, id: \.title) { format in
                    Button("Copy \(format.title)") { UIPasteboard.general.string = format.text() }
                }
            } label: {
                label("Copy", "doc.on.doc")
            }
            Menu {
                ForEach(formats, id: \.title) { format in
                    ShareLink(
                        item: TextFile(name: "\(name).\(format.fileExtension)", text: format.text()),
                        preview: SharePreview("\(name).\(format.fileExtension)")
                    ) { Text(format.title) }
                }
            } label: {
                label("Share", "square.and.arrow.up")
            }
        }
        .tint(.primary)
        .padding(10)
    }

    private func label(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: StudioUI.touch)
            .background(Color.primary.opacity(0.07), in: .capsule)
            .contentShape(.capsule)
    }
}

/// Text shared as a named file.
private struct TextFile: Transferable {
    let name: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { file in
            let url = URL.temporaryDirectory.appending(path: file.name.replacingOccurrences(of: "/", with: "-"))
            try file.text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
