import AppKit
import CircuitSync

/// The popover behind the toolbar's sync indicator.
@MainActor
final class LiveSyncPopoverController: NSObject, NSPopoverDelegate {
    private let manager: LiveSyncManager
    private let viewModel: StudioViewModel
    private let popover = NSPopover()
    private let content = NSViewController()
    private var timer: Timer?

    init(manager: LiveSyncManager, viewModel: StudioViewModel) {
        self.manager = manager
        self.viewModel = viewModel
        super.init()
        content.view = FlippedView()
        popover.contentViewController = content
        popover.behavior = .transient
        popover.delegate = self
    }

    func show(relativeTo view: NSView) {
        rebuild()
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        // Counters and "last received" age without any event.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    var isShown: Bool { popover.isShown }

    func close() {
        popover.close()
        popoverDidClose(Notification(name: NSPopover.didCloseNotification))
    }

    func popoverDidClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    func rebuild() {
        let status = manager.status(for: viewModel)
        let width: CGFloat = 280
        var rows: [NSView] = [
            UI.label("Live LAN Sync", size: 13, weight: .semibold),
            UI.wrapping(status.summary, size: 11),
        ]
        if let message = status.errorMessage {
            rows.append(UI.stack([
                UI.image("exclamationmark.triangle.fill", size: 12, color: .systemOrange),
                UI.wrapping(message, size: 11, color: .labelColor),
            ], spacing: 6))
        }
        if !status.peers.isEmpty {
            rows.append(UI.divider())
            rows += status.peers.map { name in
                UI.stack([UI.image("circle.fill", size: 7, color: .systemGreen), UI.label(name, size: 12)], spacing: 6)
            }
        }
        if status.isActive {
            rows.append(UI.divider())
            let counters = status.diagnostics
            func row(_ title: String, _ value: String) -> NSView {
                UI.stack([UI.label(title, size: 11, color: .secondaryLabelColor), UI.spacer(),
                          UI.label(value, size: 11, mono: true)])
            }
            rows.append(row("Round trip", status.roundTrip.map { String(format: "%.0f ms", $0 * 1000) } ?? "—"))
            rows.append(row("Last change received", status.lastReceived.map {
                "\(max(0, Int(Date().timeIntervalSince($0)))) s ago"
            } ?? "—"))
            rows.append(row("Changes sent / received", "\(counters.deltasSent) / \(counters.deltasReceived)"))
            rows.append(row("Conflicts / resyncs", "\(counters.conflictsResolved) / \(counters.resyncsTriggered)"))
        }
        if status.isEnabled {
            rows.append(UI.divider())
            let toggle = NSSwitch()
            toggle.controlSize = .small
            toggle.state = status.isPaused ? .off : .on
            toggle.target = self
            toggle.action = #selector(togglePause)
            toggle.setAccessibilityLabel("Sync this document")
            rows.append(UI.stack([UI.label("Sync this document", size: 12), UI.spacer(), toggle]))
            rows.append(UI.wrapping("Undo only reverts edits made on this Mac.", size: 10))
        }

        let column = UI.column(rows, spacing: 8, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        for row in rows { UI.fill(row, in: column) }
        column.translatesAutoresizingMaskIntoConstraints = false
        column.widthAnchor.constraint(equalToConstant: width).isActive = true

        content.view.subviews.forEach { $0.removeFromSuperview() }
        UI.pin(column, to: content.view)
        popover.contentSize = column.fittingSize
    }

    @objc private func togglePause(_ sender: NSSwitch) {
        manager.setPaused(sender.state == .off, for: viewModel)
        rebuild()
    }
}
