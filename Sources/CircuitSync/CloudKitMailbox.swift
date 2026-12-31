import Foundation
#if canImport(CloudKit)
import CloudKit
#endif
#if os(macOS)
import Security
#endif

/// Picks how a circuit that is being edited reaches other devices.
public enum SyncTransports {
    /// Whether this copy of the app was built with the iCloud access that syncing across
    /// networks needs.
    public static var canSyncAnywhere: Bool {
        #if canImport(CloudKit)
        CloudKitMailbox.isAvailable
        #else
        false
        #endif
    }

    #if canImport(Network)
    @MainActor
    public static func live() -> any SyncTransport {
        let nearby = BonjourSyncTransport()
        #if canImport(CloudKit)
        if CloudKitMailbox.isAvailable {
            return CombinedSyncTransport(nearby: nearby, remote: CloudRelayTransport(mailbox: CloudKitMailbox.shared))
        }
        #endif
        return nearby
    }
    #endif
}

#if canImport(CloudKit)
/// The mailbox in the user's private CloudKit database, which only their iCloud account can
/// open. Fields are stored encrypted.
///
/// Changes are read with zone change tokens, so no queryable indexes have to be set up. The
/// `Presence` and `Message` record types have to be deployed to Production before release.
@MainActor
public final class CloudKitMailbox: CloudMailbox {
    public nonisolated static let containerID = "iCloud.com.breadboardstudio.app"
    public static let shared = CloudKitMailbox()

    /// Creating a container without the entitlement crashes, so this is checked first.
    public nonisolated static var isAvailable: Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) else { return false }
        return (value as? [String])?.contains(containerID) == true
        #elseif targetEnvironment(simulator)
        return false
        #else
        // A profile is embedded in development builds but not in App Store ones. Read it, so
        // that a copy re-signed without iCloud stays direct instead of crashing.
        guard Bundle.main.bundleIdentifier == "com.breadboardstudio.app" else { return false }
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let profile = try? Data(contentsOf: url) else { return true }
        return profile.range(of: Data(containerID.utf8)) != nil
        #endif
    }

    private lazy var database = CKContainer(identifier: Self.containerID).privateCloudDatabase
    private let zoneID = CKRecordZone.ID(zoneName: "BreadboardSync")
    private var hasZone = false
    private var token: CKServerChangeToken?
    private var records: [CKRecord.ID: CKRecord] = [:]
    private var fetching: Task<Void, any Error>?

    private init() {}

    public func publish(_ presence: CloudPresence) async throws {
        let record = CKRecord(recordType: "Presence", recordID: recordID("presence-\(presence.peerID.uuidString)"))
        record.encryptedValues["peer"] = presence.peerID.uuidString
        record.encryptedValues["document"] = presence.documentHash
        record.encryptedValues["protocol"] = presence.protocolVersion
        try await save([record])
    }

    public func withdraw(peerID: UUID) async throws {
        try await remove([recordID("presence-\(peerID.uuidString)")])
    }

    public func post(_ messages: [CloudMessage]) async throws {
        guard !messages.isEmpty else { return }
        try await save(messages.map { message in
            let record = CKRecord(recordType: "Message", recordID: recordID(message.id.uuidString))
            record.encryptedValues["channel"] = message.channel.uuidString
            record.encryptedValues["sender"] = message.from.uuidString
            record.encryptedValues["recipient"] = message.to.uuidString
            record.encryptedValues["sequence"] = message.sequence
            record.encryptedValues["data"] = message.data
            record.encryptedValues["close"] = message.isClose ? 1 : 0
            record.encryptedValues["sentAt"] = message.sentAt
            return record
        })
    }

    public func inbox(for peerID: UUID) async throws -> CloudInbox {
        try await fetchChanges()
        var presences: [CloudPresence] = []
        var messages: [CloudMessage] = []
        var expired: [CKRecord.ID] = []
        for (id, record) in records {
            let modified = record.modificationDate ?? Date()
            if Date().timeIntervalSince(modified) >= CloudRelayTransport.messageLifetime {
                expired.append(id)
            } else if record.recordType == "Presence",
                      let peer = uuid(record, "peer"),
                      let document = record.encryptedValues["document"] as? String,
                      let version = record.encryptedValues["protocol"] as? Int {
                presences.append(CloudPresence(
                    peerID: peer, documentHash: document, protocolVersion: version, updatedAt: modified))
            } else if record.recordType == "Message",
                      uuid(record, "recipient") == peerID,
                      let messageID = UUID(uuidString: id.recordName),
                      let channel = uuid(record, "channel"),
                      let sender = uuid(record, "sender"),
                      let sequence = record.encryptedValues["sequence"] as? Int {
                messages.append(CloudMessage(
                    id: messageID, channel: channel, from: sender, to: peerID, sequence: sequence,
                    data: record.encryptedValues["data"] as? Data ?? Data(),
                    isClose: record.encryptedValues["close"] as? Int == 1,
                    sentAt: record.encryptedValues["sentAt"] as? Date ?? modified))
            }
        }
        // Left behind by a device that quit or lost its connection.
        if !expired.isEmpty { try await remove(Array(expired.prefix(200))) }
        return CloudInbox(presences: presences, messages: messages)
    }

    public func delete(messageIDs: [UUID]) async throws {
        try await remove(messageIDs.map { recordID($0.uuidString) })
    }

    // MARK: CloudKit

    private func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    private func uuid(_ record: CKRecord, _ key: String) -> UUID? {
        (record.encryptedValues[key] as? String).flatMap(UUID.init(uuidString:))
    }

    private func ensureZone() async throws {
        guard !hasZone else { return }
        let result = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
        for saved in result.saveResults.values { _ = try saved.get() }
        hasZone = true
    }

    private func save(_ new: [CKRecord]) async throws {
        try await ensureZone()
        let result = try await database.modifyRecords(
            saving: new, deleting: [], savePolicy: .allKeys, atomically: false)
        for saved in result.saveResults.values { _ = try saved.get() }
    }

    private func remove(_ ids: [CKRecord.ID]) async throws {
        guard !ids.isEmpty else { return }
        try await ensureZone()
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = Array(ids[start..<min(start + 200, ids.count)])
            _ = try await database.modifyRecords(saving: [], deleting: batch, atomically: false)
            for id in batch { records[id] = nil }
        }
    }

    /// Every open circuit polls, so requests that overlap share one fetch.
    private func fetchChanges() async throws {
        if let fetching { return try await fetching.value }
        let task = Task { try await readZone() }
        fetching = task
        defer { fetching = nil }
        try await task.value
    }

    private func readZone() async throws {
        try await ensureZone()
        do {
            var more = true
            while more {
                let changes = try await database.recordZoneChanges(inZoneWith: zoneID, since: token)
                for (id, result) in changes.modificationResultsByID { records[id] = try result.get().record }
                for deletion in changes.deletions { records[deletion.recordID] = nil }
                token = changes.changeToken
                more = changes.moreComing
            }
        } catch let error as CKError where error.code == .changeTokenExpired || error.code == .zoneNotFound {
            // The zone was reset, for example from iCloud settings. Start over next time.
            token = nil
            records = [:]
            hasZone = false
            throw error
        }
    }
}
#endif
