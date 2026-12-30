import Foundation
import CircuitCore

/// What a logic analyzer channel shows from one moment on.
public enum LogicState: String, Sendable, Hashable {
    case low = "LOW"
    case high = "HIGH"
    case rising = "RISING"
    case falling = "FALLING"
    case highImpedance = "Z"

    /// The settled level, or `nil` for high impedance. An edge reads as where it ends.
    public var isHigh: Bool? {
        switch self {
        case .high, .rising: return true
        case .low, .falling: return false
        case .highImpedance: return nil
        }
    }
}

public struct LogicTransition: Equatable, Sendable {
    public var time: Double
    public var state: LogicState

    public init(time: Double, state: LogicState) {
        self.time = time
        self.state = state
    }
}

public struct LogicChannel: Equatable, Sendable {
    public var name: String
    public var probe: AnalysisProbe

    public init(name: String, probe: AnalysisProbe) {
        self.name = name
        self.probe = probe
    }
}

public struct LogicTrace: Equatable, Sendable {
    public var name: String
    /// The level at the first sample, then every change, in time order.
    public var transitions: [LogicTransition]

    public init(name: String, transitions: [LogicTransition]) {
        self.name = name
        self.transitions = transitions
    }

    /// The level at `time`, or `nil` before the first sample or while high impedance.
    public func level(at time: Double) -> Bool? {
        var low = 0
        var high = transitions.count
        while low < high {
            let middle = (low + high) / 2
            if transitions[middle].time <= time {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low == 0 ? nil : transitions[low - 1].state.isHigh
    }

    /// Times of the edges in one direction.
    public func edges(rising: Bool) -> [Double] {
        let wanted: LogicState = rising ? .rising : .falling
        return transitions.filter { $0.state == wanted }.map(\.time)
    }
}

public struct LogicCapture: Equatable, Sendable {
    public var traces: [LogicTrace]
    public var duration: Double

    public init(traces: [LogicTrace], duration: Double) {
        self.traces = traces
        self.duration = duration
    }

    public func trace(named name: String) -> LogicTrace? {
        traces.first { $0.name == name }
    }
}

public struct PWMMeasurement: Equatable, Sendable {
    public var frequencyHz: Double
    /// High time as a fraction of the period, 0 to 1.
    public var dutyCycle: Double
    /// Mean high time in seconds.
    public var pulseWidth: Double
    /// Number of whole periods measured.
    public var periods: Int
}

public struct I2CTransaction: Equatable, Sendable {
    public var startTime: Double
    public var address: Int
    public var isRead: Bool
    public var bytes: [UInt8]
    /// One entry for the address and one for each byte; `true` for ACK.
    public var acknowledgements: [Bool]
    public var isStopped: Bool
}

public enum UARTParity: Sendable, Equatable {
    case none
    case even
    case odd
}

public struct UARTFrame: Equatable, Sendable {
    public var startTime: Double
    public var byte: UInt8
    public var hasParityError: Bool
    public var hasFramingError: Bool
}

public struct SPIWord: Equatable, Sendable {
    public var startTime: Double
    public var mosi: UInt8
    public var miso: UInt8?
}

/// Records logic levels during a transient run and decodes common protocols from them.
public enum LogicAnalyzerEngine {
    public static let maximumChannels = 16
    private static let maximumSamples = 200_000

    /// Simulates from power-on and records up to 16 probes, sampled every `timeStep` seconds.
    ///
    /// Edge times are only as fine as `timeStep`. A voltage between the thresholds keeps the last
    /// level, and a probed pin with nothing else on its net reads Z. Returns `nil` for no channels,
    /// too many, more than 200 000 samples or a probe that reads nothing.
    public static func capture(
        document: CircuitDocument,
        channels: [LogicChannel],
        duration: Double,
        timeStep: Double,
        lowThreshold: Double = 0.8,
        highThreshold: Double = 2.0,
        catalog: ComponentCatalog = .shared
    ) -> LogicCapture? {
        guard !channels.isEmpty, channels.count <= maximumChannels, duration > 0, timeStep > 0,
              duration / timeStep <= Double(maximumSamples) else {
            return nil
        }
        let undriven = channels.map { isUndriven($0.probe, document: document, catalog: catalog) }
        let simulator = CircuitSimulator()
        var traces = channels.map { LogicTrace(name: $0.name, transitions: []) }
        var levels = [LogicState?](repeating: nil, count: channels.count)
        let count = max(Int((duration / timeStep).rounded()), 1)
        for step in 1...count {
            let snapshot = simulator.step(document: document, dt: timeStep, catalog: catalog)
            let time = Double(step) * timeStep
            for (index, channel) in channels.enumerated() {
                guard let voltage = channel.probe.voltage(in: snapshot, document: document) else {
                    return nil
                }
                let previous = levels[index]
                var level: LogicState
                if undriven[index] {
                    level = .highImpedance
                } else if voltage >= highThreshold {
                    level = .high
                } else if voltage <= lowThreshold {
                    level = .low
                } else {
                    level = previous ?? .highImpedance
                }
                guard level != previous else {
                    continue
                }
                levels[index] = level
                var state = level
                if previous == .low && level == .high {
                    state = .rising
                } else if previous == .high && level == .low {
                    state = .falling
                }
                traces[index].transitions.append(LogicTransition(time: time, state: state))
            }
        }
        return LogicCapture(traces: traces, duration: Double(count) * timeStep)
    }

    private static func isUndriven(_ probe: AnalysisProbe, document: CircuitDocument, catalog: ComponentCatalog) -> Bool {
        guard case .pin(let componentID, let pinID) = probe else {
            return false
        }
        var builder = NetlistBuilder(document: document, catalog: catalog)
        let netlist = builder.build()
        guard let net = netlist.net(componentID, pinID) else {
            return false
        }
        let users = netlist.netOfKey.filter { entry in
            guard entry.value == net else {
                return false
            }
            switch entry.key {
            case .pin, .ground: return true
            default: return false
            }
        }
        return users.count <= 1
    }

    // MARK: - PWM

    /// Averages every whole rising-to-rising period. Returns `nil` with fewer than two rising edges.
    public static func measurePWM(_ trace: LogicTrace) -> PWMMeasurement? {
        let rising = trace.edges(rising: true)
        guard rising.count >= 2 else {
            return nil
        }
        let falling = trace.edges(rising: false)
        var highTime = 0.0
        var periods = 0
        var total = 0.0
        for (start, end) in zip(rising, rising.dropFirst()) {
            guard let fall = falling.first(where: { $0 > start && $0 < end }) else {
                continue
            }
            highTime += fall - start
            total += end - start
            periods += 1
        }
        guard periods > 0, total > 0 else {
            return nil
        }
        return PWMMeasurement(
            frequencyHz: Double(periods) / total,
            dutyCycle: highTime / total,
            pulseWidth: highTime / Double(periods),
            periods: periods
        )
    }

    // MARK: - I²C

    /// Decodes 7-bit transactions. A repeated start ends one transaction and begins the next.
    public static func decodeI2C(scl: LogicTrace, sda: LogicTrace) -> [I2CTransaction] {
        var events: [(time: Double, isClock: Bool, isHigh: Bool)] = []
        for (trace, isClock) in [(scl, true), (sda, false)] {
            for transition in trace.transitions where transition.state == .rising || transition.state == .falling {
                events.append((transition.time, isClock, transition.state == .rising))
            }
        }
        // On a shared sample, data is taken to change while the clock is low.
        events.sort { a, b in
            if a.time != b.time {
                return a.time < b.time
            }
            let rankA = a.isClock ? (a.isHigh ? 2 : 0) : 1
            let rankB = b.isClock ? (b.isHigh ? 2 : 0) : 1
            return rankA < rankB
        }

        var clock = scl.transitions.first?.state.isHigh ?? true
        var data = sda.transitions.first?.state.isHigh ?? true
        var result: [I2CTransaction] = []
        var current: I2CTransaction?
        var shift = 0
        var bits = 0
        var hasAddress = false

        func finish(stopped: Bool) {
            if var transaction = current, hasAddress {
                transaction.isStopped = stopped
                result.append(transaction)
            }
            current = nil
        }

        for event in events {
            if event.isClock {
                clock = event.isHigh
                guard clock, current != nil else {
                    continue
                }
                if bits < 8 {
                    shift = (shift << 1 | (data ? 1 : 0)) & 0xFF
                    bits += 1
                } else {
                    if hasAddress {
                        current?.bytes.append(UInt8(shift))
                    } else {
                        current?.address = shift >> 1
                        current?.isRead = shift & 1 == 1
                        hasAddress = true
                    }
                    current?.acknowledgements.append(!data)
                    bits = 0
                    shift = 0
                }
            } else {
                data = event.isHigh
                guard clock else {
                    continue
                }
                // SDA moving while SCL is high is a start (falling) or a stop (rising).
                finish(stopped: event.isHigh)
                if !event.isHigh {
                    current = I2CTransaction(
                        startTime: event.time, address: 0, isRead: false,
                        bytes: [], acknowledgements: [], isStopped: false
                    )
                    hasAddress = false
                    shift = 0
                    bits = 0
                }
            }
        }
        finish(stopped: false)
        return result
    }

    // MARK: - UART

    /// Decodes an idle-high line with one start bit, data bits LSB first and one stop bit.
    public static func decodeUART(
        _ trace: LogicTrace,
        baudRate: Double,
        dataBits: Int = 8,
        parity: UARTParity = .none
    ) -> [UARTFrame] {
        guard baudRate > 0, (5...8).contains(dataBits) else {
            return []
        }
        let bit = 1 / baudRate
        let length = Double(1 + dataBits + (parity == .none ? 0 : 1)) * bit
        var frames: [UARTFrame] = []
        var busyUntil = -Double.infinity
        for start in trace.edges(rising: false) where start >= busyUntil {
            var value = 0
            for index in 0..<dataBits where trace.level(at: start + (Double(index) + 1.5) * bit) == true {
                value |= 1 << index
            }
            var hasParityError = false
            if parity != .none {
                let received = trace.level(at: start + (Double(dataBits) + 1.5) * bit) == true
                let isOddCount = (value.nonzeroBitCount + (received ? 1 : 0)) % 2 == 1
                hasParityError = isOddCount != (parity == .odd)
            }
            frames.append(UARTFrame(
                startTime: start,
                byte: UInt8(value),
                hasParityError: hasParityError,
                hasFramingError: trace.level(at: start + length + 0.5 * bit) != true
            ))
            busyUntil = start + length + 0.5 * bit
        }
        return frames
    }

    // MARK: - SPI

    /// Decodes 8-bit words. With a chip select, only clocks while it is low count, and each new
    /// selection starts a new word.
    public static func decodeSPI(
        clock: LogicTrace,
        mosi: LogicTrace,
        miso: LogicTrace? = nil,
        chipSelect: LogicTrace? = nil,
        cpol: Bool = false,
        cpha: Bool = false,
        isMSBFirst: Bool = true
    ) -> [SPIWord] {
        // Modes 0 and 3 sample on the rising edge, modes 1 and 2 on the falling edge.
        let samples = clock.edges(rising: cpol == cpha)
        let selections = chipSelect?.edges(rising: false) ?? []
        var words: [SPIWord] = []
        var out = 0
        var into = 0
        var bits = 0
        var start = 0.0
        var selection = 0
        for time in samples {
            if let chipSelect {
                guard chipSelect.level(at: time) == false else {
                    bits = 0
                    continue
                }
                let latest = selections.lastIndex { $0 <= time }.map { $0 + 1 } ?? 0
                if latest != selection {
                    selection = latest
                    bits = 0
                }
            }
            if bits == 0 {
                out = 0
                into = 0
                start = time
            }
            let shift = isMSBFirst ? 7 - bits : bits
            if mosi.level(at: time) == true {
                out |= 1 << shift
            }
            if miso?.level(at: time) == true {
                into |= 1 << shift
            }
            bits += 1
            if bits == 8 {
                words.append(SPIWord(startTime: start, mosi: UInt8(out), miso: miso == nil ? nil : UInt8(into)))
                bits = 0
            }
        }
        return words
    }
}
