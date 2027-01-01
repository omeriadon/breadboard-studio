// The private half of `Haptics`. To ship without private API, remove the
// `.define("PRIVATE_HAPTICS")` line in Package.swift.
#if os(macOS) && PRIVATE_HAPTICS
import Foundation
import IOKit

/// Drives the Force Touch actuator through MultitouchSupport, which offers more distinct
/// clicks than AppKit does. Every symbol is looked up while running, so a macOS release that
/// drops one leaves the app on the public API instead of failing to launch.
@MainActor
final class TrackpadActuator {
    static let shared = TrackpadActuator()

    private typealias CreateList = @convention(c) () -> Unmanaged<CFMutableArray>?
    private typealias GetDeviceID = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
    private typealias CreateActuator = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias Open = @convention(c) (CFTypeRef) -> IOReturn
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float32, Float32) -> IOReturn

    private var actuators: [CFTypeRef] = []
    private var actuate: Actuate?
    private var lastSearch: TimeInterval = 0

    private init() {
        findActuators()
    }

    /// Looks for trackpads again, since one can be connected or wake from sleep at any time.
    private func findActuators() {
        lastSearch = ProcessInfo.processInfo.systemUptime
        actuators = []
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let framework = dlopen(path, RTLD_NOW) else { return }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(framework, name).map { unsafeBitCast($0, to: type) }
        }
        guard let createList = symbol("MTDeviceCreateList", as: CreateList.self),
              let getDeviceID = symbol("MTDeviceGetDeviceID", as: GetDeviceID.self),
              let createActuator = symbol("MTActuatorCreateFromDeviceID", as: CreateActuator.self),
              let open = symbol("MTActuatorOpen", as: Open.self),
              let actuate = symbol("MTActuatorActuate", as: Actuate.self),
              let devices = createList()?.takeRetainedValue() else { return }
        self.actuate = actuate
        for index in 0..<CFArrayGetCount(devices) {
            guard let device = CFArrayGetValueAtIndex(devices, index) else { continue }
            var deviceID: UInt64 = 0
            // A device with no actuator, such as an older mouse, fails to create or open one.
            guard getDeviceID(UnsafeMutableRawPointer(mutating: device), &deviceID) == 0,
                  let actuator = createActuator(deviceID)?.takeRetainedValue(),
                  open(actuator) == kIOReturnSuccess else { continue }
            actuators.append(actuator)
        }
    }

    /// The actuator's built-in waveforms are numbered 1 to 6, 15 and 16.
    private func waveforms(for event: HapticEvent) -> [Int32] {
        switch event {
        case .gridStep: [3]
        case .valueTick: [4]
        case .align: [2]
        case .snapPin: [5]
        case .connect: [6, 4]
        case .delete: [15]
        case .limit: [16, 16]
        case .rotate: [1]
        case .place: [6]
        case .tap: [4]
        }
    }

    /// Returns false when there is no actuator to drive, so the caller can fall back.
    func play(_ event: HapticEvent) -> Bool {
        if drive(event) { return true }
        // Every actuator refused, so the ones held may be stale. Search at most every five seconds.
        guard ProcessInfo.processInfo.systemUptime - lastSearch > 5 else { return false }
        findActuators()
        return drive(event)
    }

    private func drive(_ event: HapticEvent) -> Bool {
        guard let actuate, !actuators.isEmpty else { return false }
        var played = false
        for (index, waveform) in waveforms(for: event).enumerated() {
            for actuator in actuators {
                if index == 0 {
                    played = actuate(actuator, waveform, 0, 0, 0) == kIOReturnSuccess || played
                } else if played {
                    // The second beat of a double click follows close behind the first.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.07 * Double(index)) {
                        MainActor.assumeIsolated { _ = actuate(actuator, waveform, 0, 0, 0) }
                    }
                }
            }
        }
        return played
    }
}
#endif
