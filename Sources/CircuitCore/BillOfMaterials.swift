import Foundation

/// One row of the bill of materials.
public struct BOMLine: Equatable, Sendable {
    public let designators: String
    public let part: String
    public let value: String
    public let quantity: Int

    /// Reads `BOMExporter`'s CSV, so the list always matches what gets saved.
    public static func parse(csv: String) -> [BOMLine] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        var iterator = csv.unicodeScalars.makeIterator()
        var pending = iterator.next()

        while let scalar = pending {
            pending = iterator.next()
            if quoted {
                if scalar != "\"" {
                    field.unicodeScalars.append(scalar)
                } else if pending == "\"" {
                    field.append("\"")
                    pending = iterator.next()
                } else {
                    quoted = false
                }
            } else if scalar == "\"" {
                quoted = true
            } else if scalar == "," {
                record.append(field)
                field = ""
            } else if scalar == "\n" {
                record.append(field)
                records.append(record)
                record = []
                field = ""
            } else if scalar != "\r" {
                field.unicodeScalars.append(scalar)
            }
        }

        // The first record is the header: Quantity, Designators, Part, Value.
        return records.dropFirst().compactMap { fields in
            guard fields.count == 4, let quantity = Int(fields[0]) else { return nil }
            return BOMLine(designators: fields[1], part: fields[2], value: fields[3], quantity: quantity)
        }
    }
}
