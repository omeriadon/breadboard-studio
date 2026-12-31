import AppKit
import CircuitSync

/// The Live Share popover: on or off, who is connected, and who is asking.
@MainActor
final class LiveSyncPopoverController: NSObject, NSPopoverDelegate {
    private let manager: LiveSyncManager
    private let viewModel: StudioViewModel
    private let popover = NSPopover()
    private let content = NSViewController()
    private var showsNearby = false
    /// What the visible buttons refer to.
    private var listed: [NearbyPeer] = []
    private var devices: [LiveShareDevice] = []
    private var requests: [LiveShareRequest] = []

    init(manager: LiveSyncManager, viewModel: StudioViewModel) {
        self.manager = manager
        self.viewModel = viewModel
        super.init()
        content.view = FlippedView()
        popover.contentViewController = content
        popover.behavior = .transient
        popover.delegate = self
    }

    func show(from item: NSToolbarItem?, fallback: NSView) {
        rebuild()
        if let item, item.toolbar?.isVisible == true {
            popover.show(relativeTo: item)
        } else {
            let top = NSRect(x: fallback.bounds.midX, y: fallback.bounds.maxY - 1, width: 1, height: 1)
            popover.show(relativeTo: top, of: fallback, preferredEdge: .minY)
        }
    }

    var isShown: Bool { popover.isShown }

    func close() {
        popover.close()
        popoverDidClose(Notification(name: NSPopover.didCloseNotification))
    }

    func popoverDidClose(_ notification: Notification) {
        showsNearby = false
        manager.endBrowsing()
    }

    func rebuild() {
        let column = makeContent()
        content.view.subviews.forEach { $0.removeFromSuperview() }
        UI.pin(column, to: content.view)
        popover.contentSize = column.fittingSize
    }

    /// The popover's whole content, at its final width.
    func makeContent() -> NSView {
        let status = manager.status(for: viewModel)
        devices = status.devices
        requests = status.requests

        let toggle = NSSwitch()
        toggle.controlSize = .small
        toggle.state = status.isOn ? .on : .off
        toggle.target = self
        toggle.action = #selector(toggleSharing)
        toggle.setAccessibilityLabel("Live Share")
        var rows: [NSView] = [
            UI.stack([UI.label("Live Share", size: 13, weight: .semibold), UI.spacer(), toggle]),
        ]
        if status.isOn {
            if let message = status.errorMessage {
                rows.append(UI.wrapping(message, size: 11, color: .labelColor))
            }
            if !requests.isEmpty {
                rows.append(UI.divider())
                rows.append(header("Wants to Join"))
                rows += requests.enumerated().map { requestRow($0.element, at: $0.offset) }
            }
            if !devices.isEmpty {
                rows.append(UI.divider())
                rows += devices.enumerated().map { deviceRow($0.element, at: $0.offset) }
            }
            rows.append(UI.divider())
            rows += joinRows()
        }

        let column = UI.column(rows, spacing: 8, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        for row in rows { UI.fill(row, in: column) }
        column.translatesAutoresizingMaskIntoConstraints = false
        column.widthAnchor.constraint(equalToConstant: 280).isActive = true
        return column
    }

    private func header(_ title: String) -> NSView {
        UI.label(title, size: 11, weight: .semibold, color: .secondaryLabelColor)
    }

    private func name(_ text: String) -> NSTextField {
        // Wraps rather than truncates: the end of a name is what tells two devices apart.
        let label = UI.wrapping(text, size: 12, color: .labelColor)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func requestRow(_ request: LiveShareRequest, at index: Int) -> NSView {
        let decline = button("Decline", action: #selector(declineRequest))
        let allow = button("Allow", action: #selector(allowRequest))
        decline.tag = index
        allow.tag = index
        return UI.column([name(request.name), UI.stack([UI.spacer(), decline, allow], spacing: 6)], spacing: 4)
    }

    private func deviceRow(_ device: LiveShareDevice, at index: Int) -> NSView {
        let remove = NSButton(
            image: StudioTheme.symbol("xmark.circle.fill", size: 13, description: "Remove \(device.name)"),
            target: self, action: #selector(removeDevice))
        remove.isBordered = false
        remove.contentTintColor = .secondaryLabelColor
        remove.tag = index
        remove.toolTip = "Remove"
        remove.setAccessibilityLabel("Remove \(device.name)")
        return UI.stack([name(device.name), UI.spacer(), remove], spacing: 6)
    }

    private func joinRows() -> [NSView] {
        let join = button(showsNearby ? "Hide Nearby" : "Join a Circuit…", action: #selector(toggleNearby))
        var rows: [NSView] = [UI.stack([join, UI.spacer()])]
        guard showsNearby else { return rows }
        let connected = Set(devices.map(\.id))
        listed = manager.nearbyDevices.filter { !connected.contains($0.deviceID) }
        if let message = manager.browsingError {
            rows.append(UI.wrapping(message, size: 11, color: .labelColor))
        } else if listed.isEmpty {
            rows.append(UI.wrapping("Searching…", size: 11))
        }
        let names = DeviceIdentity.disambiguated(listed.map { ($0.deviceID, $0.deviceName) })
        rows += listed.enumerated().map {
            nearbyRow($0.element, named: names[$0.element.deviceID] ?? $0.element.deviceName, at: $0.offset)
        }
        return rows
    }

    private func nearbyRow(_ peer: NearbyPeer, named deviceName: String, at index: Int) -> NSView {
        let names = UI.column([
            name(deviceName.isEmpty ? "Device" : deviceName),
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
        case .failed(peer.peerID, let error):
            detail = error.joinMessage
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

    @objc private func toggleSharing(_ sender: NSSwitch) {
        if sender.state == .on {
            viewModel.settings.liveLANSync = true
            manager.setEnabled(true)
            manager.setPaused(false, for: viewModel)
        } else {
            manager.setPaused(true, for: viewModel)
        }
        rebuild()
    }

    @objc private func allowRequest(_ sender: NSButton) { answer(sender.tag, allow: true) }
    @objc private func declineRequest(_ sender: NSButton) { answer(sender.tag, allow: false) }

    private func answer(_ index: Int, allow: Bool) {
        guard requests.indices.contains(index) else { return }
        manager.answer(requests[index].id, allow: allow, for: viewModel)
        rebuild()
    }

    @objc private func removeDevice(_ sender: NSButton) {
        guard devices.indices.contains(sender.tag) else { return }
        manager.remove(devices[sender.tag].id, for: viewModel)
        rebuild()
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
}
