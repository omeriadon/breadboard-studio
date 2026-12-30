import CircuitCore
import CryptoKit
import Foundation

/// Supplies the secret shared by every device signed in to the same iCloud account.
public protocol AccountIdentityProvider: Sendable {
    /// A 32-byte secret. It never travels over the network; only HMACs derived from it do.
    func accountToken() throws -> Data
}

/// A fixed token, for tests and for builds that exchange the secret by other means.
public struct StaticAccountTokenProvider: AccountIdentityProvider {
    private let token: Data

    public init(token: Data) { self.token = token }

    public func accountToken() throws -> Data {
        guard token.count == SyncAuth.tokenLength else { throw SyncError.invalidAccountToken }
        return token
    }
}

/// The key-value storage behind `UbiquitousKVSAccountTokenProvider`.
public protocol AccountTokenStore: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data, forKey key: String)
}

public struct UbiquitousTokenStore: AccountTokenStore {
    public init() { NSUbiquitousKeyValueStore.default.synchronize() }
    public func data(forKey key: String) -> Data? { NSUbiquitousKeyValueStore.default.data(forKey: key) }
    public func set(_ data: Data, forKey key: String) {
        NSUbiquitousKeyValueStore.default.set(data, forKey: key)
        NSUbiquitousKeyValueStore.default.synchronize()
    }
}

public struct UserDefaultsTokenStore: AccountTokenStore {
    private let suiteName: String?
    public init(suiteName: String? = nil) { self.suiteName = suiteName }
    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }
    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }
    public func set(_ data: Data, forKey key: String) { defaults.set(data, forKey: key) }
}

/// Keeps a random per-account secret in `NSUbiquitousKeyValueStore`, mirrored locally so it is
/// available before iCloud answers.
///
/// The host app needs the `com.apple.developer.ubiquity-kvstore-identifier` entitlement, with the
/// same identifier on macOS and iOS. Without it each device keeps its own secret and peers
/// reject each other.
public struct UbiquitousKVSAccountTokenProvider: AccountIdentityProvider {
    public static let key = "circuitsync.accountToken.v1"

    private let cloud: any AccountTokenStore
    private let local: any AccountTokenStore
    private let accountTag: @Sendable () -> String?

    /// - Parameter accountTag: distinguishes signed-in accounts, so that after switching
    ///   accounts the previous account's cached secret is not carried over.
    public init(
        cloud: any AccountTokenStore = UbiquitousTokenStore(),
        local: any AccountTokenStore = UserDefaultsTokenStore(),
        accountTag: @escaping @Sendable () -> String? = Self.currentAccountTag
    ) {
        self.cloud = cloud
        self.local = local
        self.accountTag = accountTag
    }

    public static let currentAccountTag: @Sendable () -> String? = {
        guard let identity = FileManager.default.ubiquityIdentityToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: identity, requiringSecureCoding: false)
        else { return nil }
        return SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public func accountToken() throws -> Data {
        let localKey = accountTag().map { "\(Self.key).\($0)" } ?? Self.key
        // The cloud value wins: it is how two devices that generated separately agree.
        if let token = cloud.data(forKey: Self.key), token.count == SyncAuth.tokenLength {
            if local.data(forKey: localKey) != token { local.set(token, forKey: localKey) }
            return token
        }
        if let token = local.data(forKey: localKey), token.count == SyncAuth.tokenLength {
            cloud.set(token, forKey: Self.key)
            return token
        }
        let token = SyncAuth.randomBytes(SyncAuth.tokenLength)
        local.set(token, forKey: localKey)
        cloud.set(token, forKey: Self.key)
        return token
    }
}

public enum DocumentIdentity {
    /// Gives a document saved without an `id` one that byte-identical copies on other devices
    /// also arrive at. Save the document afterwards so the identity survives later edits.
    /// New documents should be given `UUID()` when they are created.
    public static func ensureIdentity(of document: inout CircuitDocument) throws {
        guard document.id == nil else { return }
        var hasher = SHA256()
        hasher.update(data: Data("circuitsync.legacy-document".utf8))
        hasher.update(data: try SyncCoding.encode(document))
        document.id = uuid(from: Data(hasher.finalize()))
    }

    /// The truncated hash advertised over Bonjour, so the identifier itself is never broadcast.
    public static func advertisementHash(for documentID: UUID) -> String {
        SHA256.hash(data: Data("circuitsync.doc.\(documentID.uuidString)".utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func uuid(from data: Data) -> UUID {
        var b = [UInt8](data.prefix(16))
        b[6] = (b[6] & 0x0F) | 0x80
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

/// HMAC challenge-response and per-connection key derivation.
public enum SyncAuth {
    public static let tokenLength = 32
    public static let nonceLength = 32

    public static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// Proof that the prover holds the account token, bound to this document, both nonces and
    /// the direction, so it cannot be replayed or reflected.
    public static func proof(
        token: Data, documentID: UUID,
        verifierNonce: Data, proverNonce: Data,
        proverID: UUID, verifierID: UUID
    ) -> Data {
        let message = transcript(documentID, verifierNonce, proverNonce, proverID, verifierID)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: token)))
    }

    public static func verify(
        _ proof: Data, token: Data, documentID: UUID,
        verifierNonce: Data, proverNonce: Data,
        proverID: UUID, verifierID: UUID
    ) -> Bool {
        let message = transcript(documentID, verifierNonce, proverNonce, proverID, verifierID)
        return HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: message, using: SymmetricKey(data: token))
    }

    /// Both ends derive the same key; it changes on every connection.
    public static func sessionKey(token: Data, documentID: UUID, nonces: (Data, Data)) -> SymmetricKey {
        let ordered = nonces.0.lexicographicallyPrecedes(nonces.1) ? nonces.0 + nonces.1 : nonces.1 + nonces.0
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: token),
            salt: ordered,
            info: Data("circuitsync.session.\(documentID.uuidString)".utf8),
            outputByteCount: 32
        )
    }

    /// The secret a host and an approved guest share: ephemeral Curve25519 agreement through
    /// HKDF-SHA256. It takes the account token's place between those two devices, so each
    /// connection still proves possession and derives its own AES-GCM key.
    ///
    /// This protects against eavesdroppers. It does not authenticate who is asking: a name is
    /// whatever the other device says it is.
    public static func joinSecret(
        privateKey: Curve25519.KeyAgreement.PrivateKey, remotePublicKey: Data,
        documentID: UUID, guestID: UUID, hostID: UUID
    ) throws -> Data {
        guard remotePublicKey.count == 32,
              let remote = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: remotePublicKey),
              let shared = try? privateKey.sharedSecretFromKeyAgreement(with: remote),
              // A low-order point would make the "secret" public knowledge.
              shared.withUnsafeBytes({ $0.contains { $0 != 0 } })
        else { throw SyncError.invalidPublicKey }
        let own = privateKey.publicKey.rawRepresentation
        let salt = own.lexicographicallyPrecedes(remotePublicKey) ? own + remotePublicKey : remotePublicKey + own
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: salt,
            sharedInfo: Data("circuitsync.join.v1|\(documentID.uuidString)|\(guestID.uuidString)|\(hostID.uuidString)".utf8),
            outputByteCount: tokenLength)
        return key.withUnsafeBytes { Data($0) }
    }

    private static func transcript(_ documentID: UUID, _ a: Data, _ b: Data, _ prover: UUID, _ verifier: UUID) -> Data {
        var data = Data("circuitsync.proof.v1|\(documentID.uuidString)|\(prover.uuidString)|\(verifier.uuidString)|".utf8)
        data.append(a)
        data.append(b)
        return data
    }
}
