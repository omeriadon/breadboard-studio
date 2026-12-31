import Foundation

/// What a device leaves in the private iCloud mailbox so the user's other devices can reach it.
public struct CloudPresence: Equatable, Sendable {
    public var peerID: UUID
    public var documentHash: String
    public var protocolVersion: Int
    public var updatedAt: Date

    public init(peerID: UUID, documentHash: String, protocolVersion: Int, updatedAt: Date) {
        self.peerID = peerID
        self.documentHash = documentHash
        self.protocolVersion = protocolVersion
        self.updatedAt = updatedAt
    }
}

/// A piece of one connection's byte stream, in order by `sequence`.
public struct CloudMessage: Equatable, Sendable {
    public var id: UUID
    public var channel: UUID
    public var from: UUID
    public var to: UUID
    public var sequence: Int
    public var data: Data
    /// Set on the last message of a connection.
    public var isClose: Bool
    public var sentAt: Date

    public init(
        id: UUID = UUID(), channel: UUID, from: UUID, to: UUID, sequence: Int,
        data: Data, isClose: Bool = false, sentAt: Date
    ) {
        self.id = id
        self.channel = channel
        self.from = from
        self.to = to
        self.sequence = sequence
        self.data = data
        self.isClose = isClose
        self.sentAt = sentAt
    }
}

/// What a device finds when it looks in the mailbox.
public struct CloudInbox: Sendable {
    public var presences: [CloudPresence]
    public var messages: [CloudMessage]

    public init(presences: [CloudPresence], messages: [CloudMessage]) {
        self.presences = presences
        self.messages = messages
    }
}

/// Storage that only the signed-in iCloud account can read or write.
@MainActor
public protocol CloudMailbox: AnyObject {
    func publish(_ presence: CloudPresence) async throws
    func withdraw(peerID: UUID) async throws
    func post(_ messages: [CloudMessage]) async throws
    /// Every presence, and the messages addressed to `peerID`.
    func inbox(for peerID: UUID) async throws -> CloudInbox
    func delete(messageIDs: [UUID]) async throws
}

/// The user's choice of whether circuits may sync when their devices aren't near each other.
public enum CloudSyncPreference {
    public static let key = "breadboardstudio.syncAnywhere"

    public static var isAllowed: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
