import CircuitCore
import CircuitSync
import Foundation
import Testing

@MainActor
@Suite struct BasicSyncTests {
    private func roundTrip(_ change: (inout CircuitDocument) -> Void, sourceLocation: SourceLocation = #_sourceLocation) {
        let (network, mac, pad) = connectedPair()
        mac.edit(change)
        network.advance(by: 0.2)
        #expect(pad.document == mac.document, sourceLocation: sourceLocation)
        #expect(converged([mac, pad]), sourceLocation: sourceLocation)
    }

    @Test func peersAuthenticateAndReportState() {
        let (_, mac, pad) = connectedPair()
        #expect(mac.session.state == .connected(peers: [SyncPeerInfo(id: fixedID(5002), deviceName: "Device 2", deviceID: fixedID(7002))]))
        #expect(pad.events.contains { if case .peerJoined = $0 { true } else { false } })
    }

    @Test func aDeltaArrivesWithinFiftyMilliseconds() {
        let (network, mac, pad) = connectedPair()
        mac.move(1, to: 40)
        network.advance(by: 0.05)
        #expect(pad.x(1) == 40)
        #expect(mac.session.diagnostics.deltasSent == 1)
        #expect(pad.session.diagnostics.deltasReceived == 1)
    }

    @Test func addComponent() { roundTrip { $0.components.append(Fixture.component(4)) } }
    @Test func editComponent() { roundTrip { $0.components[0].properties["resistance"] = .int(470) } }
    @Test func deleteComponent() { roundTrip { $0.removeComponents(ids: [fixedID(1)]) } }
    @Test func addWire() { roundTrip { $0.wires.append(Fixture.wire(12, from: 1, to: 3)) } }
    @Test func editWire() { roundTrip { $0.wires[0].waypoints = [GridPoint(x: 3, y: 4)] } }
    @Test func deleteWire() { roundTrip { $0.removeWires(ids: [fixedID(10)]) } }
    @Test func addBreadboard() { roundTrip { $0.breadboards.append(Fixture.board(101)) } }
    @Test func editBreadboard() { roundTrip { $0.breadboards[0].position = GridPoint(x: 9, y: 9) } }
    @Test func deleteBreadboard() { roundTrip { $0.removeBreadboards(ids: [fixedID(100)]) } }
    @Test func labelsAddEditDelete() {
        let (network, mac, pad) = connectedPair()
        mac.edit { $0.labels = [CanvasLabel(id: fixedID(20), text: "in", position: .zero)] }
        network.advance(by: 0.2)
        #expect(pad.document.labels.first?.text == "in")
        pad.edit { $0.labels[0].text = "out" }
        network.advance(by: 0.2)
        #expect(mac.document.labels.first?.text == "out")
        mac.edit { $0.labels = [] }
        network.advance(by: 0.2)
        #expect(pad.document.labels.isEmpty)
    }
    @Test func netLabels() { roundTrip { $0.netLabels = [NetLabel(id: fixedID(21), name: "VCC", position: .zero)] } }
    @Test func pcbFootprints() {
        roundTrip {
            $0.pcbFootprints = [PCBFootprintPlacement(
                id: fixedID(22), componentID: fixedID(1), footprintID: "0805",
                positionMM: PCBPointMM(x: 1.25, y: 2.5), pads: [])]
        }
    }
    @Test func pcbBoardsTracesAndVias() {
        roundTrip {
            $0.pcbBoards = [PCBBoardInstance(id: fixedID(23), label: "P1", position: .zero, size: GridSize(width: 10, height: 10))]
            $0.pcbTraces = [PCBTrace(id: fixedID(24), layer: .frontCopper, points: [.zero, GridPoint(x: 1, y: 0)])]
            $0.pcbVias = [PCBVia(id: fixedID(25), position: .zero)]
        }
    }
    @Test func customICs() {
        roundTrip {
            $0.subcircuits = [SubcircuitDefinition(
                id: fixedID(26), name: "Half Adder", components: [Fixture.component(50)], wires: [], pinMappings: [])]
        }
    }
    @Test func titleAndNotes() {
        roundTrip {
            $0.title = "Renamed"
            $0.notes = "hello"
        }
    }

    @Test func arrayOrderSurvivesInsertsAndReorders() {
        let (network, mac, pad) = connectedPair()
        mac.edit { $0.components.insert(Fixture.component(4), at: 1) }
        network.advance(by: 0.2)
        #expect(pad.document.components.map(\.label) == ["R1", "R4", "R2", "R3"])
        mac.edit { $0.components.append($0.components.removeFirst()) }
        network.advance(by: 0.2)
        #expect(pad.document.components.map(\.label) == ["R4", "R2", "R3", "R1"])
        #expect(converged([mac, pad]))
    }

    @Test func unchangedDocumentSendsNothing() {
        let (network, mac, _) = connectedPair()
        mac.edit { _ in }
        network.advance(by: 0.2)
        #expect(mac.session.diagnostics.deltasSent == 0)
    }

    @Test func stopRemovesThePeer() {
        let (network, mac, pad) = connectedPair()
        mac.session.stop()
        network.advance(by: 0.1)
        #expect(mac.session.state == .stopped)
        #expect(pad.session.state == .searching)
        #expect(pad.events.contains { if case .peerLeft = $0 { true } else { false } })
    }

    @Test func documentWithoutIdentityReportsAnError() {
        var document = Fixture.document()
        document.id = nil
        let network = MockSyncNetwork()
        let peer = Peer(1, on: network, document: document)
        #expect(peer.session.state == .error(.missingDocumentID))
    }
}
