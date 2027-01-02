import Foundation

/// What a window lets someone do with the circuit.
public enum WorkspaceMode: Sendable, Equatable {
    case fullEditor
    /// Watching and simulating: only switches and knobs change the circuit.
    case viewOnly
}

/// Every window edits, whatever its size, unless the device is set up as a monitor. The sizes
/// only decide where the controls go.
public enum WorkspaceEditingPolicy {
    /// Where a device keeps whether it is in Monitor mode, across circuits and launches. It is
    /// never synced: a phone can be a monitor while an iPad edits.
    public static let monitorOnlyKey = "studio.monitorOnly"

    /// From this size a window has room for a sidebar beside the canvas.
    public static let sidebarWidth: Double = 680
    public static let sidebarHeight: Double = 480
    /// From this width both sidebars fit beside the canvas.
    public static let dualSidebarWidth: Double = 1000

    public static func mode(monitorOnly: Bool) -> WorkspaceMode {
        monitorOnly ? .viewOnly : .fullEditor
    }

    public static func fitsSidebar(width: Double, height: Double) -> Bool {
        width >= sidebarWidth && height >= sidebarHeight
    }

    /// How far apart neighbouring holes must be on screen, in points, for a finger to pick one.
    public static let fingerPitch: Double = 16
    /// The spacing to zoom to when they are closer than that.
    public static let comfortablePitch: Double = 30
}
