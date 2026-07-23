import Foundation

// MARK: - Kimi Code API Response

/// Decodes numeric values that Kimi returns as JSON strings (e.g. "100").
struct FlexibleDouble: Decodable, Sendable {
    let value: Double?

    init(value: Double?) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self) {
            self.value = number
        } else if let string = try? container.decode(String.self) {
            self.value = Double(string.trimmingCharacters(in: .whitespaces))
        } else {
            self.value = nil
        }
    }
}

struct KimiUsagesResponse: Decodable, Sendable {
    /// Overall (weekly) quota.
    let usage: KimiQuotaDetail?
    /// Windowed quotas; the 5h window has `window.duration = 300` (minutes).
    let limits: [KimiLimitEntry]?
    let user: KimiUser?
}

struct KimiQuotaDetail: Decodable, Sendable {
    let limit: FlexibleDouble?
    let remaining: FlexibleDouble?
    let resetTime: String?
}

struct KimiLimitEntry: Decodable, Sendable {
    let window: KimiWindow?
    let detail: KimiQuotaDetail?
}

struct KimiWindow: Decodable, Sendable {
    let duration: Double?
    let timeUnit: String?
}

struct KimiUser: Decodable, Sendable {
    let membership: KimiMembership?
}

struct KimiMembership: Decodable, Sendable {
    let level: String?
}

// MARK: - OAuth Credential

struct KimiCredential: Codable, Sendable {
    let access_token: String
    let refresh_token: String
    /// Epoch seconds when the access token expires (may be absent for long-lived tokens).
    let expires_at: Double?
    let scope: String?
    let token_type: String?
}

// MARK: - Provider

final class KimiUsageProvider: UsageProviderProtocol, @unchecked Sendable {
    let serviceType: ServiceType = .kimi

    private let apiClient: APIClient
    private let credentialsURL: URL
    private let credentialProvider: @Sendable () -> KimiCredential?
    private let tokenRefresher: @Sendable (KimiCredential) async -> KimiCredential?

    /// Refresh tokens when they expire within this buffer.
    static let refreshBuffer: TimeInterval = 300

    /// Minimum cache TTL to avoid excessive API requests.
    static let minCacheTTL: TimeInterval = 60
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedResponse: UsageData?
    nonisolated(unsafe) private static var cachedAt: Date?

    /// OAuth client ID used by the official `kimi login` flow.
    static let oauthClientID = "17e5f671-d194-4dfb-9706-5516cb48c098"
    static let usagesURL = URL(string: "https://api.kimi.com/coding/v1/usages")!
    static let tokenRefreshURL = URL(string: "https://auth.kimi.com/api/oauth/token")!

    init(
        apiClient: APIClient = APIClient(),
        credentialsURL: URL? = nil,
        credentialProvider: (@Sendable () -> KimiCredential?)? = nil,
        tokenRefresher: (@Sendable (KimiCredential) async -> KimiCredential?)? = nil
    ) {
        let resolvedCredentialsURL = credentialsURL ?? Self.defaultCredentialsURL()
        self.apiClient = apiClient
        self.credentialsURL = resolvedCredentialsURL
        if let credentialProvider {
            self.credentialProvider = credentialProvider
        } else {
            self.credentialProvider = { KimiUsageProvider.loadCredential(from: resolvedCredentialsURL) }
        }
        if let tokenRefresher {
            self.tokenRefresher = tokenRefresher
        } else {
            self.tokenRefresher = { credential in
                await KimiUsageProvider.refreshAndPersist(
                    credential: credential,
                    credentialsURL: resolvedCredentialsURL
                )
            }
        }
    }

    static func defaultCredentialsURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".kimi/credentials/kimi-code.json")
    }

    func isConfigured() async -> Bool {
        guard let credential = credentialProvider() else { return false }
        return !credential.access_token.isEmpty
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

        guard let credential = credentialProvider() else {
            throw APIError.unauthorized
        }

        let accessToken = try await resolveAccessToken(for: credential)

        let now = Date()
        let response: KimiUsagesResponse = try await apiClient.get(
            url: Self.usagesURL,
            headers: [
                "Authorization": "Bearer \(accessToken)",
                "Accept": "application/json"
            ]
        )

        let fiveHourDetail = Self.fiveHourDetail(from: response)
        let fiveHourMetric = Self.metric(from: fiveHourDetail) ?? .zero
        let weeklyMetric = Self.metric(from: response.usage)
        let planName = Self.resolvePlanName(from: response)

        let result = UsageData(
            service: .kimi,
            fiveHourUsage: fiveHourMetric,
            weeklyUsage: weeklyMetric,
            lastUpdated: now,
            isAvailable: true,
            planName: planName
        )

        Self.updateCache(result, now: now)
        return result
    }

    // MARK: - Helpers

    /// Returns the 5-hour window detail, falling back to the first limit entry.
    static func fiveHourDetail(from response: KimiUsagesResponse) -> KimiQuotaDetail? {
        guard let limits = response.limits, !limits.isEmpty else { return nil }
        // 5h window: duration 300 minutes. Fall back to first entry if unmatched.
        if let matched = limits.first(where: { entry in
            guard let duration = entry.window?.duration, duration == 300 else { return false }
            let unit = entry.window?.timeUnit ?? ""
            return unit.contains("MINUTE") || unit.isEmpty
        }) {
            return matched.detail
        }
        return limits.first?.detail
    }

    /// Builds a `.requests` metric from a quota detail (used = limit − remaining).
    static func metric(from detail: KimiQuotaDetail?) -> UsageMetric? {
        guard let detail else { return nil }
        let total = detail.limit?.value ?? 0
        let remaining = detail.remaining?.value ?? 0
        guard total > 0 else { return nil }
        let used = max(0, min(total, total - remaining))
        let resetTime = detail.resetTime.flatMap { DateUtils.parseISO8601($0) }
        return UsageMetric(used: used, total: total, unit: .requests, resetTime: resetTime)
    }

    static func resolvePlanName(from response: KimiUsagesResponse) -> String? {
        guard let level = response.user?.membership?.level, !level.isEmpty else {
            return nil
        }
        // e.g. "LEVEL_INTERMEDIATE" → "Intermediate"
        let trimmed = level.replacingOccurrences(of: "LEVEL_", with: "")
        guard !trimmed.isEmpty else { return level }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst().lowercased()
    }

    // MARK: - Token Resolution

    private func resolveAccessToken(for credential: KimiCredential) async throws -> String {
        if !Self.needsRefresh(credential) {
            return credential.access_token
        }
        guard let refreshed = await tokenRefresher(credential) else {
            throw APIError.unauthorized
        }
        return refreshed.access_token
    }

    static func needsRefresh(_ credential: KimiCredential, now: Date = Date()) -> Bool {
        guard let expiresAt = credential.expires_at else { return false }
        return expiresAt - refreshBuffer <= now.timeIntervalSince1970
    }

    static func loadCredential(from url: URL) -> KimiCredential? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(KimiCredential.self, from: data)
    }

    /// Refreshes the OAuth access token and persists the updated credential.
    static func refreshAndPersist(
        credential: KimiCredential,
        credentialsURL: URL,
        session: URLSession = .shared
    ) async -> KimiCredential? {
        guard let refreshed = await refresh(
            refreshToken: credential.refresh_token,
            session: session
        ) else {
            return nil
        }

        let updated = KimiCredential(
            access_token: refreshed.access_token,
            refresh_token: refreshed.refresh_token ?? credential.refresh_token,
            expires_at: Date().addingTimeInterval(TimeInterval(refreshed.expires_in ?? 3600))
                .timeIntervalSince1970,
            scope: refreshed.scope ?? credential.scope,
            token_type: refreshed.token_type ?? credential.token_type
        )

        persistCredential(updated, to: credentialsURL)
        return updated
    }

    struct KimiTokenRefreshResponse: Decodable, Sendable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int?
        let scope: String?
        let token_type: String?
    }

    static func refresh(
        refreshToken: String,
        session: URLSession = .shared
    ) async -> KimiTokenRefreshResponse? {
        var request = URLRequest(url: tokenRefreshURL, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        let body = [
            "client_id=\(oauthClientID)",
            "grant_type=refresh_token",
            "refresh_token=\(refreshToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? refreshToken)"
        ].joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        guard let (data, response) = try? await session.data(for: request),
              let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            return nil
        }

        return try? JSONDecoder().decode(KimiTokenRefreshResponse.self, from: data)
    }

    static func persistCredential(_ credential: KimiCredential, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(credential) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }
}
