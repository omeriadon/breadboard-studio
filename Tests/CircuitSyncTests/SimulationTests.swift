import CircuitCore
import CircuitSync
import Foundation
import Testing

/// Two to six devices, and sometimes guests, editing, undoing and coming and going on a bad network. One seed decides
/// everything that happens, so a failing run replays exactly: run the suite with its number.
@MainActor
final class Simulation {
    /// One change to one thing, by one device.
    struct Write {
        var device: Int
        var key: String
        var value: String
        var at: Int
        /// Someone saw it and changed it again, which is not losing it.
        var superseded = false
    }

    @MainActor
    final class Device {
        let number: Int
        unowned let world: Simulation
        var transport: MockTransport
        var session: DocumentSyncSession!
        var document: CircuitDocument
        var history = CircuitHistory()
        let states = MemorySyncStateStore()
        var asleep = false
        var away = false
        private var launches = 0
        private var editing = false
        /// Someone else's device, let into the first one's circuit.
        let isGuest: Bool

        init(_ number: Int, in world: Simulation, isGuest: Bool = false) {
            self.number = number
            self.world = world
            self.isGuest = isGuest
            transport = world.network.makeTransport()
            document = isGuest ? CircuitDocument(id: fixedID(1234 + number)) : Fixture.document()
            launch()
        }

        func launch() {
            launches += 1
            var configuration = SyncSessionConfiguration()
            configuration.usesTimers = false
            configuration.heartbeatInterval = 0.3
            configuration.staleTimeout = 2.5
            configuration.handshakeRetryInterval = 0.15
            configuration.gapGracePeriod = 0.06
            configuration.resyncRetryInterval = 0.3
            session = DocumentSyncSession(
                document: document, transport: transport,
                identity: StaticAccountTokenProvider(token: isGuest ? otherAccountToken : accountToken),
                peerID: fixedID(5000 + number * 100 + launches), deviceName: "Device \(number)",
                deviceID: fixedID(7000 + number), stateStore: states, configuration: configuration,
                now: { [unowned world] in world.network.time })
            session.onRemoteDocumentApplied = { [unowned self] merged in receive(merged) }
            session.onSyncEvent = { [unowned self] event in
                guard case .editReplaced(let key) = event, let name = Simulation.name(key) else { return }
                world.notices.append((number, name, world.clock))
                if name == "part/00000000-0000-4000-8000-000000000003" { print("TRACE NOTICE d\(number) t\(world.clock)") }
            }
            session.onUnrecoverableError = { [unowned self] _ in world.gaveUp.append(number) }
            world.network.attach(session)
            session.start()
        }

        /// What the app does with another device's edits.
        private func receive(_ merged: CircuitDocument) {
            if !editing {
                let before = document
                history.rewrite(current: merged) { $0.rebasing(from: before, to: merged) }
            }
            document = merged
            session.localDocumentDidChange(merged)
        }

        private func commit(_ updated: CircuitDocument, restoring: Bool) {
            let old = document
            document = updated
            editing = true
            session.localDocumentDidChange(updated, restoring: restoring)
            editing = false
            // What really changed: sync turns down the parts of an undo that aren't this device's.
            if restoring { world.checkUndo(from: old, to: document, by: number) }
            // A wire coming into view because its part is back wasn't drawn again here.
            world.record(from: old, to: document, by: number) { key in
                guard key.hasPrefix("wire/"), old.wires.allSatisfy({ "wire/\($0.id.uuidString)" != key }),
                      let id = UUID(uuidString: String(key.dropFirst(5))) else { return true }
                return session.syncState.record(for: SyncKey(.wires, id))?.stamp.peerID == session.peerID
            }
        }

        func edit(_ change: (inout CircuitDocument) -> Void) {
            var updated = document
            change(&updated)
            guard updated != document else { return }
            history.recordSnapshot(document)
            commit(updated, restoring: false)
        }

        func undo(redo: Bool) {
            guard let next = redo ? history.redo(current: document) : history.undo(current: document) else { return }
            commit(next, restoring: true)
        }

        func relaunch() {
            session.stop()
            print("TRACE RELAUNCH d\(number) t\(world.clock) saved=\(states.state(for: document) != nil) same=\(document == session.document) asleep=\(asleep)")
            world.network.detach(session)
            session.onRemoteDocumentApplied = nil
            transport = world.network.makeTransport()
            history = CircuitHistory()
            launch()
        }
    }

    let network: MockSyncNetwork
    private var random: SeededGenerator
    private(set) var devices: [Device] = []
    fileprivate(set) var writes: [Write] = []
    fileprivate var notices: [(device: Int, key: String, at: Int)] = []
    fileprivate(set) var clock = 0
    var gaveUp: [Int] = []
    private(set) var undoViolations: [String] = []
    private var tokens = 100
    private var nextPart = 100

    /// - Parameter guests: how many more devices belong to other people.
    init(seed: UInt64, guests: Int = 0) {
        network = MockSyncNetwork(seed: seed)
        random = SeededGenerator(seed: seed &* 31 &+ 7)
        let count = 2 + Int(seed % 5)
        devices = (1...count).map { Device($0, in: self) }
        network.advance(upTo: 10) { devices.allSatisfy { $0.session.peers.count == count - 1 } }
        guard guests > 0 else { return }
        let host = devices[0]
        host.session.onIncomingJoinRequest = { _, respond in respond(true) }
        for number in (count + 1)...(count + guests) {
            let guest = Device(number, in: self, isGuest: true)
            devices.append(guest)
            network.advance(by: 0.2)
            if let seen = guest.session.nearbyPeers.first(where: { $0.peerID == host.session.peerID }) {
                guest.session.requestToJoin(peer: seen)
            }
            network.advance(upTo: 5) { guest.session.joinStatus == .joined(host.session.peerID) }
        }
    }

    /// A guest is let in until the host or the guest quits, so neither relaunches here.
    private var mayRelaunch: (Device) -> Bool {
        let hasGuests = devices.contains { $0.isGuest }
        let host = devices[0]
        return { !hasGuests || (!$0.isGuest && $0 !== host) }
    }

    static func name(_ key: SyncKey) -> String? {
        switch key.collection {
        case .components: "part/\(key.id)"
        case .wires: "wire/\(key.id)"
        case .scalar: key.id == "title" ? "title" : nil
        case .schematicPositions: "schematic/\(key.id)"
        default: nil
        }
    }

    static func values(_ document: CircuitDocument) -> [String: String] {
        var result = ["title": document.title]
        for part in document.components { result["part/\(part.id.uuidString)"] = "\(part.position.x)" }
        for wire in document.wires { result["wire/\(wire.id.uuidString)"] = "there" }
        for (id, point) in document.schematicPositions { result["schematic/\(id)"] = "\(point.x)" }
        return result
    }

    fileprivate func record(
        from old: CircuitDocument, to new: CircuitDocument, by device: Int, written: (String) -> Bool
    ) {
        let before = Self.values(old), after = Self.values(new)
        clock += 1
        for key in Set(before.keys).union(after.keys).sorted() where before[key] != after[key] && written(key) {
            let seen = before[key] ?? "none"
            for index in writes.indices where writes[index].key == key && writes[index].value == seen {
                writes[index].superseded = true
            }
            if key == "part/00000000-0000-4000-8000-000000000003" { print("TRACE WRITE t\(clock) d\(device) \(before[key] ?? "none") -> \(after[key] ?? "none")") }
            writes.append(Write(device: device, key: key, value: after[key] ?? "none", at: clock))
        }
    }

    /// Undo may only change what this device itself last made that way.
    fileprivate func checkUndo(from old: CircuitDocument, to new: CircuitDocument, by device: Int) {
        let before = Self.values(old), after = Self.values(new)
        for key in Set(before.keys).union(after.keys).sorted() where before[key] != after[key] {
            let value = before[key] ?? "none"
            // A wire coming into view again, because its part is back, undoes nobody's work.
            if value == "none", key.hasPrefix("wire/") { continue }
            let mine = writes.contains { $0.device == device && $0.key == key && $0.value == value }
            if !mine { undoViolations.append("device \(device) undid \(key) = \(value)") }
        }
    }

    private func pick(_ count: Int) -> Int { Int.random(in: 0..<count, using: &random) }

    private func randomEdit(_ device: Device) {
        tokens += 1
        let token = tokens
        let parts = device.document.components.map(\.id)
        let wires = device.document.wires.map(\.id)
        let part = parts.isEmpty ? nil : parts[pick(parts.count)]
        switch pick(10) {
        case 0, 1:
            device.edit { document in
                guard let i = document.components.firstIndex(where: { $0.id == part }) else { return }
                document.components[i].position.x = token
            }
        case 2: if let part, parts.count > 2 { device.edit { $0.removeComponents(ids: [part]) } }
        case 3:
            nextPart += 1
            let added = Fixture.component(nextPart, x: token)
            device.edit { $0.components.append(added) }
        case 4:
            guard let part, parts.count > 1 else { return }
            let other = parts[pick(parts.count)]
            let wire = Wire(id: fixedID(20_000 + token), start: .componentPin(componentID: part, pinID: "a"),
                            end: .componentPin(componentID: other, pinID: "b"))
            device.edit { $0.wires.append(wire) }
        case 5: if !wires.isEmpty { let id = wires[pick(wires.count)]; device.edit { $0.removeWires(ids: [id]) } }
        case 6: device.edit { $0.title = "Title \(token)" }
        case 7: if let part { device.edit { $0.schematicPositions[part.uuidString] = GridPoint(x: token, y: 0) } }
        case 8: device.undo(redo: false)
        default: device.undo(redo: true)
        }
    }

    private func partitionSleepers() {
        network.heal()
        for device in devices where device.asleep { network.isolate(device.transport) }
    }

    private func randomTrouble() {
        let device = devices[pick(devices.count)]
        switch pick(8) {
        case 0: network.isolate(device.transport)
        case 1, 2: partitionSleepers()
        case 3:
            guard !device.asleep, !device.away else { return }
            device.asleep = true
            network.detach(device.session)
            network.isolate(device.transport)
        case 4:
            guard device.asleep else { return }
            device.asleep = false
            network.attach(device.session)
            partitionSleepers()
        case 5:
            guard !device.asleep, !device.away, mayRelaunch(device) else { return }
            device.away = true
            device.session.stop()
        case 6:
            guard device.away else { return }
            device.away = false
            device.session.start()
        default:
            guard !device.asleep, !device.away, mayRelaunch(device) else { return }
            device.relaunch()
            partitionSleepers()
        }
    }

    func trace(_ id: String, _ what: String) {
        guard ProcessInfo.processInfo.environment["SYNC_ONE"] != nil else { return }
        for d in devices {
            let key = SyncKey(id.hasPrefix("wire") ? .wires : .components, UUID(uuidString: String(id.dropFirst(5)))!)
            let r = d.session.syncState.record(for: key)
            let shown = Self.values(d.document)[id] ?? "none"
            print("TRACE \(id) t\(clock) \(what) d\(d.number) shown=\(shown) rec=\(r.map { "\($0.stamp.lamport)/\($0.stamp.peerID.uuidString.suffix(4))\($0.stamp.isRestore == true ? "R" : "") del=\($0.isDeleted) h=\($0.history?.map { "\($0.key.suffix(4)):\($0.value)" } ?? [])" } ?? "-")")
        }
    }

    func run(steps: Int) {
        network.chaos = Chaos(latency: 0.005, jitter: 0.02, drop: 0.08, duplicate: 0.1, reorder: 0.15,
                              corrupt: 0.03, truncate: 0.03, disconnect: 0.02)
        for _ in 0..<steps {
            let device = devices[pick(devices.count)]
            if !device.asleep { randomEdit(device) }
            if pick(6) == 0 { randomTrouble() }
            network.advance(by: Double(pick(8)) * 0.02)
            trace("part/00000000-0000-4000-8000-000000000003", "step")
        }
        network.chaos = .calm
        for device in devices {
            if device.asleep {
                device.asleep = false
                network.attach(device.session)
            }
            if device.away {
                device.away = false
                device.session.start()
            }
        }
        network.heal()
        network.advance(by: 0.5)
        network.advance(upTo: 60) { converged }
        network.advance(by: 2)
        trace("part/00000000-0000-4000-8000-000000000003", "end")
    }

    var converged: Bool {
        let first = devices[0]
        return devices.allSatisfy {
            $0.session.stateDigest == first.session.stateDigest && $0.document == first.document
                && $0.document == $0.session.document
        }
    }

    /// Changes that are gone without anyone having seen them and without their author being told.
    var silentLosses: [String] {
        let final = Self.values(devices[0].document)
        return writes.filter { write in
            !write.superseded && (final[write.key] ?? "none") != write.value
                && !notices.contains { $0.device == write.device && $0.key == write.key && $0.at >= write.at }
        }.map { "device \($0.device) \($0.key) = \($0.value), now \(final[$0.key] ?? "none")" }
    }
}

@MainActor
@Suite struct SimulationTests {
    nonisolated static let seeds: [UInt64] = ProcessInfo.processInfo.environment["SYNC_ONE"].flatMap { UInt64($0) }.map { [$0] } ?? ProcessInfo.processInfo.environment["SYNC_SEEDS"]
        .flatMap { UInt64($0) }.map { Array(1...$0) } ?? Array(1...60)

    @Test(arguments: seeds)
    func everyDeviceEndsWithTheSameCircuitAndNothingVanishesSilently(seed: UInt64) {
        let world = Simulation(seed: seed)
        world.run(steps: 80)
        #expect(world.converged, "seed \(seed)")
        #expect(world.gaveUp.isEmpty, "seed \(seed)")
        #expect(world.silentLosses == [], "seed \(seed)")
        #expect(world.undoViolations == [], "seed \(seed)")
    }

    @Test(arguments: seeds)
    func guestsEndWithTheHostsCircuitToo(seed: UInt64) {
        let world = Simulation(seed: seed, guests: 1 + Int(seed % 2))
        world.run(steps: 60)
        #expect(world.converged, "seed \(seed)")
        #expect(world.devices.filter(\.isGuest).allSatisfy { $0.session.isGuest }, "seed \(seed)")
        #expect(world.gaveUp.isEmpty, "seed \(seed)")
        #expect(world.silentLosses == [], "seed \(seed)")
        #expect(world.undoViolations == [], "seed \(seed)")
    }

    @Test(arguments: [UInt64(4), 19])
    func aSeedReplaysExactly(seed: UInt64) {
        func run() -> (CircuitDocument, Int, Int) {
            let world = Simulation(seed: seed)
            world.run(steps: 40)
            return (world.devices[0].document, world.writes.count, world.network.log.count)
        }
        let first = run(), second = run()
        #expect(first.0 == second.0)
        #expect(first.1 == second.1)
        #expect(first.2 == second.2)
    }
}
