import Foundation
import CoreGraphics

enum StatusBarDisplayPlanner {
    /// Height available for the status bar icon area.
    static let menuBarHeight: CGFloat = 20

    /// Rotation/scroll layout for the stacked bar (top-N providers visible,
    /// rotating through the rest). The menu bar viewport fits three 6pt rows
    /// plus 1pt gutters, capped at the 20pt status-bar height.
    static let visibleRowCount = 3
    static let rowHeight: CGFloat = 6
    static let rowSpacing: CGFloat = 1
    static let viewportHeight: CGFloat = 20

    /// How long each rotation step lingers. The top (most urgent) row holds
    /// longer so the highest-priority provider dominates; later rows cycle faster.
    static let topPriorityHoldSeconds: TimeInterval = 8
    static let scrollStepHoldSeconds: TimeInterval = 3
    static let scrollTransitionSeconds: TimeInterval = 1.2

    /// Canonical provider ordering (used for tie-breaking). Mirrors the order in
    /// `UsageViewModel.serviceOrder` and must include every provider so newer
    /// additions sort deterministically instead of falling back to the end.
    static let serviceOrder: [ServiceType] = [
        .claude, .codex, .gemini, .copilot, .cursor, .opencode, .zai, .kimi, .minimax
    ]

    static func rankedServices(from services: [UsageData]) -> [UsageData] {
        services
            .filter(\.isAvailable)
            .sorted { lhs, rhs in
                let lhsScore = usageScore(lhs)
                let rhsScore = usageScore(rhs)
                if lhsScore != rhsScore {
                    return lhsScore > rhsScore
                }

                let lhsRank = serviceOrder.firstIndex(of: lhs.service) ?? serviceOrder.count
                let rhsRank = serviceOrder.firstIndex(of: rhs.service) ?? serviceOrder.count
                return lhsRank < rhsRank
            }
    }

    /// Highest scroll offset for the given ranked list (0 = no rotation needed).
    static func maxScrollIndex(for rankedServices: [UsageData]) -> Int {
        max(0, rankedServices.count - visibleRowCount)
    }

    /// The single most urgent provider: highest severity, then highest usage score.
    static func mostUrgentService(from services: [UsageData]) -> UsageData? {
        rankedServices(from: services).max { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity < rhs.severity
            }
            return usageScore(lhs) < usageScore(rhs)
        }
    }

    private static func usageScore(_ data: UsageData) -> Double {
        data.peakPercentage
    }
}
