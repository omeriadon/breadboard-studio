import Foundation

/// Carries sync frames between the user's own devices through their private iCloud storage, so
/// they stay in step on different networks.
///
/// The session's handshake and encryption run over it unchanged: a device still has to prove it
/// holds the account secret, and document content is sealed before it is stored. Join requests
/// from other people never travel this way.
@MainActor
public final class CloudRelayTransport: SyncTransport {
    public var onEvent: ((SyncTransportEvent) -> Void)?

    /// How long a presence counts as alive after its last refresh.
    static let presenceLifetime: TimeInterval = 200
    static let presenceRefresh: TimeInterval = 60
    /// Seconds between looks at the mailbox: while edits are moving, while connected but
    /// still, while alone, and while every known device is connected directly.
    static let activeInterval: TimeInterval = 1.5
    static let quietInterval: TimeInterval = 10
    static let aloneInterval: TimeInterval = 30
    static let directInterval: TimeInterval = 60
    /// Gives a direct connection the chance to be made first.
    static let dialDelay: TimeInterval = 4
    static let gapTimeout: TimeInterval = 30
    static let maximumChunk = 700 * 1024
    static let maximumQueued = 32 * 1024 * 1024
    nonisolated static let messageLifetime: TimeInterval = 600

    private struct Channel {
        var id: UUID
        var peerID: UUID
        var dialled: Bool
        var assembler = SyncFrameAssembler()
        var buffer = Data()
        var nextOutgoing = 0
        var nextIncoming = 0
        var waiting: [Int: CloudMessage] = [:]
        var gapSince: Date?
    }

    private let mailbox: any CloudMailbox
    private let isAllowed: () -> Bool
    private let now: () -> Date
    private let usesTimers: Bool

    private var advertisement: SyncAdvertisement?
    private var channels: [SyncConnectionID: Channel] = [:]
    private var outbox: [CloudMessage] = []
    private var closedChannels: Set<UUID> = []
    private var suppressed: Set<UUID> = []
    private var ignored: Set<UUID> = []
    private(set) var interval = CloudRelayTransport.activeInterval
    private var firstSeen: [UUID: Date] = [:]
    private var backoffs: [UUID: ReconnectBackoff] = [:]
    private var retryAt: [UUID: Date] = [:]
    private var lastPublished: (hash: String, at: Date)?
    private var failures = ReconnectBackoff(initial: 2, maximum: 60)
    private var generation = 0
    private var isPolling = false
    /// When the timer will look at the mailbox next.
    private(set) var nextPoll = Date.distantPast
    private var loop: Task<Void, Never>?

    public init(
        mailbox: any CloudMailbox,
        isAllowed: @escaping () -> Bool = { CloudSyncPreference.isAllowed },
        now: @escaping () -> Date = Date.init,
        usesTimers: Bool = true
    ) {
        self.mailbox = mailbox
        self.isAllowed = isAllowed
        self.now = now
        self.usesTimers = usesTimers
    }

    public func owns(_ connection: SyncConnectionID) -> Bool { channels[connection] != nil }

    // MARK: SyncTransport

    public func start(advertising advertisement: SyncAdvertisement) throws {
        stop()
        self.advertisement = advertisement
        nextPoll = .distantPast
        interval = Self.activeInterval
        guard usesTimers else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.now() >= self.nextPoll { await self.poll() }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    public func update(advertising advertisement: SyncAdvertisement) {
        guard self.advertisement != nil else { return }
        self.advertisement = advertisement
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        generation += 1
        let ownID = advertisement?.instanceID
        for id in Array(channels.keys) { close(id, notify: false) }
        let farewells = outbox
        let published = lastPublished != nil
        advertisement = nil
        outbox = []
        closedChannels = []
        suppressed = []
        ignored = []
        firstSeen = [:]
        backoffs = [:]
        retryAt = [:]
        lastPublished = nil
        guard let ownID, published || !farewells.isEmpty else { return }
        Task { [mailbox] in
            try? await mailbox.post(farewells)
            try? await mailbox.withdraw(peerID: ownID)
        }
    }

    public func send(_ frame: Data, to connection: SyncConnectionID) {
        guard channels[connection] != nil else { return }
        channels[connection]?.buffer.append(frame)
        if (channels[connection]?.buffer.count ?? 0) > Self.maximumQueued {
            close(connection, notify: true)
            return
        }
        noteActivity(frame)
        // A short wait gathers the frames of one burst into one record.
        nextPoll = min(nextPoll, now().addingTimeInterval(0.3))
    }

    public func ignore(_ peer: UUID) { ignored.insert(peer) }

    /// Heartbeats and acknowledgements keep a quiet connection alive; anything else means
    /// the next moments are worth watching closely.
    private func noteActivity(_ frame: Data) {
        let type = frame.prefix(6).last.flatMap(SyncMessageType.init(rawValue:))
        if type != .heartbeat, type != .ack { interval = Self.activeInterval }
    }

    public func disconnect(_ connection: SyncConnectionID) {
        close(connection, notify: false)
    }

    public func timing(for connection: SyncConnectionID) -> SyncLinkTiming? {
        owns(connection) ? .relayed : nil
    }

    public func isRemote(_ connection: SyncConnectionID) -> Bool { owns(connection) }

    // MARK: Preferring a direct connection

    /// Stops using iCloud for `peerID` while it is connected directly.
    public func suppress(_ peerID: UUID) {
        suppressed.insert(peerID)
        for (id, channel) in channels where channel.peerID == peerID { close(id, notify: true) }
    }

    public func resume(_ peerID: UUID) {
        guard suppressed.remove(peerID) != nil else { return }
        // Failing over: announce and look straight away.
        lastPublished = nil
        interval = Self.activeInterval
        nextPoll = now()
        firstSeen[peerID] = nil
        backoffs[peerID] = nil
        retryAt[peerID] = nil
    }

    // MARK: Polling

    /// Exchanges everything pending with the mailbox. Runs on a timer unless `usesTimers` is off.
    public func poll() async {
        guard !isPolling, let advertisement else { return }
        isPolling = true
        defer { isPolling = false }
        let current = generation
        let ownID = advertisement.instanceID
        do {
            guard isAllowed() else {
                nextPoll = now().addingTimeInterval(2)
                for id in Array(channels.keys) { close(id, notify: true) }
                try await flush()
                if lastPublished != nil {
                    try await mailbox.withdraw(peerID: ownID)
                    lastPublished = nil
                }
                return
            }
            if lastPublished?.hash != advertisement.documentHash
                || now().timeIntervalSince(lastPublished?.at ?? .distantPast) >= Self.presenceRefresh {
                try await mailbox.publish(CloudPresence(
                    peerID: ownID, documentHash: advertisement.documentHash,
                    protocolVersion: advertisement.protocolVersion, updatedAt: now()))
                guard current == generation else { return }
                lastPublished = (advertisement.documentHash, now())
            }
            let inbox = try await mailbox.inbox(for: ownID)
            guard current == generation else { return }
            let peers = reachable(in: inbox.presences, for: advertisement)
            dial(peers, from: ownID)
            let consumed = receive(inbox.messages, from: peers)
            guard current == generation else { return }
            try await flush()
            if !consumed.isEmpty { try await mailbox.delete(messageIDs: consumed) }
            failures.reset()
            schedule(after: peers)
        } catch {
            guard current == generation else { return }
            nextPoll = now().addingTimeInterval(failures.nextDelay())
            // One dropped request is normal on a moving device.
            if failures.attempts == 3 { onEvent?(.failed(.cloudUnavailable)) }
        }
    }

    private func schedule(after peers: Set<UUID>) {
        let waiting = peers.subtracting(suppressed).subtracting(ignored)
        let pause: TimeInterval
        if !channels.isEmpty {
            pause = interval
            interval = min(Self.quietInterval, interval * 1.5)
        } else if waiting.isEmpty, !suppressed.isEmpty {
            pause = Self.directInterval
        } else {
            // Look again soon after a new device appears, then less and less often.
            pause = interval
            interval = min(Self.aloneInterval, interval * 1.5)
        }
        var next = now().addingTimeInterval(pause)
        for peer in waiting where !channels.values.contains(where: { $0.peerID == peer }) {
            let due = max(firstSeen[peer]?.addingTimeInterval(Self.dialDelay) ?? next, retryAt[peer] ?? .distantPast)
            if due > now() { next = min(next, due) }
        }
        nextPoll = next
    }

    /// The other devices editing this document right now.
    private func reachable(in presences: [CloudPresence], for advertisement: SyncAdvertisement) -> Set<UUID> {
        let peers = Set(presences.filter {
            $0.peerID != advertisement.instanceID
                && $0.documentHash == advertisement.documentHash
                && $0.protocolVersion == advertisement.protocolVersion
                && now().timeIntervalSince($0.updatedAt) < Self.presenceLifetime
        }.map(\.peerID))
        firstSeen = firstSeen.filter { peers.contains($0.key) }
        for (id, channel) in channels where !peers.contains(channel.peerID) { close(id, notify: true) }
        return peers
    }

    /// Only the side with the smaller identifier dials, so a pair shares one connection.
    private func dial(_ peers: Set<UUID>, from ownID: UUID) {
        for peer in peers.sorted(by: { $0.uuidString < $1.uuidString }) {
            let seen = firstSeen[peer] ?? now()
            firstSeen[peer] = seen
            guard ownID.uuidString < peer.uuidString,
                  !suppressed.contains(peer), !ignored.contains(peer),
                  now().timeIntervalSince(seen) >= Self.dialDelay,
                  now() >= retryAt[peer] ?? .distantPast,
                  !channels.values.contains(where: { $0.peerID == peer }) else { continue }
            var backoff = backoffs[peer] ?? ReconnectBackoff(initial: 4, maximum: 60)
            retryAt[peer] = now().addingTimeInterval(backoff.nextDelay())
            backoffs[peer] = backoff
            let id = SyncConnectionID()
            interval = Self.activeInterval
            channels[id] = Channel(id: UUID(), peerID: peer, dialled: true)
            onEvent?(.connected(id))
        }
    }

    /// Delivers messages in order and returns those finished with.
    private func receive(_ messages: [CloudMessage], from peers: Set<UUID>) -> [UUID] {
        guard let ownID = advertisement?.instanceID else { return [] }
        var consumed: [UUID] = []
        for message in messages.sorted(by: { ($0.sentAt, $0.sequence) < ($1.sentAt, $1.sequence) })
        where message.to == ownID {
            if closedChannels.contains(message.channel) {
                consumed.append(message.id)
                continue
            }
            var id = channels.first { $0.value.id == message.channel }?.key
            if id == nil {
                let stale = now().timeIntervalSince(message.sentAt) >= Self.messageLifetime
                if stale || message.isClose || suppressed.contains(message.from) {
                    consumed.append(message.id)
                    continue
                }
                // The opening message may still be on its way.
                guard message.sequence == 0, peers.contains(message.from) else { continue }
                let new = SyncConnectionID()
                channels[new] = Channel(id: message.channel, peerID: message.from, dialled: false)
                id = new
                onEvent?(.connected(new))
            }
            guard let id, let channel = channels[id], channel.peerID == message.from else { continue }
            consumed.append(message.id)
            if message.sequence >= channel.nextIncoming { channels[id]?.waiting[message.sequence] = message }
            deliver(on: id)
        }
        for (id, channel) in channels {
            if channel.waiting.isEmpty {
                channels[id]?.gapSince = nil
            } else if let since = channel.gapSince {
                if now().timeIntervalSince(since) >= Self.gapTimeout { close(id, notify: true) }
            } else {
                channels[id]?.gapSince = now()
            }
        }
        return consumed
    }

    private func deliver(on id: SyncConnectionID) {
        while let next = channels[id]?.nextIncoming, let message = channels[id]?.waiting.removeValue(forKey: next) {
            channels[id]?.nextIncoming = next + 1
            if message.isClose {
                close(id, notify: true, telling: false)
                return
            }
            do {
                for frame in try channels[id]?.assembler.append(message.data) ?? [] {
                    noteActivity(frame)
                    onEvent?(.received(id, frame))
                }
            } catch {
                onEvent?(.received(id, message.data))
                close(id, notify: true)
                return
            }
        }
    }

    // MARK: Sending

    /// Moves a connection's buffered bytes into messages.
    private func enqueue(_ id: SyncConnectionID, closing: Bool = false) {
        guard let ownID = advertisement?.instanceID, var channel = channels[id] else { return }
        func message(_ data: Data, isClose: Bool = false) -> CloudMessage {
            defer { channel.nextOutgoing += 1 }
            return CloudMessage(
                channel: channel.id, from: ownID, to: channel.peerID, sequence: channel.nextOutgoing,
                data: data, isClose: isClose, sentAt: now())
        }
        var start = channel.buffer.startIndex
        while start < channel.buffer.endIndex {
            let end = channel.buffer.index(start, offsetBy: Self.maximumChunk, limitedBy: channel.buffer.endIndex)
                ?? channel.buffer.endIndex
            outbox.append(message(Data(channel.buffer[start..<end])))
            start = end
        }
        channel.buffer = Data()
        if closing { outbox.append(message(Data(), isClose: true)) }
        channels[id] = channel
    }

    /// Messages stay queued until the mailbox takes them; saving one twice is harmless.
    private func flush() async throws {
        for id in Array(channels.keys) { enqueue(id) }
        while !outbox.isEmpty {
            var size = 0
            let batch = outbox.prefix(200).prefix { message in
                defer { size += message.data.count }
                return size < Self.maximumChunk
            }
            let sent = Set(batch.map(\.id))
            try await mailbox.post(Array(batch))
            outbox.removeAll { sent.contains($0.id) }
        }
    }

    private func close(_ id: SyncConnectionID, notify: Bool, telling: Bool = true) {
        guard let channel = channels[id] else { return }
        // A channel the other side never heard of needs no goodbye.
        if telling, channel.nextOutgoing > 0 || !channel.buffer.isEmpty || !channel.dialled {
            enqueue(id, closing: true)
        }
        channels[id] = nil
        closedChannels.insert(channel.id)
        nextPoll = min(nextPoll, now().addingTimeInterval(0.3))
        if notify { onEvent?(.disconnected(id)) }
    }
}
