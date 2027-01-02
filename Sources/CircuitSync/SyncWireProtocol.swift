import CryptoKit
import Foundation
#if canImport(Compression)
import Compression
#endif

public enum SyncError: Error, Equatable, Sendable {
    case oversizedFrame(Int)
    case truncatedFrame
    case badMagic
    case checksumMismatch
    case unsupportedVersion(UInt8)
    case unknownMessageType(UInt8)
    case invalidPayload
    case decryptionFailed
    case invalidAccountToken
    case authenticationFailed(String)
    case documentMismatch
    case missingDocumentID
    case stalePeer
    case missingFrames
    case divergedState
    case transport(String)
    /// The host refused the join request. Nothing of its document was sent.
    case joinDenied(String)
    case joinTimedOut
    case invalidPublicKey
    /// iCloud couldn't be reached, so only nearby devices are syncing.
    case cloudUnavailable
    /// The other device has a circuit format this app is too old to read.
    case newerDocument
}

public enum SyncMessageType: UInt8, CaseIterable, Sendable {
    case hello = 1
    case challenge = 2
    case authOK = 3
    case authReject = 4
    case delta = 5
    case ack = 6
    case resyncRequest = 7
    case fullState = 8
    case heartbeat = 9
    case error = 10
    case joinRequest = 11
    case joinAccepted = 12
    case joinDenied = 13

    /// Everything after the handshake is encrypted with the connection's session key.
    public var isSealed: Bool { (Self.delta.rawValue...Self.error.rawValue).contains(rawValue) }
}

/// One framed message:
/// `magic(4) version(1) type(1) reserved(2) sequence(8) length(4) sha256(32) payload`.
public struct SyncFrame: Equatable, Sendable {
    public static let magic: [UInt8] = [0x42, 0x53, 0x59, 0x4E] // "BSYN"
    /// 2 added the schematic layout and undo stamps, which version 1 would reject.
    public static let protocolVersion: UInt8 = 2
    public static let headerLength = 52
    public static let maxPayloadLength = 16 * 1024 * 1024

    public var type: SyncMessageType
    public var sequence: UInt64
    public var payload: Data

    public init(type: SyncMessageType, sequence: UInt64 = 0, payload: Data) {
        self.type = type
        self.sequence = sequence
        self.payload = payload
    }

    public func encoded() throws -> Data {
        guard payload.count <= Self.maxPayloadLength else { throw SyncError.oversizedFrame(payload.count) }
        var data = Data(capacity: Self.headerLength + payload.count)
        data.append(contentsOf: Self.magic)
        data.append(Self.protocolVersion)
        data.append(type.rawValue)
        data.append(contentsOf: [0, 0])
        data.appendBigEndian(sequence)
        data.appendBigEndian(UInt32(payload.count))
        data.append(contentsOf: SHA256.hash(data: payload))
        data.append(payload)
        return data
    }

    /// Decodes exactly one frame.
    public static func decode(_ data: Data) throws -> SyncFrame {
        let bytes = [UInt8](data.prefix(headerLength))
        guard bytes.count == headerLength else { throw SyncError.truncatedFrame }
        let length = try payloadLength(header: bytes)
        guard data.count == headerLength + length else { throw SyncError.truncatedFrame }
        guard let type = SyncMessageType(rawValue: bytes[5]) else { throw SyncError.unknownMessageType(bytes[5]) }
        let payload = Data(data.dropFirst(headerLength))
        guard Data(SHA256.hash(data: payload)) == Data(bytes[20..<52]) else { throw SyncError.checksumMismatch }
        let sequence = bytes[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return SyncFrame(type: type, sequence: sequence, payload: payload)
    }

    /// Validates the parts of a header needed to find the end of the frame.
    static func payloadLength(header: [UInt8]) throws -> Int {
        guard Array(header[0..<4]) == magic else { throw SyncError.badMagic }
        guard header[4] == protocolVersion else { throw SyncError.unsupportedVersion(header[4]) }
        let length = header[16..<20].reduce(0) { $0 << 8 | Int($1) }
        guard length <= maxPayloadLength else { throw SyncError.oversizedFrame(length) }
        return length
    }
}

/// Cuts a byte stream into frames. After an error the stream position is lost, so the
/// connection must be dropped.
public struct SyncFrameAssembler: Sendable {
    private var buffer = Data()

    public init() {}

    public var bufferedByteCount: Int { buffer.count }

    public mutating func append(_ chunk: Data) throws -> [Data] {
        buffer.append(chunk)
        var frames: [Data] = []
        while buffer.count >= SyncFrame.headerLength {
            let length: Int
            do {
                length = try SyncFrame.payloadLength(header: [UInt8](buffer.prefix(SyncFrame.headerLength)))
            } catch {
                buffer = Data()
                throw error
            }
            let total = SyncFrame.headerLength + length
            guard buffer.count >= total else { break }
            frames.append(Data(buffer.prefix(total)))
            buffer = Data(buffer.dropFirst(total))
        }
        return frames
    }
}

extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

// MARK: - Messages

struct HelloMessage: Codable {
    var peerID: UUID
    var deviceName: String
    var documentHash: String
    var nonce: Data
    var deviceID: UUID?
}

struct ChallengeMessage: Codable {
    var peerID: UUID
    var deviceName: String
    var echo: Data
    var nonce: Data
    var proof: Data
    var deviceID: UUID?
}

struct AuthOKMessage: Codable { var echo: Data }

struct AuthRejectMessage: Codable {
    enum Reason: String, Codable { case authentication, wrongDocument, removed }
    var reason: Reason
}

/// A guest asking to edit the host's document. Sent in the clear: it holds only the guest's
/// name and ephemeral public key.
struct JoinRequestMessage: Codable {
    var peerID: UUID
    var peerName: String
    var publicKey: Data
    var deviceID: UUID?
}

struct JoinAcceptedMessage: Codable {
    var peerID: UUID
    var peerName: String
    var publicKey: Data
    var documentID: UUID
    var deviceID: UUID?
}

struct JoinDeniedMessage: Codable { var reason: String }

struct StateMessage: Codable {
    var records: [SyncRecord]
    var digest: Data
    /// Set on the answer to a `fullState`, so two peers never answer each other forever.
    var isReply: Bool = false
}

/// Sealed, so only an authenticated peer can send it.
struct NoticeMessage: Codable {
    /// The receiver has been removed.
    var removed: Bool
    /// Sent between one account's devices: others the sender has removed, or let back in.
    var revoked: [UUID]?
    var restored: [UUID]?
}

struct AckMessage: Codable { var sequence: UInt64 }

/// Its own sequence number reveals a lost tail; the digest catches anything else.
struct HeartbeatMessage: Codable {
    var digest: Data
}

struct EmptyMessage: Codable {}

enum SyncCoding {
    /// Marks a compressed body. JSON never starts with this byte.
    private static let compressedMarker: UInt8 = 1
    static let compressionThreshold = 1024
    /// The largest body a peer may ask this device to expand.
    static let maximumExpandedLength = 64 * 1024 * 1024

    /// Shrinks a large body where the system can: `marker(1) length(4) deflate`.
    static func packed(_ data: Data) -> Data {
        #if canImport(Compression)
        guard data.count > compressionThreshold, data.count <= maximumExpandedLength else { return data }
        var output = [UInt8](repeating: 0, count: data.count)
        let written = data.withUnsafeBytes { input in
            compression_encode_buffer(
                &output, output.count, input.bindMemory(to: UInt8.self).baseAddress!, data.count,
                nil, COMPRESSION_ZLIB)
        }
        guard written > 0, written + 5 < data.count else { return data }
        var result = Data([compressedMarker])
        result.appendBigEndian(UInt32(data.count))
        result.append(contentsOf: output[0..<written])
        return result
        #else
        return data
        #endif
    }

    static func unpacked(_ data: Data) throws -> Data {
        guard data.first == compressedMarker else { return data }
        #if canImport(Compression)
        guard data.count > 5 else { throw SyncError.invalidPayload }
        let length = data.dropFirst().prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= maximumExpandedLength else { throw SyncError.oversizedFrame(length) }
        var output = [UInt8](repeating: 0, count: length)
        let body = Data(data.dropFirst(5))
        let written = body.withUnsafeBytes { input in
            compression_decode_buffer(
                &output, length, input.bindMemory(to: UInt8.self).baseAddress!, body.count,
                nil, COMPRESSION_ZLIB)
        }
        guard written == length else { throw SyncError.invalidPayload }
        return Data(output)
        #else
        throw SyncError.invalidPayload
        #endif
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw SyncError.invalidPayload }
    }
}
