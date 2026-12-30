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

    public init(instanceID: UUID, documentHash: String, protocolVersion: Int = Int(SyncFrame.protocolVersion)) {
        self.instanceID = instanceID
        self.documentHash = documentHash
        self.protocolVersion = protocolVersion
    }

    public var txtRecord: [String: String] {
        ["docHash": documentHash, "proto": String(protocolVersion), "peer": instanceID.uuidString]
    }
}

public enum SyncTransportEvent: Sendable {
    case peerDiscovered(instanceID: UUID)
    case connected(SyncConnectionID)
    case disconnected(SyncConnectionID)
    /// Bytes expected to be exactly one frame; the session validates them.
    case received(SyncConnectionID, Data)
    case failed(SyncError)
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
