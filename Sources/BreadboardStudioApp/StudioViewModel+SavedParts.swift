import CircuitCanvas
import CircuitCore
import Foundation

extension StudioViewModel {
    /// Saves a part on the board with its settings, and shows it ready to be named.
    func savePart(componentID: UUID) {
        guard let component = document.component(id: componentID),
              let descriptor = document.descriptor(for: component.typeID) else { return }
        let value = descriptor.valueText(for: component)
        let name = value.isEmpty ? descriptor.displayName : "\(descriptor.displayName) \(value)"
        let saved = savedParts.add(SavedPart(name: name, component: component, in: document))
        onShowSavedPart?(saved.id)
        showToast("Saved \(saved.name)")
    }

    /// A click in the library: straight onto the board, or following the pointer when the
    /// user picks the holes.
    func placeSavedPart(_ part: SavedPart) {
        if !settings.allowFreeFormPlacement {
            canvasController.beginInteractivePlacement(part: part)
            return
        }
        let installed = part.installingDefinitions(in: document)
        guard let descriptor = installed.descriptor(for: part.typeID) else { return }
        addSavedPart(part, at: freePlacementPoint(for: localBounds(of: descriptor)))
    }

    /// Places `part` as one undo step, bringing its definitions with it.
    func addSavedPart(_ part: SavedPart, at position: GridPoint, rotation: Rotation? = nil) {
        var updated = part.installingDefinitions(in: document)
        guard let descriptor = updated.descriptor(for: part.typeID) else { return }
        let instance = part.instance(
            label: updated.nextLabel(forPrefix: descriptor.shortPrefix), position: position, rotation: rotation
        )
        updated.components.append(instance)
        applyDocumentChange(updated, recordUndo: true)
        selection = CanvasSelection(componentIDs: [instance.id])
        noteLastPlacement(instance)
        showToast("Added \(part.name) (\(instance.label))")
    }
}
