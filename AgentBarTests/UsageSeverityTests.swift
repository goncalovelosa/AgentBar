import XCTest
import SwiftUI
@testable import AgentBar

final class UsageSeverityTests: XCTestCase {

    // MARK: - Threshold resolution

    func testFromPercentageMapsThresholds() {
        XCTAssertEqual(UsageSeverity.from(0.0), .nominal)
        XCTAssertEqual(UsageSeverity.from(0.59), .nominal)
        XCTAssertEqual(UsageSeverity.from(0.60), .elevated)   // elevated inclusive
        XCTAssertEqual(UsageSeverity.from(0.84), .elevated)
        XCTAssertEqual(UsageSeverity.from(0.85), .critical)   // critical inclusive
        XCTAssertEqual(UsageSeverity.from(1.0), .critical)
    }

    func testFromPercentageHandlesCappedValues() {
        // Percentage is capped at 1.0 in UsageMetric; severity should still resolve.
        XCTAssertEqual(UsageSeverity.from(1.0), .critical)
    }

    // MARK: - Comparable

    func testSeverityOrdering() {
        XCTAssertLessThan(UsageSeverity.nominal, UsageSeverity.elevated)
        XCTAssertLessThan(UsageSeverity.elevated, UsageSeverity.critical)
        XCTAssertLessThan(UsageSeverity.nominal, UsageSeverity.critical)
    }

    func testMaxAcrossSeveritiesPicksCritical() {
        let severities: [UsageSeverity] = [.nominal, .elevated, .critical]
        XCTAssertEqual(severities.max()!, .critical)
    }

    func testMaxAcrossEmptySeveritiesIsNil() {
        XCTAssertNil(([UsageSeverity]()).max())
    }

    // MARK: - Color resolution

    func testNominalUsesBrandColor() {
        // Nominal keeps the provider brand color (identity preserved).
        let nominal = UsageSeverity.from(0.40)
        let resolved = NSColor(nominal.color(for: .claude)).usingColorSpace(.sRGB)!
        let brand = NSColor(ServiceType.claude.darkColor).usingColorSpace(.sRGB)!
        XCTAssertEqual(resolved.redComponent, brand.redComponent, accuracy: 0.001)
        XCTAssertEqual(resolved.greenComponent, brand.greenComponent, accuracy: 0.001)
        XCTAssertEqual(resolved.blueComponent, brand.blueComponent, accuracy: 0.001)
    }

    func testElevatedAndCriticalIgnoreServiceBrand() {
        let elevated = UsageSeverity.from(0.70).color(for: .cursor)
        let critical = UsageSeverity.from(0.95).color(for: .cursor)

        // Elevated/critical colors are fixed regardless of the service passed in.
        XCTAssertEqual(elevated, UsageSeverity.elevatedColor)
        XCTAssertEqual(critical, UsageSeverity.criticalColor)
    }

    // MARK: - UsageData extensions

    func testPeakPercentageTakesWorstWindow() {
        let data = UsageData(
            service: .claude,
            fiveHourUsage: UsageMetric(used: 30, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: UsageMetric(used: 80, total: 100, unit: .percent, resetTime: nil),
            lastUpdated: Date(),
            isAvailable: true
        )

        XCTAssertEqual(data.peakPercentage, 0.80, accuracy: 0.0001)
        XCTAssertEqual(data.severity, .elevated)
    }

    func testSeverityWithMissingWeeklyUsesFiveHour() {
        let data = UsageData(
            service: .claude,
            fiveHourUsage: UsageMetric(used: 95, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: nil,
            lastUpdated: Date(),
            isAvailable: true
        )

        XCTAssertEqual(data.severity, .critical)
    }

    func testSeverityIsNominalAtLowUsage() {
        let data = UsageData.mock(service: .codex, fiveHourPct: 0.20, weeklyPct: 0.10)
        XCTAssertEqual(data.severity, .nominal)
    }
}
