import Foundation

/// Identifies one connection. A reconnect gets a new identifier.
public struct SyncConnectionID: Hashable, Sendable {
    public var rawValue: UUID
    public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

/// What a session publishes so that peers editing the same document can find it.
public struct SyncAdvertisement: Equatable, Sendable {
    public var instanceID: UUID
    public var documentHash: String
    public var protocolVersion: Int
    /// Set only while join requests are accepted, so nothing readable is broadcast otherwise.
    public var deviceName: String?
    public var documentTitle: String?
    public var acceptsJoin: Bool
    /// Like the name, published only while join requests are accepted.
    public var deviceID: UUID?

    public init(
        instanceID: UUID, documentHash: String, protocolVersion: Int = Int(SyncFrame.protocolVersion),
        deviceName: String? = nil, documentTitle: String? = nil, acceptsJoin: Bool = false,
        deviceID: UUID? = nil
    ) {
        self.instanceID = instanceID
        self.documentHash = documentHash
        self.protocolVersion = protocolVersion
        self.acceptsJoin = acceptsJoin
        self.deviceName = acceptsJoin ? deviceName.map(Self.truncated) : nil
        self.documentTitle = acceptsJoin ? documentTitle.map(Self.truncated) : nil
        self.deviceID = acceptsJoin ? deviceID : nil
    }

    public init?(txtRecord: [String: String]) {
        guard let hash = txtRecord["docHash"],
              let proto = txtRecord["proto"].flatMap(Int.init),
              let peer = txtRecord["peer"].flatMap(UUID.init(uuidString:)) else { return nil }
        self.init(
            instanceID: peer, documentHash: hash, protocolVersion: proto,
            deviceName: txtRecord["name"], documentTitle: txtRecord["docTitle"],
            acceptsJoin: txtRecord["join"] == "1",
            deviceID: txtRecord["device"].flatMap(UUID.init(uuidString:)))
    }

    public var txtRecord: [String: String] {
        var record = ["docHash": documentHash, "proto": String(protocolVersion), "peer": instanceID.uuidString]
        if acceptsJoin { record["join"] = "1" }
        record["device"] = deviceID?.uuidString
        record["name"] = deviceName
        record["docTitle"] = documentTitle
        return record
    }

    /// A TXT entry holds 255 bytes including its key.
    static func truncated(_ text: String) -> String {
        var result = ""
        for character in text {
            guard result.utf8.count + String(character).utf8.count <= 96 else { break }
            result.append(character)
        }
        return result
    }
}

/// A Breadboard Studio device seen on the local network, whatever it is editing.
public struct NearbyPeer: Hashable, Sendable, Identifiable {
    public var peerID: UUID
    /// Empty when the device isn't accepting join requests.
    public var deviceName: String
    public var documentTitle: String?
    public var documentIDHash: String
    public var isSameDocument: Bool
    public var acceptsRequests: Bool
    public var deviceID: UUID
    public var id: UUID { peerID }
}

public enum SyncTransportEvent: Sendable {
    case peerDiscovered(instanceID: UUID)
    case connected(SyncConnectionID)
    case disconnected(SyncConnectionID)
    /// Bytes expected to be exactly one frame; the session validates them.
    case received(SyncConnectionID, Data)
    case failed(SyncError)
    /// Every compatible device currently visible, on any document.
    case nearbyChanged([SyncAdvertisement])
}

/// Moves frames between peers. A transport owns discovery and reconnection.
@MainActor
public protocol SyncTransport: AnyObject {
    var onEvent: ((SyncTransportEvent) -> Void)? { get set }
    func start(advertising advertisement: SyncAdvertisement) throws
    func stop()
    func send(_ frame: Data, to connection: SyncConnectionID)
    /// Drops a connection. The transport may reconnect later with backoff. It does not report
    /// `.disconnected` back to the caller.
    func disconnect(_ connection: SyncConnectionID)
    /// Changes what is advertised without dropping connections.
    func update(advertising advertisement: SyncAdvertisement)
    /// Dials a device even though it edits another document, and redials it until
    /// `abandon`. Returns the connection's identifier if the device is visible now;
    /// `.connected` follows later, never from inside this call.
    func connect(to peer: UUID) -> SyncConnectionID?
    func abandon(_ peer: UUID)
    /// Stops dialling a device until `connect(to:)` or the next `start`.
    func ignore(_ peer: UUID)
}

extension SyncTransport {
    public func update(advertising advertisement: SyncAdvertisement) {}
    public func connect(to peer: UUID) -> SyncConnectionID? { nil }
    public func abandon(_ peer: UUID) {}
    public func ignore(_ peer: UUID) {}
}

public struct ReconnectBackoff: Sendable, Equatable {
    public var initial: TimeInterval
    public var maximum: TimeInterval
    public private(set) var attempts = 0

    public init(initial: TimeInterval = 0.25, maximum: TimeInterval = 15) {
        self.initial = initial
        self.maximum = maximum
    }

    public mutating func nextDelay() -> TimeInterval {
        let delay = min(maximum, initial * pow(2, Double(min(attempts, 30))))
        attempts += 1
        return delay
    }

    public mutating func reset() { attempts = 0 }
}
