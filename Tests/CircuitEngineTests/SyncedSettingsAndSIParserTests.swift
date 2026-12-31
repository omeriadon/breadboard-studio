import Foundation
import Testing
@testable import BreadboardStudioApp
@testable import CircuitCore

@MainActor
private final class MockCloudKeyValueBacking: CloudKeyValueBacking {
    var storage: [String: Any] = [:]
    var synchronizeCallCount = 0

    func object(forKey aKey: String) -> Any? { storage[aKey] }
    func set(_ anObject: Any?, forKey aKey: String) {
        if let anObject {
            storage[aKey] = anObject
        } else {
            storage.removeValue(forKey: aKey)
        }
    }
    func removeObject(forKey aKey: String) { storage.removeValue(forKey: aKey) }
    @discardableResult func synchronize() -> Bool {
        synchronizeCallCount += 1
        return true
    }
}

@Suite("SyncedSettingsStore, SIValueParser & Live Tuning")
struct SyncedSettingsAndSIParserTests {

    // MARK: - SyncedSettingsStore

    @Test("Synced settings write to both UserDefaults and cloud, while local-only keys stay local")
    @MainActor
    func syncedVsLocalOnlyKeys() {
        let suiteName = "test.synced.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mockCloud = MockCloudKeyValueBacking()
        let store = SyncedSettingsStore(defaults: defaults, cloud: mockCloud, observeSystemStore: false)
        #expect(store.status == .active)

        store.set("midnight", forKey: "studio.themePreset")
        store.set(320.0, forKey: "studio.leftWidth")
        store.set(340.0, forKey: "studio.rightWidth")

        #expect(defaults.string(forKey: "studio.themePreset") == "midnight")
        #expect(mockCloud.storage["studio.themePreset"] as? String == "midnight")

        // Machine-local sidebar widths must NEVER sync to iCloud KVS.
        #expect(defaults.double(forKey: "studio.leftWidth") == 320.0)
        #expect(defaults.double(forKey: "studio.rightWidth") == 340.0)
        #expect(mockCloud.storage["studio.leftWidth"] == nil)
        #expect(mockCloud.storage["studio.rightWidth"] == nil)
    }

    @Test("Remote iCloud KVS pull updates UserDefaults and reloads StudioSettings live")
    @MainActor
    func remotePullReloadsSettings() {
        let suiteName = "test.remotepull.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mockCloud = MockCloudKeyValueBacking()
        let store = SyncedSettingsStore(defaults: defaults, cloud: mockCloud, observeSystemStore: false)
        let settings = StudioSettings(defaults: defaults, syncedStore: store)

        #expect(settings.showMiniMap == true)
        #expect(settings.majorGridInterval == 5)

        // Simulate another Mac pushing changes to iCloud KVS.
        mockCloud.storage["studio.showMiniMap"] = false
        mockCloud.storage["studio.majorGridInterval"] = 8
        mockCloud.storage["studio.favoriteComponentIDs"] = ["resistor", "led_red"]

        let applied = store.pullRemoteChanges(
            changedKeys: ["studio.showMiniMap", "studio.majorGridInterval", "studio.favoriteComponentIDs", "studio.leftWidth"]
        )
        #expect(applied.contains("studio.showMiniMap"))
        #expect(applied.contains("studio.majorGridInterval"))
        #expect(!applied.contains("studio.leftWidth"))

        #expect(settings.showMiniMap == false)
        #expect(settings.majorGridInterval == 8)
        #expect(store.favoriteComponentIDs == ["resistor", "led_red"])
    }

    @Test("Favorites toggle persists and syncs")
    @MainActor
    func favoritesToggle() {
        let suiteName = "test.favorites.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mockCloud = MockCloudKeyValueBacking()
        let store = SyncedSettingsStore(defaults: defaults, cloud: mockCloud, observeSystemStore: false)

        #expect(store.toggleFavorite("resistor") == true)
        #expect(store.toggleFavorite("capacitor_ceramic") == true)
        #expect(store.favoriteComponentIDs == ["capacitor_ceramic", "resistor"])
        #expect(mockCloud.storage[SyncedSettingsStore.favoriteComponentIDsKey] as? [String] == ["capacitor_ceramic", "resistor"])

        #expect(store.toggleFavorite("resistor") == false)
        #expect(store.favoriteComponentIDs == ["capacitor_ceramic"])
    }

    @Test("Local-only fallback works without cloud backing")
    @MainActor
    func localOnlyFallback() {
        let suiteName = "test.localonly.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SyncedSettingsStore(defaults: defaults, cloud: nil, observeSystemStore: false)
        #expect(store.status == .localOnly)
        store.set("dark", forKey: "studio.theme")
        #expect(store.string(forKey: "studio.theme") == "dark")
    }

    // MARK: - Local Overrides

    @MainActor
    private func withStore(
        _ body: (UserDefaults, MockCloudKeyValueBacking, SyncedSettingsStore) throws -> Void
    ) rethrows {
        let suiteName = "test.override.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cloud = MockCloudKeyValueBacking()
        try body(defaults, cloud, SyncedSettingsStore(defaults: defaults, cloud: cloud, observeSystemStore: false))
    }

    @Test("An overridden key keeps local writes and removals off iCloud")
    @MainActor
    func overrideStopsPushing() {
        withStore { defaults, cloud, store in
            store.set("dark", forKey: "studio.theme")
            store.setLocalOverride(true, forKey: "studio.theme")
            #expect(store.isLocallyOverridden("studio.theme"))

            store.set("light", forKey: "studio.theme")
            #expect(defaults.string(forKey: "studio.theme") == "light")
            #expect(cloud.storage["studio.theme"] as? String == "dark")

            store.removeObject(forKey: "studio.theme")
            #expect(cloud.storage["studio.theme"] as? String == "dark")
            // Reading an unset overridden key must not adopt the iCloud value.
            #expect(store.object(forKey: "studio.theme") == nil)
        }
    }

    @Test("Enabling an override snapshots the current iCloud value")
    @MainActor
    func overrideSnapshotsValue() {
        withStore { defaults, cloud, store in
            cloud.storage["studio.majorGridInterval"] = 8
            store.setLocalOverride(true, forKey: "studio.majorGridInterval")
            #expect(defaults.integer(forKey: "studio.majorGridInterval") == 8)
        }
    }

    @Test("Remote changes skip overridden keys but still apply to the others, including at launch")
    @MainActor
    func overrideIgnoresRemoteChanges() {
        withStore { defaults, cloud, store in
            let settings = StudioSettings(defaults: defaults, syncedStore: store)
            settings.showMiniMap = true
            settings.majorGridInterval = 5
            settings.setLocalOverride(true, for: .showMiniMap)

            cloud.storage["studio.showMiniMap"] = false
            cloud.storage["studio.majorGridInterval"] = 10
            let applied = store.pullRemoteChanges(changedKeys: nil)

            #expect(!applied.contains("studio.showMiniMap"))
            #expect(settings.showMiniMap == true)
            #expect(settings.majorGridInterval == 10)

            let relaunched = SyncedSettingsStore(defaults: defaults, cloud: cloud, observeSystemStore: false)
            #expect(relaunched.overriddenKeys == ["studio.showMiniMap"])
            #expect(defaults.bool(forKey: "studio.showMiniMap") == true)
        }
    }

    @Test("Disabling an override restores the iCloud value and reloads settings live")
    @MainActor
    func disablingOverrideRestoresRemote() {
        withStore { defaults, cloud, store in
            let settings = StudioSettings(defaults: defaults, syncedStore: store)
            settings.theme = .dark
            settings.setLocalOverride(true, for: .theme)
            settings.theme = .light

            settings.setLocalOverride(false, for: .theme)
            #expect(!store.isLocallyOverridden("studio.theme"))
            #expect(settings.theme == .dark)
            #expect(cloud.storage["studio.theme"] as? String == "dark")

            settings.theme = .system
            #expect(cloud.storage["studio.theme"] as? String == "system")
        }
    }

    @Test("Disabling an override with no iCloud value keeps the local one")
    @MainActor
    func disablingOverrideWithoutRemote() {
        withStore { defaults, cloud, store in
            store.setLocalOverride(true, forKey: "studio.theme")
            store.set("light", forKey: "studio.theme")
            store.setLocalOverride(false, forKey: "studio.theme")
            #expect(defaults.string(forKey: "studio.theme") == "light")
            #expect(cloud.storage["studio.theme"] == nil)
        }
    }

    @Test("resetAllLocalOverrides clears every override and restores iCloud values")
    @MainActor
    func resetAllOverrides() {
        withStore { defaults, cloud, store in
            let settings = StudioSettings(defaults: defaults, syncedStore: store)
            settings.showFullCrosshair = true
            store.set("full", forKey: SyncedSettingsStore.crosshairModeKey)
            settings.wireThickness = 2.0
            settings.setLocalOverride(true, for: .crosshairStyle)
            settings.setLocalOverride(true, for: .wireThickness)
            #expect(settings.overriddenSettingCount == 2)

            settings.showFullCrosshair = false
            store.set("off", forKey: SyncedSettingsStore.crosshairModeKey)
            settings.wireThickness = 4.0

            settings.resetAllLocalOverrides()
            #expect(store.overriddenKeys.isEmpty)
            #expect(settings.overriddenSettingCount == 0)
            #expect(settings.showFullCrosshair == true)
            #expect(store.string(forKey: SyncedSettingsStore.crosshairModeKey) == "full")
            #expect(settings.wireThickness == 2.0)
        }
    }

    @Test("The override set persists on this device, never reaches iCloud, and survives Reset to Defaults")
    @MainActor
    func overrideSetStaysLocal() {
        withStore { defaults, cloud, store in
            let settings = StudioSettings(defaults: defaults, syncedStore: store)
            settings.theme = .dark
            settings.setLocalOverride(true, for: .theme)
            store.setLocalOverride(true, forKey: "studio.leftWidth")

            #expect(defaults.stringArray(forKey: SyncedSettingsStore.localOverrideKeysKey) == ["studio.theme"])
            #expect(cloud.storage[SyncedSettingsStore.localOverrideKeysKey] == nil)
            #expect(!SyncedSettingsStore.isSyncedKey(SyncedSettingsStore.localOverrideKeysKey))

            settings.resetToDefaults()
            #expect(settings.theme == .system)
            #expect(cloud.storage["studio.theme"] as? String == "dark")
            #expect(store.overriddenKeys == ["studio.theme"])
            #expect(defaults.stringArray(forKey: SyncedSettingsStore.localOverrideKeysKey) == ["studio.theme"])
        }
    }

    @Test("Every overridable setting maps to synced keys, and every used key is overridable")
    @MainActor
    func syncedSettingKeyCoverage() {
        let keys = SyncedSetting.allCases.flatMap(\.keys)
        #expect(keys.allSatisfy(SyncedSettingsStore.isSyncedKey))
        // These two are synced but never read by the app.
        let unused: Set = ["studio.wireRoutingStyle", "studio.allowFreeFormPlacement"]
        #expect(Set(keys) == SyncedSettingsStore.syncedKeys.subtracting(unused))
    }

    @Test("gridOpacity defaults to 1.0, clamps to 0.0...1.0, syncs via iCloud, and supports local override")
    @MainActor
    func gridOpacityDefaultClampingSyncAndOverride() {
        withStore { defaults, cloud, store in
            let settings = StudioSettings(defaults: defaults, syncedStore: store)
            #expect(settings.gridOpacity == 1.0)
            #expect(SyncedSetting.gridOpacity.keys == ["studio.gridOpacity"])
            #expect(SyncedSettingsStore.isSyncedKey("studio.gridOpacity"))

            // Clamping out-of-range and non-finite values
            settings.gridOpacity = -0.5
            #expect(settings.gridOpacity == 0.0)
            #expect(cloud.storage["studio.gridOpacity"] as? Double == 0.0)

            settings.gridOpacity = 1.75
            #expect(settings.gridOpacity == 1.0)
            #expect(cloud.storage["studio.gridOpacity"] as? Double == 1.0)

            settings.gridOpacity = .nan
            #expect(settings.gridOpacity == 1.0)

            // Valid value pushes to UserDefaults and iCloud
            settings.gridOpacity = 0.42
            #expect(abs(settings.gridOpacity - 0.42) < 1e-9)
            #expect(abs((defaults.double(forKey: "studio.gridOpacity")) - 0.42) < 1e-9)
            #expect(abs(((cloud.storage["studio.gridOpacity"] as? Double) ?? -1) - 0.42) < 1e-9)

            // Remote iCloud pull updates StudioSettings live (and clamps)
            cloud.storage["studio.gridOpacity"] = 0.65
            let applied = store.pullRemoteChanges(changedKeys: ["studio.gridOpacity"])
            #expect(applied == ["studio.gridOpacity"])
            #expect(abs(settings.gridOpacity - 0.65) < 1e-9)

            // Local device override isolates writes and ignores remote changes
            settings.setLocalOverride(true, for: .gridOpacity)
            #expect(settings.isLocallyOverridden(.gridOpacity))

            settings.gridOpacity = 0.2
            #expect(abs(settings.gridOpacity - 0.2) < 1e-9)
            #expect(abs(((cloud.storage["studio.gridOpacity"] as? Double) ?? -1) - 0.65) < 1e-9)

            cloud.storage["studio.gridOpacity"] = 0.85
            let skipped = store.pullRemoteChanges(changedKeys: ["studio.gridOpacity"])
            #expect(!skipped.contains("studio.gridOpacity"))
            #expect(abs(settings.gridOpacity - 0.2) < 1e-9)

            // Turning override off restores the remote iCloud value
            settings.setLocalOverride(false, for: .gridOpacity)
            #expect(!settings.isLocallyOverridden(.gridOpacity))
            #expect(abs(settings.gridOpacity - 0.85) < 1e-9)
        }
    }

    // MARK: - SIValueParser

    @Test("SIValueParser parses standard engineering units and shorthand")
    func siValueParserExamples() throws {
        let cases: [(String, Double)] = [
            ("4.7k", 4700),
            ("4.7 kΩ", 4700),
            ("4k7", 4700),
            ("100n", 1e-7),
            ("100nF", 1e-7),
            ("10u", 1e-5),
            ("10µF", 1e-5),
            ("2.2M", 2.2e6),
            ("2M2", 2.2e6),
            ("3.3V", 3.3),
            ("1kHz", 1000),
            ("50%", 0.5),
            ("4R7", 4.7),
            ("220", 220),
            ("1e-6", 1e-6),
            ("-20°C", -20),
            ("50cm", 50),
            ("100mA", 0.1),
            ("22pF", 22e-12),
            ("1.5GHz", 1.5e9),
        ]

        for (input, expected) in cases {
            let parsed = try #require(SIValueParser.parse(input), "Failed to parse \(input)")
            let tolerance = max(abs(expected) * 1e-9, 1e-15)
            #expect(abs(parsed - expected) <= tolerance, "Expected \(input) -> \(expected), got \(parsed)")
        }

        #expect(SIValueParser.parse("") == nil)
        #expect(SIValueParser.parse("abc") == nil)
        #expect(SIValueParser.parse("10xyz") == nil)
    }

    // MARK: - PrimaryEditableProperty & LiveTunableResolver

    @Test("PrimaryEditableProperty resolves primary numeric properties cleanly")
    @MainActor
    func primaryEditablePropertyResolution() throws {
        let resistorDesc = try #require(ComponentCatalog.shared.descriptor(for: "resistor"))
        let r1 = ComponentInstance(typeID: "resistor", label: "R1", position: .zero, properties: ["resistance": .double(4700)])
        let rProp = try #require(StudioViewModel.resolvePrimaryEditableProperty(component: r1, descriptor: resistorDesc))
        #expect(rProp.spec.key == "resistance")
        #expect(rProp.unit == "Ω")

        let groundDesc = try #require(ComponentCatalog.shared.descriptor(for: "ground"))
        let gnd = ComponentInstance(typeID: "ground", label: "GND1", position: .zero)
        #expect(StudioViewModel.resolvePrimaryEditableProperty(component: gnd, descriptor: groundDesc) == nil)
    }

    @Test("LiveTunableResolver resolves all tunable components and ignores non-tunable ones")
    @MainActor
    func liveTunableResolverCoverage() throws {
        let tunableIDs = [
            "potentiometer",
            "potentiometer_slide",
            "dc_voltage_source",
            "battery_9v",
            "battery_pack_aa",
            "coin_cell_3v",
            "function_generator",
            "solar_cell",
            "sensor_tmp36",
            "sensor_hcsr04",
            "photoresistor",
        ]
        let doc = CircuitDocument()
        for typeID in tunableIDs {
            let instance = ComponentInstance(typeID: typeID, label: "U1", position: .zero)
            let target = try #require(LiveTunableResolver.resolve(for: instance, in: doc), "Expected \(typeID) to be live-tunable")
            let midPos = target.sliderPosition(for: target.currentValue)
            let roundTrip = target.value(forSliderPosition: midPos)
            #expect(abs(roundTrip - target.currentValue) <= max(abs(target.currentValue) * 1e-6, 1e-6))
        }

        // Non-tunable parts should not show the live tuning pill.
        for typeID in ["resistor", "ground", "led_red"] {
            let instance = ComponentInstance(typeID: typeID, label: "X1", position: .zero)
            #expect(LiveTunableResolver.resolve(for: instance, in: doc) == nil)
        }
    }
}
