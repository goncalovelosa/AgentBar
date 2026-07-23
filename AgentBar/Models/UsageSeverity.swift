import SwiftUI

/// Usage urgency level derived from a provider's peak usage percentage.
///
/// Severity drives color across the menu bar and popover so the same glanceable
/// signal (brand color → amber → red) is used everywhere. While nominal, a
/// provider keeps its brand color to preserve AgentBar's multi-provider identity;
/// it only diverges to amber/red as it approaches its limit.
enum UsageSeverity: Int, Comparable, Sendable {
    case nominal = 0
    case elevated = 1
    case critical = 2

    /// A percentage (0–1) at or above which usage is considered elevated.
    static let elevatedThreshold: Double = 0.60

    /// A percentage (0–1) at or above which usage is considered critical.
    static let criticalThreshold: Double = 0.85

    /// Resolves the severity for a usage percentage (0–1, capped at 1.0).
    static func from(_ percentage: Double) -> UsageSeverity {
        if percentage >= criticalThreshold { return .critical }
        if percentage >= elevatedThreshold { return .elevated }
        return .nominal
    }

    static func < (lhs: UsageSeverity, rhs: UsageSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Display color for this severity. Nominal returns the provider's brand
    /// color so identity is preserved; elevated/critical return fixed alert colors.
    func color(for service: ServiceType) -> Color {
        switch self {
        case .nominal:  return service.darkColor
        case .elevated: return Self.elevatedColor
        case .critical: return Self.criticalColor
        }
    }

    /// Amber used for elevated usage (near-limit warning).
    static let elevatedColor = Color(red: 0.85, green: 0.55, blue: 0.05)

    /// Red used for critical usage (at/over limit).
    static let criticalColor = Color(red: 0.84, green: 0.23, blue: 0.29)
}

extension UsageData {
    /// The worst (highest) percentage across the 5-hour and weekly windows.
    var peakPercentage: Double {
        max(fiveHourUsage.percentage, weeklyUsage?.percentage ?? 0)
    }

    /// Severity of the worst window — what the user should act on first.
    var severity: UsageSeverity {
        UsageSeverity.from(peakPercentage)
    }
}
