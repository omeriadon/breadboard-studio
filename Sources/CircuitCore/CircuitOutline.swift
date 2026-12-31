import Foundation

/// Everything on the canvas, grouped and filtered as the outline lists it.
public enum CircuitOutline {
    public enum Target: Hashable, Sendable {
        case breadboard(UUID)
        case component(UUID)
        case label(UUID)
        case netLabel(UUID)

        public var id: UUID {
            switch self {
            case .breadboard(let id), .component(let id), .label(let id), .netLabel(let id): return id
            }
        }
    }

    public struct Entry: Equatable, Identifiable, Sendable {
        public let target: Target
        public let title: String
        public var subtitle = ""
        public var trailing = ""
        /// Set for net labels, which are drawn by what they tie to.
        public var netLabelStyle: NetLabelStyle?

        public var id: Target { target }

        public func matches(_ query: String) -> Bool {
            query.isEmpty || [title, subtitle, trailing].contains { $0.localizedStandardContains(query) }
        }
    }

    public struct Group: Equatable, Identifiable, Sendable {
        public let name: String
        public let entries: [Entry]

        public var id: String { name }
    }

    /// Groups with nothing matching `query` are left out.
    public static func groups(of document: CircuitDocument, matching query: String = "") -> [Group] {
        let boards = document.breadboards.map { board in
            Entry(target: .breadboard(board.id), title: board.label, subtitle: board.kind.displayName)
        }
        let components = document.components
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            .map { component in
                let descriptor = document.descriptor(for: component.typeID)
                return Entry(
                    target: .component(component.id),
                    title: component.label,
                    subtitle: descriptor?.displayName ?? component.typeID,
                    trailing: descriptor?.valueText(for: component) ?? ""
                )
            }
        let labels = document.labels.map { label in
            Entry(target: .label(label.id), title: label.text.replacingOccurrences(of: "\n", with: " "))
        }
        let netLabels = document.netLabels
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { label in
                let style: NetLabelStyle = label.isGround ? .ground
                    : label.isGlobalPower ? .globalPower : label.style
                return Entry(
                    target: .netLabel(label.id),
                    title: label.normalizedName.isEmpty ? "?" : label.normalizedName,
                    subtitle: style.title,
                    netLabelStyle: style
                )
            }

        return [("Boards", boards), ("Components", components), ("Labels", labels), ("Net Labels", netLabels)]
            .compactMap { name, entries in
                let matches = entries.filter { $0.matches(query) }
                return matches.isEmpty ? nil : Group(name: name, entries: matches)
            }
    }
}

extension NetLabelStyle {
    public var title: String {
        switch self {
        case .local: return "Local"
        case .globalPower: return "Global Power"
        case .ground: return "Ground"
        }
    }

    public var symbol: String {
        switch self {
        case .local: return "tag"
        case .globalPower: return "bolt.fill"
        case .ground: return "arrow.down.to.line"
        }
    }
}
