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
