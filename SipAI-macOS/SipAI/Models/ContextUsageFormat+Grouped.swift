import Foundation

extension ContextUsageFormat {
    /// A token count with its thousands grouped by commas — "258,400" —
    /// as the Help cards print a figure, whatever the language.
    static func grouped(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}
