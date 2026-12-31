import Foundation
import Security

/// Abstraction over `NSUbiquitousKeyValueStore` so `SyncedSettingsStore` can be unit-tested
/// deterministically without touching the system iCloud container.
@MainActor
public protocol CloudKeyValueBacking: AnyObject {
    func object(forKey aKey: String) -> Any?
    func set(_ anObject: Any?, forKey aKey: String)
    func removeObject(forKey aKey: String)
    @discardableResult func synchronize() -> Bool
}

@MainActor
private final class SystemUbiquitousKeyValueBacking: CloudKeyValueBacking {
    private let store: NSUbiquitousKeyValueStore

    init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
    }

    func object(forKey aKey: String) -> Any? { store.object(forKey: aKey) }
    func set(_ anObject: Any?, forKey aKey: String) { store.set(anObject, forKey: aKey) }
    func removeObject(forKey aKey: String) { store.removeObject(forKey: aKey) }
    @discardableResult func synchronize() -> Bool { store.synchronize() }
}

/// Syncs user preferences between `UserDefaults` and `NSUbiquitousKeyValueStore` (iCloud KVS)
/// while keeping machine-local settings (CLI paths, window frames, sidebar widths) local-only.
///
/// Any synced key can be overridden on this device: it then neither pushes to nor pulls from iCloud.
///
/// Gracefully degrades on ad-hoc / unentitled builds without crashing or spamming console logs.
@MainActor
public final class SyncedSettingsStore: ObservableObject {
    public static let shared = SyncedSettingsStore()

    public static let didPullRemoteChangesNotification = Notification.Name("BreadboardStudio.syncedSettingsDidPullRemoteChanges")

    public static let favoriteComponentIDsKey = "studio.favoriteComponentIDs"
    public static let crosshairModeKey = "studio.crosshairMode"
    /// Which synced keys are overridden on this device. Never written to iCloud.
    public static let localOverrideKeysKey = "studio.localOverrideKeys"

    /// Keys that sync across Macs and future iPads via iCloud Key-Value Storage.
    /// Machine-local settings (`studio.leftWidth`, `studio.rightWidth`, CLI paths, window frames)
    /// are intentionally excluded.
    public static let syncedKeys: Set<String> = [
        // Appearance & rendering
        "studio.themePreset",
        "studio.theme",
        "studio.renderStyle",
        "studio.breadboardFinish",
        // Canvas & grid
        "studio.gridStyle",
        "studio.gridOpacity",
        "studio.majorGridInterval",
        "studio.crosshairMode",
        "studio.showFullCrosshair",
        "studio.snapToGrid",
        "studio.allowFreeForm",
        "studio.allowFreeFormPlacement",
        "studio.showMiniMap",
        "studio.showPinLabels",
        "studio.showDesignators",
        "studio.showValues",
        "studio.showTooltips",
        "studio.highlightNet",
        "studio.zoomSensitivity",
        "studio.invertScrollZoom",
        // Wiring
        "studio.autoWire",
        "studio.routingStyle",
        "studio.wireRoutingStyle",
        "studio.wireColor",
        "studio.wireThickness",
        "studio.routingMode",
        "studio.crossingStyle",
        "studio.cornerStyle",
        "studio.junctionDots",
        "studio.currentDirection",
        "studio.defaultLengthUnit",
        "studio.defaultGridSpacing",
        // Simulation
        "studio.simulationSpeed",
        "studio.showCurrentFlow",
        "studio.currentFlowSpeed",
        "studio.showVoltageColors",
        // General & export
        "studio.confirmBreadboardDelete",
        "studio.showToasts",
        "studio.zoomToFitOnLoad",
        "studio.exportScale",
        "studio.exportGrid",
        "studio.exportSimulation",
        "studio.bomFormat",
        // Startup, saving, input, simulation, board and export
        "studio.launchBehavior",
        "studio.newDocumentKind",
        "studio.newBoardKind",
        "studio.autosave",
        "studio.autosaveInterval",
        "studio.undoDepth",
        "studio.toastDuration",
        "studio.mouseWheelZooms",
        "studio.boxSelection",
        "studio.hapticFeedback",
        "studio.wireToolStaysActive",
        "studio.simulationAccuracy",
        "studio.integrationMethod",
        "studio.ambientTemperature",
        "studio.pauseInBackground",
        "studio.problemLevel",
        "studio.scopeSamples",
        "studio.pcbTrackWidth",
        "studio.pcbClearance",
        "studio.pcbViaDiameter",
        "studio.pcbViaDrill",
        "studio.exportAppearance",
        "studio.revealExports",
        // Library favorites
        "studio.favoriteComponentIDs",
    ]

    /// Keys that must remain strictly machine-local.
    public static let localOnlyKeys: Set<String> = [
        "studio.leftWidth",
        "studio.rightWidth",
        "studio.localOverrideKeys",
    ]

    public enum SyncStatus: Equatable, Sendable {
        case active
        case localOnly

        public var label: String {
            switch self {
            case .active:    return "Active"
            case .localOnly: return "Local Only"
            }
        }

        public var detail: String {
            switch self {
            case .active:    return "Syncing preferences via iCloud"
            case .localOnly: return "iCloud KVS unavailable in this build"
            }
        }
    }

    @Published public private(set) var status: SyncStatus
    @Published public private(set) var favoriteComponentIDs: [String] = []
    @Published public private(set) var overriddenKeys: Set<String> = []

    private let defaults: UserDefaults
    private let cloud: (any CloudKeyValueBacking)?
    private var externalChangeObserver: NSObjectProtocol?

    public init(
        defaults: UserDefaults = .standard,
        cloud: (any CloudKeyValueBacking)? = nil,
        observeSystemStore: Bool = true
    ) {
        self.defaults = defaults
        // Loaded before the first pull so launch never clobbers an overridden value.
        self.overriddenKeys = Set(defaults.stringArray(forKey: Self.localOverrideKeysKey) ?? [])
            .filter(Self.isSyncedKey)

        if let cloud {
            self.cloud = cloud
            self.status = .active
        } else if observeSystemStore, Self.hasICloudKVSEntitlement() {
            let systemStore = NSUbiquitousKeyValueStore.default
            self.cloud = SystemUbiquitousKeyValueBacking(store: systemStore)
            self.status = .active
            systemStore.synchronize()
            externalChangeObserver = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: systemStore,
                queue: .main
            ) { [weak self] notification in
                let changed = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
                _ = MainActor.assumeIsolated {
                    self?.pullRemoteChanges(changedKeys: changed)
                }
            }
        } else {
            self.cloud = nil
            self.status = .localOnly
        }

        self.favoriteComponentIDs = Self.readFavorites(from: defaults)
        if self.cloud != nil {
            pullRemoteChanges(changedKeys: nil, notify: false)
            self.favoriteComponentIDs = Self.readFavorites(from: defaults)
        }
    }

    isolated deinit {
        if let externalChangeObserver {
            NotificationCenter.default.removeObserver(externalChangeObserver)
        }
    }

    // MARK: - Entitlement Detection

    /// Checks for `com.apple.developer.ubiquity-kvstore-identifier` without touching
    /// `NSUbiquitousKeyValueStore.default` on ad-hoc / unentitled builds.
    private static func hasICloudKVSEntitlement() -> Bool {
#if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        guard let value = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.ubiquity-kvstore-identifier" as CFString,
            nil
        ) else {
            return false
        }
        if let str = value as? String {
            return !str.isEmpty
        }
        return false
#else
        // iOS can't read its own entitlements; the app declares the capability in Info.plist.
        return Bundle.main.object(forInfoDictionaryKey: "BSUsesICloudKeyValueStore") as? Bool ?? false
#endif
    }

    // MARK: - Read / Write

    public static func isSyncedKey(_ key: String) -> Bool {
        syncedKeys.contains(key) && !localOnlyKeys.contains(key)
    }

    public func object(forKey key: String) -> Any? {
        if let local = defaults.object(forKey: key) {
            return local
        }
        if syncs(key), let remote = cloud?.object(forKey: key) {
            defaults.set(remote, forKey: key)
            return remote
        }
        return nil
    }

    public func string(forKey key: String) -> String? {
        object(forKey: key) as? String
    }

    public func set(_ value: Any?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }

        if syncs(key), let cloud {
            if let value {
                cloud.set(value, forKey: key)
            } else {
                cloud.removeObject(forKey: key)
            }
            cloud.synchronize()
        }

        if key == Self.favoriteComponentIDsKey {
            favoriteComponentIDs = Self.readFavorites(from: defaults)
        }
    }

    public func removeObject(forKey key: String) {
        defaults.removeObject(forKey: key)
        if syncs(key), let cloud {
            cloud.removeObject(forKey: key)
            cloud.synchronize()
        }
        if key == Self.favoriteComponentIDsKey {
            favoriteComponentIDs = []
        }
    }

    /// Whether reads and writes of `key` currently go through iCloud.
    private func syncs(_ key: String) -> Bool {
        Self.isSyncedKey(key) && !overriddenKeys.contains(key)
    }

    // MARK: - Local Overrides

    public func isLocallyOverridden(_ key: String) -> Bool {
        overriddenKeys.contains(key)
    }

    /// Turning an override on keeps the current value on this device. Turning it off
    /// restores the iCloud value, if there is one, and posts the remote-change notification.
    public func setLocalOverride(_ overridden: Bool, forKey key: String) {
        setLocalOverride(overridden, forKeys: [key])
    }

    /// Changes several keys before notifying once, so listeners never see half of a setting.
    public func setLocalOverride(_ overridden: Bool, forKeys keys: some Sequence<String>) {
        let changed = keys.filter { Self.isSyncedKey($0) && overriddenKeys.contains($0) != overridden }
        guard !changed.isEmpty else { return }

        if overridden {
            // Reading adopts the iCloud value when nothing is stored locally yet.
            for key in changed { _ = object(forKey: key) }
            overriddenKeys.formUnion(changed)
        } else {
            overriddenKeys.subtract(changed)
        }

        if overriddenKeys.isEmpty {
            defaults.removeObject(forKey: Self.localOverrideKeysKey)
        } else {
            defaults.set(overriddenKeys.sorted(), forKey: Self.localOverrideKeysKey)
        }

        if !overridden {
            pullRemoteChanges(changedKeys: changed)
        }
    }

    public func resetAllLocalOverrides() {
        setLocalOverride(false, forKeys: overriddenKeys)
    }

    // MARK: - Favorites

    public func isFavorite(_ typeID: String) -> Bool {
        favoriteComponentIDs.contains(typeID)
    }

    @discardableResult
    public func toggleFavorite(_ typeID: String) -> Bool {
        var list = favoriteComponentIDs
        let isNowFavorite: Bool
        if let idx = list.firstIndex(of: typeID) {
            list.remove(at: idx)
            isNowFavorite = false
        } else {
            list.insert(typeID, at: 0)
            isNowFavorite = true
        }
        set(list, forKey: Self.favoriteComponentIDsKey)
        return isNowFavorite
    }

    private static func readFavorites(from defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: favoriteComponentIDsKey) ?? []
    }

    // MARK: - Remote Pull

    /// Pulls changed synced keys from the cloud backing into `UserDefaults` and notifies listeners.
    @discardableResult
    public func pullRemoteChanges(changedKeys: [String]? = nil, notify: Bool = true) -> [String] {
        guard let cloud else { return [] }
        let keysToCheck = changedKeys.map { $0.filter(Self.isSyncedKey) } ?? Array(Self.syncedKeys)
        var applied: [String] = []

        for key in keysToCheck where syncs(key) {
            guard let remoteValue = cloud.object(forKey: key) else { continue }
            defaults.set(remoteValue, forKey: key)
            applied.append(key)
        }

        if applied.contains(Self.favoriteComponentIDsKey) {
            favoriteComponentIDs = Self.readFavorites(from: defaults)
        }

        if notify, !applied.isEmpty {
            NotificationCenter.default.post(
                name: Self.didPullRemoteChangesNotification,
                object: self,
                userInfo: ["changedKeys": applied]
            )
        }
        return applied
    }
}
