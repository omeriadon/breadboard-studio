import Foundation
import CircuitCore

public struct DCSweepPoint: Equatable, Sendable {
    public var inputValue: Double
    public var outputVoltage: Double
    public var outputCurrent: Double
    public var totalPower: Double
}

public struct FrequencyPoint: Equatable, Sendable {
    public var frequencyHz: Double
    public var gainDB: Double
    public var phaseDegrees: Double
}

public struct FrequencySweepResult: Equatable, Sendable {
    public var points: [FrequencyPoint]
    /// First frequency where the gain crosses 3 dB below its peak, if it does within the sweep.
    public var cutoffHz: Double?
}

public struct TruthTableRow: Equatable, Sendable {
    public var inputs: [Bool]
    public var outputs: [Bool]
}

public struct TruthTable: Equatable, Sendable {
    public var inputLabels: [String]
    public var outputLabels: [String]
    /// In binary order, with the first input as the most significant bit.
    public var rows: [TruthTableRow]
}

/// Repeated solutions of a circuit: DC sweeps, Bode plots and truth tables.
/// None of them change the document.
public enum CircuitAnalyzer {
    private static let maximumInputs = 10
    private static let logicThreshold = 2.0

    /// Steps one numeric property and reads the probe at each value.
    public static func runDCSweep(
        document: CircuitDocument,
        componentID: UUID,
        propertyKey: String,
        start: Double,
        end: Double,
        steps: Int,
        probeComponentID: UUID,
        catalog: ComponentCatalog = .shared
    ) -> [DCSweepPoint] {
        guard steps > 0,
              let index = document.components.firstIndex(where: { $0.id == componentID }),
              document.component(id: probeComponentID) != nil else {
            return []
        }
        var swept = document
        return (0..<steps).map { step in
            let value = steps == 1 ? start : start + (end - start) * Double(step) / Double(steps - 1)
            swept.components[index].properties[propertyKey] = .double(value)
            let snapshot = CircuitSimulator().solveDC(document: swept, catalog: catalog)
            let reading = snapshot.componentTelemetry[probeComponentID]
            return DCSweepPoint(
                inputValue: value,
                outputVoltage: reading?.voltageDrop ?? 0,
                outputCurrent: reading?.current ?? 0,
                totalPower: snapshot.totalPowerWatts
            )
        }
    }

    /// Small-signal gain and phase from the source to the voltage across the probe, on a log scale.
    public static func runFrequencySweep(
        document: CircuitDocument,
        sourceComponentID: UUID,
        startHz: Double,
        endHz: Double,
        pointsPerDecade: Int,
        probeComponentID: UUID,
        catalog: ComponentCatalog = .shared
    ) -> FrequencySweepResult {
        let empty = FrequencySweepResult(points: [], cutoffHz: nil)
        guard startHz > 0, endHz > startHz, pointsPerDecade > 0,
              let probe = document.component(id: probeComponentID),
              let descriptor = document.descriptor(for: probe.typeID, catalog: catalog),
              let operatingPoint = CircuitSimulator.operatingPoint(document: document, catalog: catalog),
              operatingPoint.elements.contains(where: { $0.flat.instance.id == sourceComponentID }) else {
            return empty
        }
        let probeNodes: [Int?] = descriptor.pins.prefix(2).map { pin in
            operatingPoint.netlist.net(probeComponentID, pin.id).flatMap { operatingPoint.nodeOfNet[$0] }
        }
        guard !probeNodes.isEmpty else {
            return empty
        }
        let solver = ACSolver(operatingPoint: operatingPoint, sourceID: sourceComponentID)

        func point(_ frequency: Double) -> FrequencyPoint {
            let voltages = solver.solve(frequencyHz: frequency)
            let positive = probeNodes[0].map { voltages[$0] } ?? .zero
            let negative = probeNodes.count > 1 ? probeNodes[1].map { voltages[$0] } ?? .zero : .zero
            let output = positive - negative
            return FrequencyPoint(
                frequencyHz: frequency,
                gainDB: 20 * log10(max(output.magnitude, 1e-12)),
                phaseDegrees: output.phaseDegrees
            )
        }

        let decades = log10(endHz / startHz)
        let count = max(Int((decades * Double(pointsPerDecade)).rounded(.up)), 1)
        let points = (0...count).map { point(startHz * pow(10, decades * Double($0) / Double(count))) }
        return FrequencySweepResult(points: points, cutoffHz: cutoff(points, gain: { point($0).gainDB }))
    }

    /// The Bode response at any probe, for parametric sweeps.
    static func frequencyResponse(
        document: CircuitDocument,
        sourceComponentID: UUID,
        startHz: Double,
        endHz: Double,
        pointsPerDecade: Int,
        probe: AnalysisProbe,
        catalog: ComponentCatalog
    ) -> [FrequencyPoint] {
        guard startHz > 0, endHz > startHz, pointsPerDecade > 0,
              let operatingPoint = CircuitSimulator.operatingPoint(document: document, catalog: catalog),
              operatingPoint.elements.contains(where: { $0.flat.instance.id == sourceComponentID }) else {
            return []
        }
        let netlist = operatingPoint.netlist
        var positive: Int?
        var negative: Int?
        switch probe {
        case .component(let id):
            guard let part = document.component(id: id),
                  let pins = document.descriptor(for: part.typeID, catalog: catalog)?.pins,
                  let first = pins.first else {
                return []
            }
            positive = netlist.net(id, first.id)
            negative = pins.count > 1 ? netlist.net(id, pins[1].id) : nil
        case .pin(let id, let pinID):
            positive = netlist.net(id, pinID)
            guard positive != nil else {
                return []
            }
        case .net(let name):
            guard let label = document.netLabels.first(where: { $0.netName == NetLabel(name: name, position: .zero).netName }) else {
                return []
            }
            positive = netlist.netOfKey[.point(scope: NetlistBuilder.rootScope, label.position)]
        }
        let positiveNode = positive.flatMap { operatingPoint.nodeOfNet[$0] }
        let negativeNode = negative.flatMap { operatingPoint.nodeOfNet[$0] }
        let solver = ACSolver(operatingPoint: operatingPoint, sourceID: sourceComponentID)

        let decades = log10(endHz / startHz)
        let count = max(Int((decades * Double(pointsPerDecade)).rounded(.up)), 1)
        return (0...count).map { index in
            let frequency = startHz * pow(10, decades * Double(index) / Double(count))
            let voltages = solver.solve(frequencyHz: frequency)
            let output = (positiveNode.map { voltages[$0] } ?? .zero) - (negativeNode.map { voltages[$0] } ?? .zero)
            return FrequencyPoint(
                frequencyHz: frequency,
                gainDB: 20 * log10(max(output.magnitude, 1e-12)),
                phaseDegrees: output.phaseDegrees
            )
        }
    }

    /// Finds the first crossing of the half-power level, then narrows it down by bisection.
    private static func cutoff(_ points: [FrequencyPoint], gain: (Double) -> Double) -> Double? {
        guard let peak = points.map(\.gainDB).max() else {
            return nil
        }
        let level = peak - 10 * log10(2.0)
        for (previous, next) in zip(points, points.dropFirst()) where (previous.gainDB >= level) != (next.gainDB >= level) {
            var low = previous.frequencyHz
            var high = next.frequencyHz
            let isLowAbove = previous.gainDB >= level
            for _ in 0..<40 {
                let middle = (low * high).squareRoot()
                if (gain(middle) >= level) == isLowAbove {
                    low = middle
                } else {
                    high = middle
                }
            }
            return (low * high).squareRoot()
        }
        return nil
    }

    /// Drives the inputs through all 2ⁿ states and records each output.
    ///
    /// Inputs are switches, pushbuttons or DC supplies. Outputs are logic probes, LEDs or any part
    /// whose voltage can be compared with a 2 V threshold. Returns `nil` for anything else, or for
    /// more than ten inputs. Each state is a DC solution, so clocked parts are not stepped.
    public static func generateTruthTable(
        document: CircuitDocument,
        inputComponentIDs: [UUID],
        outputProbeIDs: [UUID],
        catalog: ComponentCatalog = .shared
    ) -> TruthTable? {
        guard !inputComponentIDs.isEmpty, inputComponentIDs.count <= maximumInputs, !outputProbeIDs.isEmpty else {
            return nil
        }

        var inputs: [(index: Int, modelID: String)] = []
        for id in inputComponentIDs {
            guard let index = document.components.firstIndex(where: { $0.id == id }),
                  let descriptor = document.descriptor(for: document.components[index].typeID, catalog: catalog),
                  ["switch_spst", "switch_spdt", "voltage_source"].contains(descriptor.simulationModelID) else {
                return nil
            }
            inputs.append((index, descriptor.simulationModelID))
        }

        var outputs: [(component: ComponentInstance, modelID: String)] = []
        for id in outputProbeIDs {
            guard let component = document.component(id: id),
                  let descriptor = document.descriptor(for: component.typeID, catalog: catalog) else {
                return nil
            }
            outputs.append((component, descriptor.simulationModelID))
        }

        let rows = (0..<(1 << inputs.count)).map { state in
            var driven = document
            let values = inputs.indices.map { state & (1 << (inputs.count - 1 - $0)) != 0 }
            for (input, isOn) in zip(inputs, values) {
                switch input.modelID {
                case "switch_spst":
                    driven.components[input.index].properties["closed"] = .bool(isOn)
                case "switch_spdt":
                    driven.components[input.index].properties["position"] = .string(isOn ? "A" : "B")
                default:
                    driven.components[input.index].properties["voltage"] = .double(isOn ? 5 : 0)
                }
            }
            let snapshot = CircuitSimulator().solveDC(document: driven, catalog: catalog)
            let readings = outputs.map { output -> Bool in
                guard let reading = snapshot.componentTelemetry[output.component.id] else {
                    return false
                }
                switch output.modelID {
                case "logic_probe":
                    return reading.logicLevel == .high
                case "led":
                    return reading.isActive
                default:
                    return reading.voltageDrop > logicThreshold
                }
            }
            return TruthTableRow(inputs: values, outputs: readings)
        }

        return TruthTable(
            inputLabels: inputs.map { document.components[$0.index].label },
            outputLabels: outputs.map(\.component.label),
            rows: rows
        )
    }
}
