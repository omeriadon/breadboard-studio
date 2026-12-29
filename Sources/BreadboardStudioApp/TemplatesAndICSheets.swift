import CircuitCore
import SwiftUI

// MARK: - Templates Gallery Sheet

public struct TemplatesSheetView: View {
    @ObservedObject var viewModel: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Starter Templates")
                        .font(.system(size: 18, weight: .bold))
                    Text("Open a ready-to-run interactive breadboard or analog circuit immediately.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)

            Divider()

            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(TemplateLibrary.all) { template in
                        TemplateCard(template: template) {
                            if viewModel.loadTemplate(template) {
                                dismiss()
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 660, height: 480)
    }
}

private struct TemplateCard: View {
    let template: CircuitTemplate
    let onSelect: () -> Void
    @State private var isHovered = false

    private var iconName: String {
        switch template.id {
        case "breadboard_led":           return "lightbulb.led.fill"
        case "raspberry_pi_breadboard":  return "memorychip.fill"
        case "rc_charging":              return "waveform.path.ecg"
        case "voltage_divider":          return "dial.medium.fill"
        case "npn_transistor_switch":    return "cpu"
        default:                         return "square.grid.3x3.fill"
        }
    }

    private var categoryColor: Color {
        switch template.category {
        case "Boards":         return Color(red: 0.14, green: 0.62, blue: 0.34)
        case "Analog":         return StudioTheme.xcodeBlue
        case "Semiconductors": return Color(red: 0.56, green: 0.34, blue: 0.90)
        default:               return Color(red: 0.94, green: 0.48, blue: 0.12)
        }
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(categoryColor.opacity(0.15))
                        Image(systemName: iconName)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(categoryColor)
                    }
                    .frame(width: 40, height: 40)

                    Spacer()

                    Text(template.category.uppercased())
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(categoryColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(categoryColor.opacity(0.14)))
                }

                Text(template.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)

                Text(template.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)

                Spacer(minLength: 0)

                HStack {
                    Spacer()
                    Text("Open Circuit →")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(StudioTheme.xcodeBlue)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isHovered ? StudioTheme.xcodeBlue : Color.primary.opacity(0.10),
                                lineWidth: isHovered ? 1.8 : 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Create Custom IC / Subcircuit Sheet

private struct PinDraft: Identifiable {
    let id: String
    let componentID: UUID
    let componentLabel: String
    let pinID: String
    var externalLabel: String
    var exposed: Bool
    var side: SubcircuitPinSide
}

public struct CreateSubcircuitSheet: View {
    @ObservedObject var viewModel: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var icName: String = "My Custom IC"
    @State private var summary: String = "Reusable subcircuit packaged from selection."
    @State private var replaceSelection: Bool = true
    @State private var pinDrafts: [PinDraft] = []

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
    }

    private var exposedCount: Int {
        pinDrafts.filter(\.exposed).count
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(StudioTheme.xcodeBlue.opacity(0.14))
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(StudioTheme.xcodeBlue)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Package as Custom IC")
                        .font(.system(size: 16, weight: .bold))
                    Text("\(viewModel.selection.componentIDs.count) selected component(s) will be encapsulated into a reusable chip.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(18)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                // Metadata
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("IC Name")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 72, alignment: .leading)
                        TextField("e.g. LED Driver, Half Adder", text: $icName)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("Summary")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 72, alignment: .leading)
                        TextField("Short description", text: $summary)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                // Exposed Pins Table
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Exposed Package Pins")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text("\(exposedCount) selected")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(StudioTheme.xcodeBlue)
                    }

                    if pinDrafts.isEmpty {
                        Text("Select one or more components on the canvas first.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding()
                    } else {
                        List($pinDrafts) { $draft in
                            HStack(spacing: 10) {
                                Toggle("", isOn: $draft.exposed)
                                    .labelsHidden()
                                    .tint(StudioTheme.xcodeBlue)

                                Text("\(draft.componentLabel).\(draft.pinID)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .leading)

                                TextField("Pin Label", text: $draft.externalLabel)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .disabled(!draft.exposed)

                                Picker("", selection: $draft.side) {
                                    Text("Left").tag(SubcircuitPinSide.left)
                                    Text("Right").tag(SubcircuitPinSide.right)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 110)
                                .controlSize(.small)
                                .disabled(!draft.exposed)
                            }
                            .padding(.vertical, 2)
                        }
                        .listStyle(.bordered)
                        .frame(height: 220)
                    }
                }

                Toggle("Replace selection with the new Custom IC instance", isOn: $replaceSelection)
                    .tint(StudioTheme.xcodeBlue)
                    .font(.system(size: 12))
            }
            .padding(18)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Custom IC") {
                    let mappings = pinDrafts.enumerated().compactMap { idx, draft -> SubcircuitPinMapping? in
                        guard draft.exposed else { return nil }
                        let cleanLabel = draft.externalLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        return SubcircuitPinMapping(
                            externalPinID: "p\(idx + 1)_\(draft.pinID)",
                            externalLabel: cleanLabel.isEmpty ? draft.pinID.uppercased() : cleanLabel,
                            internalComponentID: draft.componentID,
                            internalPinID: draft.pinID,
                            side: draft.side
                        )
                    }
                    viewModel.createSubcircuit(
                        name: icName,
                        summary: summary,
                        pinMappings: mappings,
                        replaceSelection: replaceSelection
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(StudioTheme.xcodeBlue)
                .disabled(icName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || exposedCount == 0)
            }
            .padding(14)
        }
        .frame(width: 560)
        .onAppear { populatePinDrafts() }
    }

    private func populatePinDrafts() {
        var drafts: [PinDraft] = []
        let selected = viewModel.selectedComponentsList
        for (cIdx, comp) in selected.enumerated() {
            guard let desc = viewModel.document.descriptor(for: comp.typeID) else { continue }
            for pin in desc.pins {
                let defaultSide: SubcircuitPinSide = (cIdx % 2 == 0) ? .left : .right
                drafts.append(PinDraft(
                    id: "\(comp.id.uuidString):\(pin.id)",
                    componentID: comp.id,
                    componentLabel: comp.label,
                    pinID: pin.id,
                    externalLabel: "\(comp.label)_\(pin.label)",
                    exposed: drafts.count < 8,
                    side: defaultSide
                ))
            }
        }
        pinDrafts = drafts
    }
}
