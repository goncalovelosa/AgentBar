import SwiftUI

/// Menu-bar status surface: the rotating stacked bar.
///
/// The three most urgent providers are shown as rows of dual bars (5h usage
/// over weekly usage), auto-rotating through the rest when there are more than
/// `visibleRowCount` providers. Hovering pauses the rotation and jumps back to
/// the top. Colours shift brand → amber → red by severity, so nominal usage
/// keeps each provider's brand identity and only near-limit/at-limit providers
/// diverge to an alert colour.
struct StackedBarView: View {
    let services: [UsageData]
    var hasError: Bool = false

    @State private var currentScrollIndex = 0
    @State private var isHovered = false

    private var rankedServices: [UsageData] {
        StatusBarDisplayPlanner.rankedServices(from: services)
    }

    /// Recomputes the rotation task whenever the ranked set, any of its
    /// percentages, or the hover state changes — so the loop always reflects
    /// the latest data without restarting mid-transition.
    private var cycleTaskID: String {
        let signature = rankedServices
            .map { usage in
                let fiveHour = Int((usage.fiveHourUsage.percentage * 1000).rounded())
                let weekly = Int(((usage.weeklyUsage?.percentage ?? 0) * 1000).rounded())
                return "\(usage.service.rawValue):\(fiveHour):\(weekly)"
            }
            .joined(separator: "|")
        return "\(signature)#hover:\(isHovered ? 1 : 0)"
    }

    var body: some View {
        if rankedServices.isEmpty {
            HStack(spacing: 2) {
                if hasError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                } else {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 24, height: StatusBarDisplayPlanner.viewportHeight)
        } else {
            scrollingRows
                .onHover { hovering in
                    isHovered = hovering
                    if hovering {
                        jumpToTopImmediately()
                    }
                }
                .task(id: cycleTaskID) {
                    await runScrollLoop()
                }
                .padding(.horizontal, 2)
        }
    }

    private var scrollingRows: some View {
        ZStack(alignment: .top) {
            VStack(spacing: StatusBarDisplayPlanner.rowSpacing) {
                ForEach(rankedServices) { usage in
                    SingleBarView(usage: usage)
                        .frame(height: StatusBarDisplayPlanner.rowHeight)
                }
            }
            .offset(
                y: -CGFloat(currentScrollIndex)
                    * (StatusBarDisplayPlanner.rowHeight + StatusBarDisplayPlanner.rowSpacing)
            )
        }
        .frame(height: StatusBarDisplayPlanner.viewportHeight, alignment: .top)
        .clipped()
    }

    @MainActor
    private func runScrollLoop() async {
        jumpToTopImmediately()

        let maxIndex = StatusBarDisplayPlanner.maxScrollIndex(for: rankedServices)
        guard maxIndex > 0 else { return }

        while !Task.isCancelled {
            if isHovered {
                jumpToTopImmediately()
                try? await Task.sleep(nanoseconds: 200_000_000)
                continue
            }

            let duration = currentScrollIndex == 0
                ? StatusBarDisplayPlanner.topPriorityHoldSeconds
                : StatusBarDisplayPlanner.scrollStepHoldSeconds
            let nanoseconds = UInt64(duration * 1_000_000_000)

            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            guard !isHovered else { continue }

            if currentScrollIndex < maxIndex {
                withAnimation(.easeInOut(duration: StatusBarDisplayPlanner.scrollTransitionSeconds)) {
                    currentScrollIndex += 1
                }
            } else {
                jumpToTopImmediately()
            }
        }
    }

    @MainActor
    private func jumpToTopImmediately() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            currentScrollIndex = 0
        }
    }
}

/// One ranked provider rendered as: peak percentage + a dual horizontal bar.
///
/// The percentage is the primary read (the exact level), and the provider is
/// identified by colour — brand colours when nominal, shared amber/red when
/// elevated/critical. The bar overlays the 5-hour window (solid) on the weekly
/// window (light), over a faint track. Full detail lives one click away in the
/// popover, so the menu bar stays a glanceable signal.
struct SingleBarView: View {
    let usage: UsageData

    private var tint: Color { usage.severity.color(for: usage.service) }
    private var weeklyTint: Color {
        usage.severity == .nominal ? usage.service.lightColor : tint.opacity(0.5)
    }
    private var peakPercent: Int { Int((usage.peakPercentage * 100).rounded()) }

    var body: some View {
        HStack(spacing: 3) {
            Text("\(peakPercent)%")
                .font(.system(size: 7, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .frame(width: 20, alignment: .trailing)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    // Background — visible outline when empty
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(tint.opacity(0.15))

                    // Weekly usage (lighter)
                    if let weekly = usage.weeklyUsage, weekly.percentage > 0 {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(weeklyTint)
                            .frame(width: max(2, geo.size.width * weekly.percentage))
                    }

                    // 5-hour usage (solid, overlaps weekly)
                    if usage.fiveHourUsage.percentage > 0 {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(tint)
                            .frame(width: max(2, geo.size.width * usage.fiveHourUsage.percentage))
                    }
                }
            }
        }
        .frame(height: StatusBarDisplayPlanner.rowHeight)
        .help("\(usage.service.rawValue) · \(peakPercent)% peak")
    }
}
