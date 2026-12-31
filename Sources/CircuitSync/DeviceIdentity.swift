import Foundation

/// Who this installation is to the other devices it shares with.
public enum DeviceIdentity {
    static let installIDKey = "circuitsync.installID"
    static let hardwareKey = "circuitsync.installHardware"
    /// The name the user chose for this device. Never synced between devices.
    public static let customNameKey = "shareNearbyDeviceName"

    /// The same identifier for every session and relaunch of this installation.
    ///
    /// - Parameter hardware: something that differs between two machines, such as
    ///   `identifierForVendor`. A backup restored onto new hardware then gets its own identity.
    public static func installID(defaults: UserDefaults = .standard, hardware: String? = nil) -> UUID {
        if let saved = defaults.string(forKey: installIDKey).flatMap(UUID.init(uuidString:)) {
            let savedHardware = defaults.string(forKey: hardwareKey)
            if hardware == nil || savedHardware == nil || savedHardware == hardware {
                if let hardware, savedHardware == nil { defaults.set(hardware, forKey: hardwareKey) }
                return saved
            }
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: installIDKey)
        defaults.set(hardware, forKey: hardwareKey)
        return id
    }

    /// "Sam · iPhone 17 Pro", or just the model when no name was chosen.
    public static func displayName(custom: String?, model: String) -> String {
        let custom = custom?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !custom.isEmpty, custom != model else { return model }
        return "\(custom.prefix(40)) · \(model)"
    }

    /// A short code that tells apart two devices with the same name.
    public static func tag(for id: UUID) -> String { String(id.uuidString.prefix(4)) }

    /// Names ready to show. Devices that would read the same get their tag appended;
    /// entries for one device keep one name.
    public static func disambiguated(_ devices: [(id: UUID, name: String)]) -> [UUID: String] {
        var idsByName: [String: Set<UUID>] = [:]
        for device in devices { idsByName[device.name, default: []].insert(device.id) }
        var result: [UUID: String] = [:]
        for device in devices {
            let clashes = (idsByName[device.name]?.count ?? 0) > 1
            result[device.id] = clashes ? "\(device.name) (\(tag(for: device.id)))" : device.name
        }
        return result
    }

    /// The marketing name for an Apple hardware identifier such as "iPhone18,1".
    public static func modelName(hardwareIdentifier: String) -> String? { models[hardwareIdentifier] }

    private static let models: [String: String] = {
        let names: [(String, [String])] = [
            ("iPhone X", ["iPhone10,3", "iPhone10,6"]),
            ("iPhone 8", ["iPhone10,1", "iPhone10,4"]), ("iPhone 8 Plus", ["iPhone10,2", "iPhone10,5"]),
            ("iPhone XR", ["iPhone11,8"]), ("iPhone XS", ["iPhone11,2"]),
            ("iPhone XS Max", ["iPhone11,4", "iPhone11,6"]),
            ("iPhone 11", ["iPhone12,1"]), ("iPhone 11 Pro", ["iPhone12,3"]),
            ("iPhone 11 Pro Max", ["iPhone12,5"]), ("iPhone SE", ["iPhone12,8", "iPhone14,6"]),
            ("iPhone 12 mini", ["iPhone13,1"]), ("iPhone 12", ["iPhone13,2"]),
            ("iPhone 12 Pro", ["iPhone13,3"]), ("iPhone 12 Pro Max", ["iPhone13,4"]),
            ("iPhone 13 mini", ["iPhone14,4"]), ("iPhone 13", ["iPhone14,5"]),
            ("iPhone 13 Pro", ["iPhone14,2"]), ("iPhone 13 Pro Max", ["iPhone14,3"]),
            ("iPhone 14", ["iPhone14,7"]), ("iPhone 14 Plus", ["iPhone14,8"]),
            ("iPhone 14 Pro", ["iPhone15,2"]), ("iPhone 14 Pro Max", ["iPhone15,3"]),
            ("iPhone 15", ["iPhone15,4"]), ("iPhone 15 Plus", ["iPhone15,5"]),
            ("iPhone 15 Pro", ["iPhone16,1"]), ("iPhone 15 Pro Max", ["iPhone16,2"]),
            ("iPhone 16 Pro", ["iPhone17,1"]), ("iPhone 16 Pro Max", ["iPhone17,2"]),
            ("iPhone 16", ["iPhone17,3"]), ("iPhone 16 Plus", ["iPhone17,4"]), ("iPhone 16e", ["iPhone17,5"]),
            ("iPhone 17 Pro", ["iPhone18,1"]), ("iPhone 17 Pro Max", ["iPhone18,2"]),
            ("iPhone 17", ["iPhone18,3"]), ("iPhone Air", ["iPhone18,4"]), ("iPhone 17e", ["iPhone18,5"]),
            ("iPhone 18 Pro", ["iPhone19,2"]), ("iPhone 18 Pro Max", ["iPhone19,3"]),
            ("iPhone Duo", ["iPhone19,4"]),
            ("iPad (7th generation)", ["iPad7,11", "iPad7,12"]),
            ("iPad (8th generation)", ["iPad11,6", "iPad11,7"]),
            ("iPad (9th generation)", ["iPad12,1", "iPad12,2"]),
            ("iPad (10th generation)", ["iPad13,18", "iPad13,19"]),
            ("iPad (A16)", ["iPad15,7", "iPad15,8"]),
            ("iPad mini (5th generation)", ["iPad11,1", "iPad11,2"]),
            ("iPad mini (6th generation)", ["iPad14,1", "iPad14,2"]),
            ("iPad mini (A17 Pro)", ["iPad16,1", "iPad16,2"]),
            ("iPad mini (A20 Pro)", ["iPad19,1", "iPad19,2"]),
            ("iPad Air (3rd generation)", ["iPad11,3", "iPad11,4"]),
            ("iPad Air (4th generation)", ["iPad13,1", "iPad13,2"]),
            ("iPad Air (5th generation)", ["iPad13,16", "iPad13,17"]),
            ("iPad Air 11-inch (M2)", ["iPad14,8", "iPad14,9"]),
            ("iPad Air 13-inch (M2)", ["iPad14,10", "iPad14,11"]),
            ("iPad Air 11-inch (M3)", ["iPad15,3", "iPad15,4"]),
            ("iPad Air 13-inch (M3)", ["iPad15,5", "iPad15,6"]),
            ("iPad Air 11-inch (M4)", ["iPad16,8", "iPad16,9"]),
            ("iPad Air 13-inch (M4)", ["iPad16,10", "iPad16,11"]),
            ("iPad Pro 11-inch (1st generation)", ["iPad8,1", "iPad8,2", "iPad8,3", "iPad8,4"]),
            ("iPad Pro 12.9-inch (3rd generation)", ["iPad8,5", "iPad8,6", "iPad8,7", "iPad8,8"]),
            ("iPad Pro 11-inch (2nd generation)", ["iPad8,9", "iPad8,10"]),
            ("iPad Pro 12.9-inch (4th generation)", ["iPad8,11", "iPad8,12"]),
            ("iPad Pro 11-inch (3rd generation)", ["iPad13,4", "iPad13,5", "iPad13,6", "iPad13,7"]),
            ("iPad Pro 12.9-inch (5th generation)", ["iPad13,8", "iPad13,9", "iPad13,10", "iPad13,11"]),
            ("iPad Pro 11-inch (4th generation)", ["iPad14,3", "iPad14,4"]),
            ("iPad Pro 12.9-inch (6th generation)", ["iPad14,5", "iPad14,6"]),
            ("iPad Pro 11-inch (M4)", ["iPad16,3", "iPad16,4"]),
            ("iPad Pro 13-inch (M4)", ["iPad16,5", "iPad16,6"]),
            ("iPad Pro 11-inch (M5)", ["iPad17,1", "iPad17,2"]),
            ("iPad Pro 13-inch (M5)", ["iPad17,3", "iPad17,4"]),
        ]
        return Dictionary(names.flatMap { name, ids in ids.map { ($0, name) } }, uniquingKeysWith: { a, _ in a })
    }()
}
