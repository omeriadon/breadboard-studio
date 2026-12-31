import CircuitCore
import CircuitSync
import Foundation
import Testing

/// One iCloud account's private storage.
@MainActor
final class MemoryMailbox: CloudMailbox {
    var presences: [UUID: CloudPresence] = [:]
    var messages: [UUID: CloudMessage] = [:]
    var posted: [CloudMessage] = []
    var failing = false

    private func check() throws {
        if failing { throw SyncError.cloudUnavailable }
    }

    func publish(_ presence: CloudPresence) async throws {
        try check()
        presences[presence.peerID] = presence
    }

    func withdraw(peerID: UUID) async throws {
        try check()
        presences[peerID] = nil
    }

    func post(_ new: [CloudMessage]) async throws {
        try check()
        posted += new
        for message in new { messages[message.id] = message }
    }

    func inbox(for peerID: UUID) async throws -> CloudInbox {
        try check()
        return CloudInbox(
            presences: Array(presences.values),
            messages: messages.values.filter { $0.to == peerID })
    }

    func delete(messageIDs: [UUID]) async throws {
        try check()
        for id in messageIDs { messages[id] = nil }
    }
}

/// A virtual clock shared by the sessions and their transports.
@MainActor
final class CloudClock {
    var time: TimeInterval = 1000
    var date: Date { Date(timeIntervalSinceReferenceDate: time) }
}

@MainActor
final class Preference {
    var allowed = true
}

@MainActor
final class CloudDevice {
    let relay: CloudRelayTransport
    let session: DocumentSyncSession
    var document = Fixture.document()
    let preference = Preference()
    var allowed: Bool {
        get { preference.allowed }
        set { preference.allowed = newValue }
    }
    var errors: [SyncError] = []

    init(
        _ n: Int, mailbox: MemoryMailbox, clock: CloudClock,
        token: Data = accountToken, nearby: (any SyncTransport)? = nil
    ) {
        let preference = preference
        let relay = CloudRelayTransport(
            mailbox: mailbox, isAllowed: { preference.allowed }, now: { clock.date }, usesTimers: false)
        self.relay = relay
        var configuration = SyncSessionConfiguration()
        configuration.usesTimers = false
        configuration.debounceInterval = 0
        let transport: any SyncTransport = nearby.map { CombinedSyncTransport(nearby: $0, remote: relay) } ?? relay
        session = DocumentSyncSession(
            document: Fixture.document(), transport: transport,
            identity: StaticAccountTokenProvider(token: token),
            peerID: fixedID(7000 + n), deviceName: "Device \(n)",
            configuration: configuration, now: { clock.time })
        session.onRemoteDocumentApplied = { [unowned self] in self.document = $0 }
        session.onSyncEvent = { [unowned self] event in
            if case .errorOccurred(let error) = event { self.errors.append(error) }
        }
        session.start()
    }

    func move(_ n: Int, to x: Int) {
        guard let i = document.components.firstIndex(where: { $0.id == fixedID(n) }) else { return }
        document.components[i].position.x = x
        session.localDocumentDidChange(document)
    }

    func x(_ n: Int) -> Int? { document.component(id: fixedID(n))?.position.x }
}

/// Runs time forward a second at a time.
@MainActor
func run(_ devices: [CloudDevice], _ clock: CloudClock, seconds: Int) async {
    for _ in 0..<seconds {
        clock.time += 1
        for device in devices {
            await device.relay.poll()
            device.session.tick()
        }
    }
}

@MainActor
@Suite struct CloudRelayTests {
    @Test func devicesOnDifferentNetworksStayInStep() async {
        let mailbox = MemoryMailbox(), clock = CloudClock()
        let mac = CloudDevice(1, mailbox: mailbox, clock: clock)
        let pad = CloudDevice(2, mailbox: mailbox, clock: clock)
        await run([mac, pad], clock, seconds: 30)
        #expect(mac.session.peers.map(\.isRemote) == [true])
        #expect(pad.session.peers.map(\.isRemote) == [true])

        mac.move(1, to: 40)
        pad.move(2, to: 50)
        await run([mac, pad], clock, seconds: 10)
        #expect(pad.x(1) == 40)
        #expect(mac.x(2) == 50)
    }

    @Test func anIdleConnectionOutlastsItsStaleTimeout() async {
        let mailbox = MemoryMailbox(), clock = CloudClock()
        let mac = CloudDevice(1, mailbox: mailbox, clock: clock)
        let pad = CloudDevice(2, mailbox: mailbox, clock: clock)
        await run([mac, pad], clock, seconds: 300)
        #expect(mac.session.peers.count == 1)
        #expect(mac.errors.isEmpty)
        // Consumed messages are removed rather than piling up.
        #expect(mailbox.messages.count < 10)
    }

    @Test func documentContentIsNeverStoredReadable() async {
        let mailbox = MemoryMailbox(), clock = CloudClock()
        let mac = CloudDevice(1, mailbox: mailbox, clock: clock)
        let pad = CloudDevice(2, mailbox: mailbox, clock: clock)
        await run([mac, pad], clock, seconds: 30)
        let title = Data("Secret Blinker".utf8)
        #expect(!mailbox.posted.isEmpty)
        #expect(mailbox.posted.allSatisfy { $0.data.range(of: title) == nil })
    }

    @Test func aDeviceWithoutTheAccountSecretIsRefused() async {
        let mailbox = MemoryMailbox(), clock = CloudClock()
        let mac = CloudDevice(1, mailbox: mailbox, clock: clock)
        let other = CloudDevice(2, mailbox: mailbox, clock: clock, token: otherAccountToken)
        await run([mac, other], clock, seconds: 60)
        #expect(mac.session.peers.isEmpty)
        #expect(other.session.peers.isEmpty)
    }

    @Test func turningItOffDisconnectsAndWithdraws() async {
        let mailbox = MemoryMailbox(), clock = CloudClock()
        let mac = CloudDevice(1, mailbox: mailbox, clock: clock)
        let pad = CloudDevice(2, mailbox: mailbox, clock: clock)
        await run([mac, pad], clock, seconds: 30)
        pad.allowed = false
        await run([mac, pad], clock, seconds: 10)
        #expect(mac.session.peers.isEmpty)
        #expect(pad.session.peers.isEmpty)
        #expect(mailbox.presences[fixedID(7002)] == nil)

        pad.allowed = true
        await run([mac, pad], clock, seconds: 90)
        #expect(mac.session.peers.count == 1)
    }

    @Test func itReconnectsAfterICloudIsUnreachable() async {
        let mailbox = MemoryMailbox(), clock = CloudClock()
        let mac = CloudDevice(1, mailbox: mailbox, clock: clock)
        let pad = CloudDevice(2, mailbox: mailbox, clock: clock)
        await run([mac, pad], clock, seconds: 30)
        mailbox.failing = true
        mac.move(1, to: 60)
        await run([mac, pad], clock, seconds: 120)
        #expect(mac.errors.contains(.cloudUnavailable))
        mailbox.failing = false
        await run([mac, pad], clock, seconds: 180)
        #expect(pad.x(1) == 60)
        #expect(mac.session.peers.count == 1)
    }

    @Test func aDirectConnectionReplacesICloud() async {
        let mailbox = MemoryMailbox(), clock = CloudClock()
        let network = MockSyncNetwork(seed: 3)
        let macNearby = network.makeTransport(), padNearby = network.makeTransport()
        let mac = CloudDevice(1, mailbox: mailbox, clock: clock, nearby: macNearby)
        let pad = CloudDevice(2, mailbox: mailbox, clock: clock, nearby: padNearby)
        network.attach(mac.session)
        network.attach(pad.session)
        network.advance(by: 2)
        clock.time += 2
        await run([mac, pad], clock, seconds: 1)
        network.advance(by: 1)
        #expect(mac.session.peers.map(\.isRemote) == [false])

        let sent = mailbox.posted.count
        for _ in 0..<20 {
            network.advance(by: 1)
            await run([mac, pad], clock, seconds: 1)
        }
        #expect(mac.session.peers.map(\.isRemote) == [false])
        #expect(mailbox.posted.count <= sent + 2)
    }
}
