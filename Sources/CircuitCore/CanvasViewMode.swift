import Foundation

/// The three ways of looking at one circuit.
public enum CanvasViewMode: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case breadboard
    case schematic
    case pcb

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .breadboard: return "Breadboard"
        case .schematic: return "Schematic"
        case .pcb: return "PCB"
        }
    }
}
