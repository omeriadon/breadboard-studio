import CircuitCore
import Foundation
import Testing
@testable import BreadboardStudioApp
@testable import CircuitCanvas
@testable import CircuitSync

/// Delivers frames between transports when pumped, so no session is re-entered mid-send.
@MainActor
private final class Loopback {
    final class Transport: SyncTransport {
        var onEvent: ((SyncTransportEvent) -> Void)?
        unowned let hub: Loopback
        var advertisement: SyncAdvertisement?
        init(hub: Loopback) { self.hub = hub }
        func start(advertising advertisement: SyncAdvertisement) throws {
            self.advertisement = advertisement
            hub.connect(self)
        }
        func stop() {
            advertisement = nil
            hub.disconnect(self)
        }
        func send(_ frame: Data, to connection: SyncConnectionID) {
            guard let peer = hub.peers[connection]?.first(where: { $0 !== self }) else { return }
            hub.queue.append((peer, .received(connection, frame)))
        }
        func disconnect(_ connection: SyncConnectionID) { hub.peers[connection] = nil }
    }

    var transports: [Transport] = []
    var peers: [SyncConnectionID: [Transport]] = [:]
    var queue: [(Transport, SyncTransportEvent)] = []

    func make() -> Transport {
        let transport = Transport(hub: self)
        transports.append(transport)
        return transport
    }

    func connect(_ new: Transport) {
        for other in transports where other !== new && other.advertisement?.documentHash == new.advertisement?.documentHash {
            let id = SyncConnectionID()
            peers[id] = [new, other]
            queue.append((new, .connected(id)))
            queue.append((other, .connected(id)))
        }
    }

    func disconnect(_ gone: Transport) {
        for (id, pair) in peers where pair.contains(where: { $0 === gone }) {
            peers[id] = nil
            for other in pair where other !== gone { queue.append((other, .disconnected(id))) }
        }
    }

    func pump() {
        var budget = 2000
        while !queue.isEmpty, budget > 0 {
            budget -= 1
            let (transport, event) = queue.removeFirst()
            transport.onEvent?(event)
        }
        #expect(queue.isEmpty, "sync never settled: echo loop?")
    }
}

@MainActor
struct LiveSyncAndOverlayTests {
    private let hub = Loopback()
    /// Managers are owned by the window in the app; here they must outlive the test body.
    private final class Keep { var managers: [LiveSyncManager] = [] }
    private let keep = Keep()

    private func makeViewModel(_ document: CircuitDocument = CircuitDocument()) -> StudioViewModel {
        let name = "BreadboardStudio.LiveSyncTests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = StudioSettings(defaults: defaults)
        settings.showToasts = false
        return StudioViewModel(settings: settings, document: document)
    }

    private func makeManager(enabled: Bool = true) -> LiveSyncManager {
        LiveSyncManager(isEnabled: enabled) { [hub] document in
            var configuration = SyncSessionConfiguration()
            configuration.debounceInterval = 0
            configuration.usesTimers = false
            return DocumentSyncSession(
                document: document, transport: hub.make(),
                identity: StaticAccountTokenProvider(token: Data(repeating: 7, count: SyncAuth.tokenLength)),
                deviceName: "Test Mac", configuration: configuration
            )
        }
    }

    private func label(_ text: String, _ x: Int) -> CanvasLabel {
        CanvasLabel(text: text, position: GridPoint(x: x, y: 0))
    }

    private func add(_ label: CanvasLabel, to viewModel: StudioViewModel) {
        var document = viewModel.document
        document.labels.append(label)
        viewModel.applyDocumentChange(document)
    }

    private func texts(_ viewModel: StudioViewModel) -> [String] { viewModel.document.labels.map(\.text).sorted() }

    /// Two devices holding the same circuit, connected.
    private func pair() -> (LiveSyncManager, StudioViewModel, LiveSyncManager, StudioViewModel) {
        let shared = CircuitDocument(title: "Shared", labels: [label("base", 0)], id: UUID())
        let a = makeViewModel(), b = makeViewModel()
        a.replaceDocument(shared, url: nil, isSaved: false)
        b.replaceDocument(shared, url: nil, isSaved: false)
        let first = makeManager(), second = makeManager()
        keep.managers = [first, second]
        first.attach(a)
        second.attach(b)
        hub.pump()
        return (first, a, second, b)
    }

    @Test func editsReachThePeerWithoutEchoing() {
        let (first, a, second, b) = pair()
        #expect(first.status(for: a).devices.count == 1)
        add(label("from A", 2), to: a)
        hub.pump()
        #expect(texts(b) == ["base", "from A"])
        #expect(second.session(for: b)?.diagnostics.deltasSent == 0)
        #expect(first.session(for: a)?.lastRoundTrip != nil)
    }

    @Test func undoKeepsThePeersEdits() {
        let (_, a, _, b) = pair()
        add(label("mine", 2), to: a)
        hub.pump()
        add(label("theirs", 4), to: b)
        hub.pump()
        #expect(texts(a) == ["base", "mine", "theirs"])

        a.undo()
        hub.pump()
        #expect(texts(a) == ["base", "theirs"])
        #expect(texts(b) == ["base", "theirs"])
        a.redo()
        hub.pump()
        #expect(texts(b) == ["base", "mine", "theirs"])
    }

    @Test func undoDoesNotRevertAPeersChangeToTheSameThing() throws {
        let (_, a, _, b) = pair()
        let id = try #require(a.document.labels.first?.id)
        a.updateLabel(id: id, text: "A wrote")
        hub.pump()
        b.updateLabel(id: id, text: "B wrote")
        hub.pump()
        #expect(a.document.label(id: id)?.text == "B wrote")
        // The only step was overwritten by the peer, so there is nothing left to undo.
        #expect(!a.canUndo)
        a.undo()
        hub.pump()
        #expect(b.document.label(id: id)?.text == "B wrote")
    }

    @Test func pausingHoldsEditsAndResumingDeliversThem() {
        let (first, a, _, b) = pair()
        first.setPaused(true, for: a)
        hub.pump()
        add(label("offline", 2), to: a)
        hub.pump()
        #expect(texts(b) == ["base"])
        first.setPaused(false, for: a)
        hub.pump()
        #expect(texts(b) == ["base", "offline"])
    }

    @Test func disablingStopsSessionsAndBlankDocumentsNeverStartOne() {
        let manager = makeManager()
        let viewModel = makeViewModel()
        manager.attach(viewModel)
        #expect(manager.session(for: viewModel) == nil)
        add(label("first", 0), to: viewModel)
        #expect(manager.session(for: viewModel) != nil)
        #expect(viewModel.document.id != nil)
        #expect(manager.session(for: viewModel)?.documentID == viewModel.document.id)
        // Undo history adopted the identity too.
        viewModel.undo()
        #expect(manager.session(for: viewModel)?.documentID == viewModel.document.id)
        manager.setEnabled(false)
        #expect(manager.session(for: viewModel) == nil)
    }

    @Test func openingAnotherCircuitMovesToANewSession() {
        let (first, a, _, b) = pair()
        let old = first.session(for: a)
        a.replaceDocument(CircuitDocument(title: "Other", labels: [label("other", 0)]), url: nil, isSaved: false)
        hub.pump()
        #expect(first.session(for: a) !== old)
        #expect(texts(b) == ["base"])
        #expect(first.status(for: a).devices.isEmpty)
    }

    @Test func removingADeviceEmptiesTheListAndStopsItsEdits() throws {
        let (first, a, _, b) = pair()
        let device = try #require(first.status(for: a).devices.first?.id)
        #expect(first.status(for: a).isActive)
        first.remove(device, for: a)
        hub.pump()
        #expect(first.status(for: a).devices.isEmpty && !first.status(for: a).isActive)
        add(label("after", 2), to: a)
        hub.pump()
        #expect(texts(b) == ["base"])
    }

    @Test func revertingRestoresTheLastGoodVersionAsAnUndoableStep() throws {
        let (first, a, _, b) = pair()
        var offered: CircuitDocument?
        first.onUnrecoverableError = { _, lastGood in offered = lastGood }
        let good = a.document
        add(label("broken", 2), to: a)
        hub.pump()
        first.session(for: a)?.onUnrecoverableError?(good)
        #expect(!first.status(for: a).isOn)
        first.revert(a, to: try #require(offered))
        #expect(texts(a) == ["base"])
        #expect(a.canUndo)
        // Sharing again carries the reverted version to the others.
        first.setPaused(false, for: a)
        hub.pump()
        #expect(texts(b) == ["base"])
    }

    @Test func rebasingAppliesOnlyWhatChanged() {
        let keep = label("keep", 0), gone = label("gone", 2)
        var changed = label("before", 4)
        let old = CircuitDocument(title: "T", labels: [keep, gone, changed])
        var new = old
        changed.text = "after"
        new.labels = [keep, changed, label("added", 6)]
        var mine = keep
        mine.text = "my older text"
        let snapshot = CircuitDocument(title: "Old title", labels: [mine, gone, label("before", 4)])

        let result = snapshot.rebasing(from: old, to: new)
        #expect(result.title == "Old title")
        #expect(result.labels.map(\.text).contains("my older text"))
        #expect(!result.labels.contains { $0.id == gone.id })
        #expect(result.labels.contains { $0.id == changed.id && $0.text == "after" })
        #expect(result.labels.contains { $0.text == "added" })
    }

    @Test func rebasingCarriesWireBuses() {
        let old = CircuitDocument(title: "T")
        var new = old
        new.wireBuses = [WireBus(name: "D[0..1]", wireIDs: [UUID(), UUID()])]
        let snapshot = CircuitDocument(title: "T", labels: [label("mine", 0)])

        #expect(snapshot.rebasing(from: old, to: new).wireBuses == new.wireBuses)
        #expect(new.rebasing(from: new, to: old).wireBuses.isEmpty)
    }

    @Test func voltageLegendRangeAndEnergyLevels() {
        #expect(VoltageLegend.range(for: [-5.0, 2, 5]) == -5.0...5.0)
        #expect(VoltageLegend.range(for: [3.0, 9]) == 0.0...9.0)
        #expect(VoltageLegend.range(for: [Double]()) == 0.0...1.0)
        #expect(VoltageLegend.range(for: [Double.nan, .infinity]) == 0.0...1.0)
        #expect(VoltageLegend.text(-5) == "-5.0V")
        #expect(VoltageLegend.text(0.01) == "0V")
        #expect(ComponentRenderer.capacitorChargeLevel(voltage: 0) == 0)
        #expect(ComponentRenderer.capacitorChargeLevel(voltage: -5) == ComponentRenderer.capacitorChargeLevel(voltage: 5))
        #expect(ComponentRenderer.capacitorChargeLevel(voltage: 1000) <= 1)
        #expect(ComponentRenderer.inductorFieldLevel(current: 0) == 0)
        #expect(ComponentRenderer.inductorFieldLevel(current: 0.01) < ComponentRenderer.inductorFieldLevel(current: 0.1))
        #expect(ComponentRenderer.inductorFieldLevel(current: 100) == 1)
    }
}
