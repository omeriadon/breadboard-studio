/// The sidebar pages, named and drawn the same on the Mac, iPad and iPhone.
public enum SidebarTab: String, CaseIterable, Identifiable, Sendable {
    case components, savedParts, outline
    case properties, billOfMaterials, netlist

    public var id: String { rawValue }

    /// The leading sidebar.
    public static let library: [SidebarTab] = [.components, .savedParts, .outline]
    /// The trailing sidebar.
    public static let inspector: [SidebarTab] = [.properties, .billOfMaterials, .netlist]

    public var title: String {
        switch self {
        case .components: return "Components"
        case .savedParts: return "Saved Parts"
        case .outline: return "Outline & Connections"
        case .properties: return "Properties"
        case .billOfMaterials: return "Bill of Materials"
        case .netlist: return "SPICE Netlist"
        }
    }

    public var symbol: String {
        switch self {
        case .components: return "square.grid.2x2"
        case .savedParts: return "bookmark"
        case .outline: return "list.bullet.indent"
        case .properties: return "slider.horizontal.3"
        case .billOfMaterials: return "list.bullet.rectangle"
        case .netlist: return "doc.plaintext"
        }
    }
}
