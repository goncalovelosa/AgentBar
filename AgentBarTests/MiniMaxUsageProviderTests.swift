import XCTest
@testable import AgentBar

final class MiniMaxUsageProviderTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MiniMaxMockURLProtocol.reset()
        invalidateProviderCache()
    }

    override func tearDown() {
        MiniMaxMockURLProtocol.reset()
        invalidateProviderCache()
        super.tearDown()
    }

    func testFetchUsageParsesIntervalAndWeeklyPercent() async throws {
        let json = """
        {
          "base_resp": { "status_code": 0, "status_msg": "success" },
          "model_remains": [
            {
              "model_name": "general",
              "current_interval_remaining_percent": 72.5,
              "current_weekly_remaining_percent": 85.0,
              "end_time": 1749000000,
              "weekly_end_time": 1749600000,
              "current_weekly_status": 1,
              "current_subscribe_title": "Max"
            }
          ]
        }
        """
        MiniMaxMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        let provider = makeProvider(credential: "minimax_test_key")
        let usage = try await provider.fetchUsage()

        XCTAssertEqual(usage.service, .minimax)
        XCTAssertTrue(usage.isAvailable)
        XCTAssertEqual(usage.planName, "Max")

        // remaining 72.5% → used 27.5%
        XCTAssertEqual(usage.fiveHourUsage.unit, .percent)
        XCTAssertEqual(usage.fiveHourUsage.used, 27.5, accuracy: 0.0001)
        XCTAssertEqual(usage.fiveHourUsage.total, 100)
        XCTAssertEqual(usage.fiveHourUsage.resetTime, Date(timeIntervalSince1970: 1749000000))

        XCTAssertEqual(usage.weeklyUsage?.unit, .percent)
        XCTAssertEqual(try XCTUnwrap(usage.weeklyUsage).used, 15.0, accuracy: 0.0001)
        XCTAssertEqual(usage.weeklyUsage?.total, 100)
        XCTAssertEqual(usage.weeklyUsage?.resetTime, Date(timeIntervalSince1970: 1749600000))
    }

    func testFetchUsageConvertsMillisecondEpoch() {
        // 1749000000000 ms → 1749000000 s
        let date = MiniMaxUsageProvider.epochToDate(1_749_000_000_000)
        XCTAssertEqual(date, Date(timeIntervalSince1970: 1_749_000_000))
    }

    func testFetchUsageOmitsWeeklyWhenWindowInactive() async throws {
        // Legacy plans: weekly window not active (status != 1). Even though a
        // weekly percent is present, it must NOT be surfaced.
        let json = """
        {
          "base_resp": { "status_code": 0 },
          "model_remains": [
            {
              "model_name": "general",
              "current_interval_remaining_percent": 50,
              "current_weekly_remaining_percent": 0,
              "end_time": 1749000000,
              "current_weekly_status": 2
            }
          ]
        }
        """
        MiniMaxMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        let provider = makeProvider(credential: "minimax_test_key")
        let usage = try await provider.fetchUsage()

        XCTAssertEqual(usage.fiveHourUsage.used, 50, accuracy: 0.0001)
        XCTAssertNil(usage.weeklyUsage)
    }

    func testFetchUsageSelectsGeneralEntryWhenNotFirst() async throws {
        let json = """
        {
          "base_resp": { "status_code": 0 },
          "model_remains": [
            {
              "model_name": "video",
              "current_interval_remaining_percent": 10,
              "current_weekly_status": 1
            },
            {
              "model_name": "general",
              "current_interval_remaining_percent": 90,
              "current_weekly_remaining_percent": 80,
              "end_time": 1749000000,
              "weekly_end_time": 1749600000,
              "current_weekly_status": 1
            }
          ]
        }
        """
        MiniMaxMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        let provider = makeProvider(credential: "minimax_test_key")
        let usage = try await provider.fetchUsage()

        // general entry: 90% remaining → 10% used
        XCTAssertEqual(usage.fiveHourUsage.used, 10, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(usage.weeklyUsage).used, 20, accuracy: 0.0001)
    }

    func testFetchUsageThrowsUnauthorizedWhenAPIKeyMissing() async {
        let provider = makeProvider(credential: nil)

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

    func testFetchUsageThrowsNoDataWhenModelRemainsMissing() async throws {
        let json = """
        {
          "base_resp": { "status_code": 0 }
        }
        """
        MiniMaxMockURLProtocol.stubResponse(data: Data(json.utf8), statusCode: 200)

        let provider = makeProvider(credential: "minimax_test_key")

        do {
            _ = try await provider.fetchUsage()
            XCTFail("Expected noData error")
        } catch let error as APIError {
            guard case .noData = error else {
                XCTFail("Expected noData, got \(error)")
                return
            }
        }
    }

    func testFetchUsageUsesCacheWithinTTL() async throws {
        let cached = UsageData(
            service: .minimax,
            fiveHourUsage: UsageMetric(used: 33, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: UsageMetric(used: 3, total: 100, unit: .percent, resetTime: nil),
            lastUpdated: Date(timeIntervalSince1970: 1234),
            isAvailable: true,
            planName: "Cached"
        )
        MiniMaxUsageProvider.updateCache(cached, now: Date())

        let provider = makeProvider(credential: "minimax_test_key")
        let usage = try await provider.fetchUsage()

        XCTAssertEqual(usage.planName, "Cached")
        XCTAssertEqual(usage.fiveHourUsage.used, 33)
        XCTAssertEqual(MiniMaxMockURLProtocol.requestCount, 0)
    }

    func testCachedIfFreshReturnsNilWhenExpired() {
        let cached = UsageData(
            service: .minimax,
            fiveHourUsage: UsageMetric(used: 1, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: UsageMetric(used: 1, total: 100, unit: .percent, resetTime: nil),
            lastUpdated: Date(timeIntervalSince1970: 0),
            isAvailable: true,
            planName: nil
        )
        MiniMaxUsageProvider.updateCache(cached, now: Date(timeIntervalSince1970: 1000))

        let now = Date(timeIntervalSince1970: 1000 + MiniMaxUsageProvider.minCacheTTL + 1)
        XCTAssertNil(MiniMaxUsageProvider.cachedIfFresh(now: now))
    }

    func testResolvePlanNamePrefersSubscribeTitle() {
        let entry = MiniMaxModelRemains(
            model_name: nil,
            current_interval_remaining_percent: nil,
            current_weekly_remaining_percent: nil,
            end_time: nil,
            weekly_end_time: nil,
            current_weekly_status: nil,
            current_subscribe_title: "Ultra",
            plan_name: "monthly_ultra"
        )
        XCTAssertEqual(MiniMaxUsageProvider.resolvePlanName(from: entry), "Ultra")

        let noTitle = MiniMaxModelRemains(
            model_name: nil,
            current_interval_remaining_percent: nil,
            current_weekly_remaining_percent: nil,
            end_time: nil,
            weekly_end_time: nil,
            current_weekly_status: nil,
            current_subscribe_title: nil,
            plan_name: "plus"
        )
        XCTAssertEqual(MiniMaxUsageProvider.resolvePlanName(from: noTitle), "plus")
    }

    private func makeProvider(credential: String? = "minimax_test_key") -> MiniMaxUsageProvider {
        MiniMaxUsageProvider(
            apiClient: APIClient(session: MiniMaxMockURLProtocol.session()),
            credentialProvider: { credential }
        )
    }

    private func invalidateProviderCache() {
        let stale = UsageData(
            service: .minimax,
            fiveHourUsage: UsageMetric(used: 0, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: UsageMetric(used: 0, total: 100, unit: .percent, resetTime: nil),
            lastUpdated: Date(timeIntervalSince1970: 0),
            isAvailable: true,
            planName: nil
        )
        MiniMaxUsageProvider.updateCache(stale, now: Date.distantPast)
    }
}

private final class MiniMaxMockURLProtocol: URLProtocol, @unchecked Sendable {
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
        config.protocolClasses = [MiniMaxMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        MiniMaxMockURLProtocol.requestCount += 1
        MiniMaxMockURLProtocol.authorizations.append(request.value(forHTTPHeaderField: "Authorization") ?? "")

        let responseData: Data
        let statusCode: Int
        if let provided = MiniMaxMockURLProtocol.responseProvider?(request) {
            responseData = provided.data
            statusCode = provided.statusCode
        } else {
            responseData = MiniMaxMockURLProtocol.stubData
            statusCode = MiniMaxMockURLProtocol.stubStatusCode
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
