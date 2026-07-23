import XCTest
import SwiftUI
@testable import AgentBar

final class ServiceTypeColorTests: XCTestCase {
    func testCodexDarkColorIsGray400() {
        let color = ServiceType.codex.darkColor
        // gray-400: (0.60, 0.63, 0.67)
        let resolved = NSColor(color).usingColorSpace(.sRGB)!
        XCTAssertEqual(resolved.redComponent, 0.60, accuracy: 0.01)
        XCTAssertEqual(resolved.greenComponent, 0.63, accuracy: 0.01)
        XCTAssertEqual(resolved.blueComponent, 0.67, accuracy: 0.01)
    }

    func testAllServicesHaveDistinctDarkColors() {
        let colors = ServiceType.allCases.map { NSColor($0.darkColor).usingColorSpace(.sRGB)! }
        for i in 0..<colors.count {
            for j in (i + 1)..<colors.count {
                let same = abs(colors[i].redComponent - colors[j].redComponent) < 0.05
                    && abs(colors[i].greenComponent - colors[j].greenComponent) < 0.05
                    && abs(colors[i].blueComponent - colors[j].blueComponent) < 0.05
                XCTAssertFalse(same, "\(ServiceType.allCases[i]) and \(ServiceType.allCases[j]) have nearly identical darkColor")
            }
        }
    }
}

final class StatusBarDisplayPlannerTests: XCTestCase {
    func testRanksServicesByHighestUsageScoreDescending() {
        let services = [
            makeUsage(service: .claude, fiveHourPct: 0.20, weeklyPct: 0.40),
            makeUsage(service: .codex, fiveHourPct: 0.90, weeklyPct: 0.10),
            makeUsage(service: .gemini, fiveHourPct: 0.50, weeklyPct: 0.60)
        ]

        let ranked = StatusBarDisplayPlanner.rankedServices(from: services)
        XCTAssertEqual(ranked.map(\.service), [.codex, .gemini, .claude])
    }

    func testIgnoresUnavailableServicesWhenRanking() {
        let services = [
            makeUsage(service: .claude, fiveHourPct: 0.8),
            makeUsage(service: .codex, fiveHourPct: 0.7),
            makeUsage(service: .gemini, fiveHourPct: 0.9, available: false)
        ]

        let ranked = StatusBarDisplayPlanner.rankedServices(from: services)
        XCTAssertEqual(ranked.map(\.service), [.claude, .codex])
    }

    func testMostUrgentServicePicksHighestSeverity() {
        let services = [
            makeUsage(service: .claude, fiveHourPct: 0.50),
            makeUsage(service: .codex, fiveHourPct: 0.70),
            makeUsage(service: .gemini, fiveHourPct: 0.95)
        ]

        let urgent = StatusBarDisplayPlanner.mostUrgentService(from: services)
        XCTAssertEqual(urgent?.service, .gemini)
    }

    func testMostUrgentServiceBreaksTiesByPercentage() {
        let services = [
            makeUsage(service: .claude, fiveHourPct: 0.90),
            makeUsage(service: .codex, fiveHourPct: 0.99)
        ]

        let urgent = StatusBarDisplayPlanner.mostUrgentService(from: services)
        XCTAssertEqual(urgent?.service, .codex)
    }

    func testMostUrgentServiceIgnoresUnavailable() {
        let services = [
            makeUsage(service: .claude, fiveHourPct: 0.95, available: false),
            makeUsage(service: .codex, fiveHourPct: 0.30)
        ]

        let urgent = StatusBarDisplayPlanner.mostUrgentService(from: services)
        XCTAssertEqual(urgent?.service, .codex)
    }

    func testMostUrgentServiceReturnsNilWhenEmpty() {
        XCTAssertNil(StatusBarDisplayPlanner.mostUrgentService(from: []))
    }

    func testServiceOrderIncludesAllProviders() {
        XCTAssertEqual(
            StatusBarDisplayPlanner.serviceOrder,
            [.claude, .codex, .gemini, .copilot, .cursor, .opencode, .zai, .kimi, .minimax]
        )
    }

    func testTieBreakUsesServiceOrder() {
        let services = [
            makeUsage(service: .zai, fiveHourPct: 0.50),
            makeUsage(service: .codex, fiveHourPct: 0.50),
            makeUsage(service: .claude, fiveHourPct: 0.50)
        ]

        let ranked = StatusBarDisplayPlanner.rankedServices(from: services)
        XCTAssertEqual(ranked.map(\.service), [.claude, .codex, .zai])
    }

    private func makeUsage(
        service: ServiceType,
        fiveHourPct: Double,
        weeklyPct: Double = 0,
        available: Bool = true
    ) -> UsageData {
        UsageData(
            service: service,
            fiveHourUsage: UsageMetric(
                used: fiveHourPct * 100,
                total: 100,
                unit: .percent,
                resetTime: nil
            ),
            weeklyUsage: UsageMetric(
                used: weeklyPct * 100,
                total: 100,
                unit: .percent,
                resetTime: nil
            ),
            lastUpdated: Date(),
            isAvailable: available
        )
    }
}
