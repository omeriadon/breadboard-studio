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
    private var showsNearby = false
    /// The devices the visible buttons refer to.
    private var listed: [NearbyPeer] = []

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
            MainActor.assumeIsolated {
                // Replacing a button under a held mouse would swallow the click.
                if NSEvent.pressedMouseButtons == 0 { self?.rebuild() }
            }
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
        showsNearby = false
        manager.endBrowsing()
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

        if status.isEnabled {
            rows.append(UI.divider())
            rows += joinRows(status)
        }

        let column = UI.column(rows, spacing: 8, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        for row in rows { UI.fill(row, in: column) }
        column.translatesAutoresizingMaskIntoConstraints = false
        column.widthAnchor.constraint(equalToConstant: width).isActive = true

        content.view.subviews.forEach { $0.removeFromSuperview() }
        UI.pin(column, to: content.view)
        popover.contentSize = column.fittingSize
    }

    private func joinRows(_ status: LiveSyncStatus) -> [NSView] {
        var rows: [NSView] = []
        let join = button(showsNearby ? "Hide Nearby" : "Join Network…", action: #selector(toggleNearby))
        join.image = StudioTheme.symbol("person.2.wave.2", size: 12)
        join.imagePosition = .imageLeading
        rows.append(join)

        if showsNearby {
            rows.append(UI.stack([
                UI.image("wifi", size: 11),
                UI.label("Nearby on Local Network", size: 11, weight: .semibold, color: .secondaryLabelColor),
            ], spacing: 5))
            let connected = Set(manager.session(for: viewModel)?.peers.map(\.id) ?? [])
            listed = manager.nearbyDevices.filter { !connected.contains($0.peerID) }
            if let message = manager.browsingError {
                rows.append(UI.wrapping(message, size: 11, color: .labelColor))
            } else if listed.isEmpty {
                rows.append(UI.wrapping("Searching… The other device needs a circuit open and Allow Nearby Requests on.", size: 10.5))
            }
            rows += listed.enumerated().map { nearbyRow($0.element, at: $0.offset) }
        }

        if !status.isGuest {
            let toggle = NSSwitch()
            toggle.controlSize = .small
            toggle.state = status.allowsRequests ? .on : .off
            toggle.target = self
            toggle.action = #selector(toggleRequests)
            toggle.setAccessibilityLabel("Allow Nearby Requests")
            rows.append(UI.stack([UI.label("Allow Nearby Requests", size: 12), UI.spacer(), toggle]))
            rows.append(UI.wrapping("Others on this network can see this circuit’s name and ask to join.", size: 10))
        }
        return rows
    }

    private func nearbyRow(_ peer: NearbyPeer, at index: Int) -> NSView {
        let names = UI.column([
            UI.label(peer.deviceName.isEmpty ? "Unnamed device" : peer.deviceName, size: 12),
            UI.label(peer.documentTitle ?? "Untitled circuit", size: 10, color: .secondaryLabelColor),
        ], spacing: 1)
        var trailing: [NSView] = []
        var detail: String?
        let ask = button("Request to Join", action: #selector(requestJoin))
        ask.tag = index
        switch manager.joinStatus {
        case .waiting(peer.peerID):
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            trailing = [spinner, button("Cancel", action: #selector(cancelJoin))]
            detail = "Waiting for approval…"
        case .failed(peer.peerID, let error):
            if case .joinDenied = error { detail = "Declined" } else { detail = error.userMessage }
            trailing = [ask]
        case .waiting:
            ask.isEnabled = false
            trailing = [ask]
        default:
            trailing = [ask]
        }
        let row = UI.stack([names, UI.spacer()] + trailing, spacing: 6)
        guard let detail else { return row }
        return UI.column([row, UI.wrapping(detail, size: 10.5)], spacing: 3)
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return button
    }

    @objc private func toggleNearby() {
        showsNearby.toggle()
        if showsNearby { manager.beginBrowsing() } else { manager.endBrowsing() }
        rebuild()
    }

    @objc private func requestJoin(_ sender: NSButton) {
        guard listed.indices.contains(sender.tag) else { return }
        manager.requestToJoin(listed[sender.tag])
        rebuild()
    }

    @objc private func cancelJoin() {
        manager.cancelJoinRequest()
        rebuild()
    }

    @objc private func toggleRequests(_ sender: NSSwitch) {
        manager.setAllowsNearbyRequests(sender.state == .on, for: viewModel)
        rebuild()
    }

    @objc private func togglePause(_ sender: NSSwitch) {
        manager.setPaused(sender.state == .off, for: viewModel)
        rebuild()
    }
}
