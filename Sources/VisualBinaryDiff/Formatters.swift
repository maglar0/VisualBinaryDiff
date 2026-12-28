import Foundation

enum Format {
    private static let decimalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        return formatter
    }()

    static func bytes(_ value: Int64) -> String {
        decimalFormatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func humanBytes(_ value: Int64) -> String {
        let units = ["KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]
        if value < 1024 { return "\(value) B" }
        var amount = Double(value)
        var index = -1
        while amount >= 1024 && index < units.count - 1 {
            amount /= 1024
            index += 1
        }
        return String(format: "%.2f %@", amount, units[index])
    }

    static func sizeDescription(_ value: Int64) -> String {
        if value < 1024 {
            return "\(bytes(value)) bytes"
        }
        return "\(bytes(value)) bytes · \(humanBytes(value))"
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        if !bytesPerSecond.isFinite || bytesPerSecond <= 0 { return "0 B/s" }
        let units = ["KiB/s", "MiB/s", "GiB/s", "TiB/s"]
        if bytesPerSecond < 1024 {
            return String(format: "%.0f B/s", bytesPerSecond)
        }
        var amount = bytesPerSecond / 1024.0
        var index = 0
        while amount >= 1024 && index < units.count - 1 {
            amount /= 1024
            index += 1
        }
        if index == 0 {
            return String(format: "%.1f %@", amount, units[index])
        }
        return String(format: "%.2f %@", amount, units[index])
    }
}
