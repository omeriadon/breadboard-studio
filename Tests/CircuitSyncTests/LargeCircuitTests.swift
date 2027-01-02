import CircuitCore
import CircuitSync
import Foundation
import Testing

@MainActor
@Suite(.serialized) struct LargeCircuitTests {
    /// 2,000 parts, each wired to the next.
    static func document() -> CircuitDocument {
        var document = Fixture.document()
        document.components = (1...2_000).map { Fixture.component($0) }
        document.wires = (1..<2_000).map { Fixture.wire(10_000 + $0, from: $0, to: $0 + 1) }
        return document
    }

    @Test func twoThousandParts() {
        let clock = ContinuousClock()
        let network = MockSyncNetwork()
        let mac = Peer(1, on: network, document: Self.document())
        let pad = Peer(2, on: network, document: Self.document())
        let connect = clock.measure {
            network.advance(upTo: 10) { mac.joined == 1 && pad.joined == 1 }
            expectConvergence(network, [mac, pad])
        }
        let full = network.log.filter { $0.type == .fullState }.map(\.data.count).max() ?? 0
        let sent = network.log.count
        let edit = clock.measure {
            for step in 1...20 {
                mac.move(step, to: 5_000 + step)
                network.advance(by: 0.05)
            }
            expectConvergence(network, [mac, pad])
        }
        let delta = network.log.dropFirst(sent).filter { $0.type == .delta }.map(\.data.count).max() ?? 0
        print("2000 parts: connect \(connect), 20 edits \(edit), full state \(full) bytes, one-part delta \(delta) bytes")
        #expect(pad.x(20) == 5_020)
    }
}
