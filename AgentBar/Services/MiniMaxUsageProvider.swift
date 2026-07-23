import Foundation

// MARK: - MiniMax Token Plan API Response

struct MiniMaxRemainsResponse: Decodable, Sendable {
    let base_resp: MiniMaxBaseResp?
    let model_remains: [MiniMaxModelRemains]?
}

struct MiniMaxBaseResp: Decodable, Sendable {
    let status_code: Int?
    let status_msg: String?
}

struct MiniMaxModelRemains: Decodable, Sendable {
    let model_name: String?
    /// Remaining percentage for the rolling interval (5h) window. 0–100.
    let current_interval_remaining_percent: Double?
    /// Remaining percentage for the weekly window. 0–100. Absent on legacy plans.
    let current_weekly_remaining_percent: Double?
    /// Rolling-interval reset timestamp (epoch, seconds or milliseconds).
    let end_time: Double?
    /// Weekly window reset timestamp (epoch, seconds or milliseconds).
    let weekly_end_time: Double?
    /// Status of the weekly window: 2 = exhausted, 3 = unlimited, 1 = active.
    let current_weekly_status: Double?
    let current_subscribe_title: String?
    let plan_name: String?
}

// MARK: - Provider

final class MiniMaxUsageProvider: UsageProviderProtocol, @unchecked Sendable {
    let serviceType: ServiceType = .minimax

    private let apiClient: APIClient
    private let credentialProvider: @Sendable () -> String?
    private let credentialLock = NSLock()
    nonisolated(unsafe) private var cachedCredential: String??

    /// Minimum cache TTL to avoid excessive API requests.
    static let minCacheTTL: TimeInterval = 60
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedResponse: UsageData?
    nonisolated(unsafe) private static var cachedAt: Date?

    /// MiniMax returns weekly percentages for legacy plans even when no weekly
    /// quota exists, which would otherwise render as 0% remaining / 100% used.
    /// Status 1 (active) is required to surface a weekly metric.
    private static let weeklyStatusActive: Double = 1

    init(
        apiClient: APIClient = APIClient(),
        credentialProvider: (@Sendable () -> String?)? = nil
    ) {
        self.apiClient = apiClient
        self.credentialProvider = credentialProvider ?? {
            KeychainManager.load(account: ServiceType.minimax.keychainAccount)
        }
        self.cachedCredential = nil
    }

    func isConfigured() async -> Bool {
        resolveCredential() != nil
    }

    /// Returns cached response if within minimum TTL, nil otherwise.
    static func cachedIfFresh(now: Date = Date()) -> UsageData? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let cached = cachedResponse,
              let cachedTime = cachedAt,
              now.timeIntervalSince(cachedTime) < minCacheTTL else {
            return nil
        }
        return cached
    }

    /// Stores a response in the cache.
    static func updateCache(_ data: UsageData, now: Date = Date()) {
        cacheLock.lock()
        cachedResponse = data
        cachedAt = now
        cacheLock.unlock()
    }

    func fetchUsage() async throws -> UsageData {
        if let cached = Self.cachedIfFresh() {
            return cached
        }

        guard let apiKey = resolveCredential() else {
            throw APIError.unauthorized
        }

        let remainsURL = URL(string: "https://www.minimax.io/v1/token_plan/remains")!
        let now = Date()

        let response: MiniMaxRemainsResponse = try await apiClient.get(
            url: remainsURL,
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Accept": "application/json"
            ]
        )

        guard let modelRemains = response.model_remains,
              let primary = Self.primaryEntry(from: modelRemains) else {
            throw APIError.noData
        }

        // MiniMax reports *remaining* percent; convert to used.
        let intervalRemaining = primary.current_interval_remaining_percent ?? 0
        let fiveHourUsed = max(0, min(100, 100 - intervalRemaining))
        let fiveHourReset = primary.end_time.map { Self.epochToDate($0) }

        // Weekly metric only when the window is active so legacy plans without a
        // weekly quota are not misreported as fully consumed.
        let weeklyUsage: UsageMetric?
        if primary.current_weekly_status == Self.weeklyStatusActive {
            let weeklyRemaining = primary.current_weekly_remaining_percent ?? 0
            let weeklyUsed = max(0, min(100, 100 - weeklyRemaining))
            let weeklyReset = primary.weekly_end_time.map { Self.epochToDate($0) }
            weeklyUsage = UsageMetric(
                used: weeklyUsed,
                total: 100,
                unit: .percent,
                resetTime: weeklyReset
            )
        } else {
            weeklyUsage = nil
        }

        let planName = Self.resolvePlanName(from: primary)

        let result = UsageData(
            service: .minimax,
            fiveHourUsage: UsageMetric(
                used: fiveHourUsed,
                total: 100,
                unit: .percent,
                resetTime: fiveHourReset
            ),
            weeklyUsage: weeklyUsage,
            lastUpdated: now,
            isAvailable: true,
            planName: planName
        )

        Self.updateCache(result, now: now)
        return result
    }

    // MARK: - Helpers

    /// Returns the aggregate `general` model entry when present, else the first entry.
    static func primaryEntry(from entries: [MiniMaxModelRemains]) -> MiniMaxModelRemains? {
        if let general = entries.first(where: { $0.model_name == "general" }) {
            return general
        }
        return entries.first
    }

    /// MiniMax timestamps may be seconds or milliseconds (ms > 1e12).
    static func epochToDate(_ value: Double) -> Date {
        let seconds = value > 1e12 ? value / 1000 : value
        return Date(timeIntervalSince1970: seconds)
    }

    static func resolvePlanName(from entry: MiniMaxModelRemains) -> String? {
        if let title = entry.current_subscribe_title, !title.isEmpty {
            return title
        }
        if let plan = entry.plan_name, !plan.isEmpty {
            return plan
        }
        return nil
    }

    // MARK: - Private

    private func resolveCredential() -> String? {
        credentialLock.lock()
        if let cachedCredential {
            credentialLock.unlock()
            return cachedCredential
        }

        let loadedCredential = credentialProvider()
        cachedCredential = loadedCredential
        credentialLock.unlock()
        return loadedCredential
    }
}
