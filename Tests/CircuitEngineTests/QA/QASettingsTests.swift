import Foundation
import Testing
@testable import BreadboardStudioApp

@MainActor
private final class QACloud: CloudKeyValueBacking {
    var storage: [String: Any] = [:]
    func object(forKey aKey: String) -> Any? { storage[aKey] }
    func set(_ anObject: Any?, forKey aKey: String) { storage[aKey] = anObject }
    func removeObject(forKey aKey: String) { storage[aKey] = nil }
    @discardableResult func synchronize() -> Bool { true }
}

@MainActor
@Suite("QA: iCloud settings sync")
struct QASettingsSyncTests {
    private func store(_ cloud: QACloud) -> (SyncedSettingsStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: "qa.cloud.\(UUID().uuidString)")!
        return (SyncedSettingsStore(defaults: defaults, cloud: cloud, observeSystemStore: false), defaults)
    }

    @Test(arguments: await SyncedSettingsStore.syncedKeys.sorted())
    func syncedKeyTravelsToAnotherDevice(key: String) {
        let cloud = QACloud()
        let (first, _) = store(cloud)
        let (second, defaults) = store(cloud)
        first.set("qa-value", forKey: key)
        second.pullRemoteChanges(changedKeys: [key], notify: false)
        #expect(defaults.string(forKey: key) == "qa-value")
    }

    @Test(arguments: await SyncedSettingsStore.syncedKeys.sorted())
    func overriddenKeyStaysOnThisDevice(key: String) {
        let cloud = QACloud()
        let (local, defaults) = store(cloud)
        local.set("shared", forKey: key)
        local.setLocalOverride(true, forKey: key)
        local.set("mine", forKey: key)
        #expect(cloud.storage[key] as? String == "shared", "an override must not be pushed")
        cloud.storage[key] = "theirs"
        local.pullRemoteChanges(changedKeys: [key], notify: false)
        #expect(defaults.string(forKey: key) == "mine", "a pull must not replace an override")
        local.resetAllLocalOverrides()
        #expect(!local.isLocallyOverridden(key))
        #expect(defaults.string(forKey: key) == "theirs", "reset restores the shared value")
    }

    @Test(arguments: ["studio.leftWidth", "studio.rightWidth", "studio.ai.cliPath", "studio.ai.apiKey", "studio.liveLANSync", "NSWindow Frame StudioWindow"])
    func machineLocalKeyNeverReachesTheCloud(key: String) {
        let cloud = QACloud()
        let (local, _) = store(cloud)
        local.set("private", forKey: key)
        #expect(cloud.storage[key] == nil)
        cloud.storage[key] = "remote"
        local.pullRemoteChanges(changedKeys: [key], notify: false)
        #expect(local.string(forKey: key) == "private")
    }

    @Test(arguments: ["circuit", "", "👍"])
    func favouritesToggleAndTravel(typeID: String) {
        let cloud = QACloud()
        let (first, _) = store(cloud)
        let (second, _) = store(cloud)
        first.toggleFavorite(typeID)
        second.pullRemoteChanges(notify: false)
        #expect(second.isFavorite(typeID) == first.isFavorite(typeID))
    }

    @Test(arguments: [(-1.0, 0.0), (0, 0), (0.4, 0.4), (1, 1), (7, 1)])
    func gridOpacityIsClamped(row: (Double, Double)) {
        let settings = qaSettings()
        settings.gridOpacity = row.0
        #expect(settings.gridOpacity == row.1)
    }
}
