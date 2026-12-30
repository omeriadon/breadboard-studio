import Foundation

/// What a window is big enough to do.
public enum WorkspaceMode: Sendable, Equatable {
    case fullEditor
    case viewOnly
}

/// Mirrors SwiftUI's `UserInterfaceSizeClass`, so the policy needs no UI framework.
public enum WorkspaceSizeClass: Sendable, Equatable {
    case compact
    case regular
}

/// Chooses between editing and viewing from the window alone, never from the device model.
public enum WorkspaceEditingPolicy {
    public static let minimumEditorWidth: Double = 680
    /// Keeps a wide but short window (a large iPhone on its side) out of the editor.
    public static let minimumEditorHeight: Double = 480
    /// From this width both editor sidebars fit beside the canvas.
    public static let dualSidebarWidth: Double = 1000

    public static func mode(
        horizontalSizeClass: WorkspaceSizeClass?,
        width: Double,
        height: Double? = nil
    ) -> WorkspaceMode {
        guard horizontalSizeClass == .regular, width >= minimumEditorWidth else { return .viewOnly }
        if let height, height < minimumEditorHeight { return .viewOnly }
        return .fullEditor
    }
}
