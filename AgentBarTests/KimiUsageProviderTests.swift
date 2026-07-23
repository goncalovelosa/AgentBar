import XCTest
@testable import AgentBar

final class KimiUsageProviderTests: XCTestCase {
    private nonisolated(unsafe) static var refresherCalled = false

    override func setUp() {
        super.setUp()
        KimiMockURLProtocol.reset()
        Self.refresherCalled = false
        invalidateProviderCache()
    }

    override func tearDown() {
        KimiMockURLProtocol.reset()
        invalidateProviderCache()
        super.tearDown()
    }

    func testFetchUsageParsesFiveHourAndWeeklyFromStrings() async throws {
        // Kimi encodes limit/remaining as JSON strings.
        let json = """
        {
          "usage": {
            "limit": "5000",
            "remaining": "3000",
            "resetTime": "2026-02-11T17:32:50.757941Z"
          },
          "limits": [
            {
              "window": { "duration": 300, "timeUnit": "TIME_UNIT_MINUTE" },
              "detail": {
                "limit": "100",
                "remaining": "74",
                "resetTime": "2026-02-07T12:32:50.757941Z"
              }
            }
          ],
          "user": { "membership": { "level": "LEVEL_INTERMEDIATE" } }
        }
        """
        KimiMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        let provider = makeProvider()
        let usage = try await provider.fetchUsage()

        XCTAssertEqual(usage.service, .kimi)
        XCTAssertTrue(usage.isAvailable)
        XCTAssertEqual(usage.planName, "Intermediate")

        // 5h window: limit 100, remaining 74 → used 26
        XCTAssertEqual(usage.fiveHourUsage.unit, .requests)
        XCTAssertEqual(usage.fiveHourUsage.used, 26)
        XCTAssertEqual(usage.fiveHourUsage.total, 100)
        XCTAssertNotNil(usage.fiveHourUsage.resetTime)

        // weekly: limit 5000, remaining 3000 → used 2000
        XCTAssertEqual(usage.weeklyUsage?.unit, .requests)
        XCTAssertEqual(usage.weeklyUsage?.used, 2000)
        XCTAssertEqual(usage.weeklyUsage?.total, 5000)
    }

    func testFetchUsageHandlesNumericQuotaValues() async throws {
        let json = """
        {
          "usage": { "limit": 1000, "remaining": 500, "resetTime": "2026-02-11T17:32:50Z" },
          "limits": [
            {
              "window": { "duration": 300, "timeUnit": "TIME_UNIT_MINUTE" },
              "detail": { "limit": 200, "remaining": 50 }
            }
          ]
        }
        """
        KimiMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        let provider = makeProvider()
        let usage = try await provider.fetchUsage()

        XCTAssertEqual(usage.fiveHourUsage.used, 150) // 200 - 50
        XCTAssertEqual(usage.fiveHourUsage.total, 200)
        XCTAssertEqual(usage.weeklyUsage?.used, 500) // 1000 - 500
    }

    func testFetchUsageRefreshesTokenWhenNearExpiry() async throws {
        let json = """
        {
          "usage": { "limit": "1000", "remaining": "1000" },
          "limits": [
            {
              "window": { "duration": 300, "timeUnit": "TIME_UNIT_MINUTE" },
              "detail": { "limit": "100", "remaining": "100" }
            }
          ]
        }
        """
        KimiMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        // Credential already expired (past) → provider must call the refresher.
        let expiredCredential = Self.credential(expiresAt: 0)
        let provider = KimiUsageProvider(
            apiClient: APIClient(session: KimiMockURLProtocol.session()),
            credentialProvider: { expiredCredential },
            tokenRefresher: { _ in
                Self.refresherCalled = true
                return Self.credential(token: "refreshed_access_token", expiresAt: Date.distantFuture.timeIntervalSince1970)
            }
        )

        _ = try await provider.fetchUsage()

        XCTAssertTrue(Self.refresherCalled)
        XCTAssertEqual(KimiMockURLProtocol.requestCount, 1)
        XCTAssertEqual(
            KimiMockURLProtocol.authorizations,
            ["Bearer refreshed_access_token"]
        )
    }

    func testFetchUsageSkipsRefreshWhenTokenFresh() async throws {
        let json = """
        {
          "limits": [
            {
              "window": { "duration": 300, "timeUnit": "TIME_UNIT_MINUTE" },
              "detail": { "limit": "100", "remaining": "50" }
            }
          ]
        }
        """
        KimiMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        let freshCredential = Self.credential(token: "fresh_token", expiresAt: Date.distantFuture.timeIntervalSince1970)
        let provider = KimiUsageProvider(
            apiClient: APIClient(session: KimiMockURLProtocol.session()),
            credentialProvider: { freshCredential },
            tokenRefresher: { _ in
                Self.refresherCalled = true
                return freshCredential
            }
        )

        _ = try await provider.fetchUsage()

        XCTAssertFalse(Self.refresherCalled)
        XCTAssertEqual(KimiMockURLProtocol.authorizations, ["Bearer fresh_token"])
    }

    func testFetchUsageThrowsUnauthorizedWhenRefreshFails() async {
        let expiredCredential = Self.credential(expiresAt: 0)
        let provider = KimiUsageProvider(
            apiClient: APIClient(session: KimiMockURLProtocol.session()),
            credentialProvider: { expiredCredential },
            tokenRefresher: { _ in nil }
        )

        do {
            _ = try await provider.fetchUsage()
            XCTFail("Expected unauthorized error")
        } catch let error as APIError {
            guard case .unauthorized = error else {
                XCTFail("Expected unauthorized, got \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testFetchUsageThrowsUnauthorizedWhenCredentialMissing() async {
        let provider = KimiUsageProvider(
            apiClient: APIClient(session: KimiMockURLProtocol.session()),
            credentialProvider: { nil },
            tokenRefresher: { _ in nil }
        )

        do {
            _ = try await provider.fetchUsage()
            XCTFail("Expected unauthorized error")
        } catch let error as APIError {
            guard case .unauthorized = error else {
                XCTFail("Expected unauthorized, got \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testFetchUsageFallsBackToZeroWhenNoWindows() async throws {
        let json = """
        {
          "usage": null,
          "limits": []
        }
        """
        KimiMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        let provider = makeProvider()
        let usage = try await provider.fetchUsage()

        XCTAssertEqual(usage.fiveHourUsage.used, 0)
        XCTAssertEqual(usage.fiveHourUsage.total, 0)
        XCTAssertNil(usage.weeklyUsage)
    }

    func testFetchUsageUsesCacheWithinTTL() async throws {
        let cached = UsageData(
            service: .kimi,
            fiveHourUsage: UsageMetric(used: 41, total: 100, unit: .requests, resetTime: nil),
            weeklyUsage: UsageMetric(used: 4, total: 1000, unit: .requests, resetTime: nil),
            lastUpdated: Date(timeIntervalSince1970: 1234),
            isAvailable: true,
            planName: "Cached"
        )
        KimiUsageProvider.updateCache(cached, now: Date())

        let provider = makeProvider()
        let usage = try await provider.fetchUsage()

        XCTAssertEqual(usage.planName, "Cached")
        XCTAssertEqual(usage.fiveHourUsage.used, 41)
        XCTAssertEqual(KimiMockURLProtocol.requestCount, 0)
    }

    func testCachedIfFreshReturnsNilWhenExpired() {
        let cached = UsageData(
            service: .kimi,
            fiveHourUsage: UsageMetric(used: 1, total: 100, unit: .requests, resetTime: nil),
            weeklyUsage: UsageMetric(used: 1, total: 10, unit: .requests, resetTime: nil),
            lastUpdated: Date(timeIntervalSince1970: 0),
            isAvailable: true,
            planName: nil
        )
        KimiUsageProvider.updateCache(cached, now: Date(timeIntervalSince1970: 1000))

        let now = Date(timeIntervalSince1970: 1000 + KimiUsageProvider.minCacheTTL + 1)
        XCTAssertNil(KimiUsageProvider.cachedIfFresh(now: now))
    }

    func testNeedsRefreshLogic() {
        let now = Date(timeIntervalSince1970: 10_000)
        let fresh = Self.credential(token: "t", expiresAt: 10_000 + KimiUsageProvider.refreshBuffer + 60)
        XCTAssertFalse(KimiUsageProvider.needsRefresh(fresh, now: now))

        let expiring = Self.credential(token: "t", expiresAt: 10_000 + KimiUsageProvider.refreshBuffer - 1)
        XCTAssertTrue(KimiUsageProvider.needsRefresh(expiring, now: now))

        // No expiry known → never auto-refresh
        let unknownExpiry = KimiCredential(
            access_token: "t",
            refresh_token: "r",
            expires_at: nil,
            scope: nil,
            token_type: nil
        )
        XCTAssertFalse(KimiUsageProvider.needsRefresh(unknownExpiry, now: now))
    }

    func testMetricReturnsNilWhenTotalIsZero() {
        let detail = KimiQuotaDetail(
            limit: FlexibleDouble(value: 0),
            remaining: FlexibleDouble(value: 0),
            resetTime: nil
        )
        XCTAssertNil(KimiUsageProvider.metric(from: detail))
        XCTAssertNil(KimiUsageProvider.metric(from: nil))
    }

    func testFiveHourDetailMatchesDurationWindow() {
        let response = KimiUsagesResponse(
            usage: nil,
            limits: [
                KimiLimitEntry(
                    window: KimiWindow(duration: 1440, timeUnit: "TIME_UNIT_MINUTE"),
                    detail: KimiQuotaDetail(
                        limit: FlexibleDouble(value: 5000),
                        remaining: FlexibleDouble(value: 0),
                        resetTime: nil
                    )
                ),
                KimiLimitEntry(
                    window: KimiWindow(duration: 300, timeUnit: "TIME_UNIT_MINUTE"),
                    detail: KimiQuotaDetail(
                        limit: FlexibleDouble(value: 100),
                        remaining: FlexibleDouble(value: 20),
                        resetTime: nil
                    )
                )
            ],
            user: nil
        )
        let detail = KimiUsageProvider.fiveHourDetail(from: response)
        XCTAssertEqual(detail?.limit?.value, 100)
    }

    func testResolvePlanNameStripsLevelPrefix() {
        let intermediate = KimiUsagesResponse(
            usage: nil, limits: nil,
            user: KimiUser(membership: KimiMembership(level: "LEVEL_INTERMEDIATE"))
        )
        XCTAssertEqual(KimiUsageProvider.resolvePlanName(from: intermediate), "Intermediate")

        let bare = KimiUsagesResponse(
            usage: nil, limits: nil,
            user: KimiUser(membership: KimiMembership(level: nil))
        )
        XCTAssertNil(KimiUsageProvider.resolvePlanName(from: bare))
    }

    // MARK: - Helpers

    private func makeProvider() -> KimiUsageProvider {
        KimiUsageProvider(
            apiClient: APIClient(session: KimiMockURLProtocol.session()),
            credentialProvider: { Self.credential(expiresAt: Date.distantFuture.timeIntervalSince1970) },
            tokenRefresher: { _ in nil }
        )
    }

    private static func credential(
        token: String = "kimi_test_token",
        expiresAt: Double
    ) -> KimiCredential {
        KimiCredential(
            access_token: token,
            refresh_token: "kimi_test_refresh",
            expires_at: expiresAt,
            scope: "kimi-code",
            token_type: "Bearer"
        )
    }

    private func invalidateProviderCache() {
        let stale = UsageData(
            service: .kimi,
            fiveHourUsage: UsageMetric(used: 0, total: 0, unit: .requests, resetTime: nil),
            weeklyUsage: UsageMetric(used: 0, total: 0, unit: .requests, resetTime: nil),
            lastUpdated: Date(timeIntervalSince1970: 0),
            isAvailable: true,
            planName: nil
        )
        KimiUsageProvider.updateCache(stale, now: Date.distantPast)
    }
}

private final class KimiMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestCount: Int = 0
    nonisolated(unsafe) static var authorizations: [String] = []
    nonisolated(unsafe) static var stubData: Data = Data()
    nonisolated(unsafe) static var stubStatusCode: Int = 200
    nonisolated(unsafe) static var responseProvider: ((URLRequest) -> (data: Data, statusCode: Int))?

    static func reset() {
        requestCount = 0
        authorizations = []
        stubData = Data()
        stubStatusCode = 200
        responseProvider = nil
    }

    static func stubResponse(data: Data, statusCode: Int) {
        stubData = data
        stubStatusCode = statusCode
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [KimiMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        KimiMockURLProtocol.requestCount += 1
        KimiMockURLProtocol.authorizations.append(request.value(forHTTPHeaderField: "Authorization") ?? "")

        let responseData: Data
        let statusCode: Int
        if let provided = KimiMockURLProtocol.responseProvider?(request) {
            responseData = provided.data
            statusCode = provided.statusCode
        } else {
            responseData = KimiMockURLProtocol.stubData
            statusCode = KimiMockURLProtocol.stubStatusCode
        }

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
