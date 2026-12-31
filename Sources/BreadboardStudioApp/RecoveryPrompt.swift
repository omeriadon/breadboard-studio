import AppKit
import CircuitCore

/// Offers the unsaved work a crash left behind.
@MainActor
enum RecoveryPrompt {
    /// - Parameter restore: opens one circuit and returns whether it is now safely held elsewhere.
    static func offer(from store: RecoveryStore = .standard, restore: (RecoveryRecord) -> Bool) {
        let records = store.orphans { pid in
            // Another copy of the app may still be working on its own.
            pid == ProcessInfo.processInfo.processIdentifier
                || NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } == true
                || kill(pid, 0) == 0
        }
        guard !records.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = records.count == 1
            ? "Recover “\(records[0].title)”?"
            : "Recover \(records.count) unsaved circuits?"
        alert.informativeText = "Breadboard Studio closed before this work was saved."
        alert.addButton(withTitle: "Recover")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            for record in records where restore(record) { store.remove(record.id) }
        case .alertThirdButtonReturn:
            records.forEach { store.remove($0.id) }
        default:
            break
        }
    }
}
