import Foundation

enum TestError: Error { case failed(String) }

func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestError.failed(message) }
}

func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

func chart(_ dates: [String], _ prices: [Double?], time: String? = nil, price: Double? = nil,
           zone: String = "America/New_York") throws -> ChartResult {
    var meta: [String: Any] = ["exchangeTimezoneName": zone, "currency": "USD"]
    if let time { meta["regularMarketTime"] = date(time).timeIntervalSince1970 }
    if let price { meta["regularMarketPrice"] = price }
    let data = try JSONSerialization.data(withJSONObject: ["meta": meta,
        "timestamp": dates.map { date($0).timeIntervalSince1970 },
        "indicators": ["quote": [["close": prices.map { $0 as Any? ?? NSNull() }]]]])
    return try JSONDecoder().decode(ChartResult.self, from: data)
}

actor FakeClient: QuoteFetching {
    var failing = false
    var calls = 0
    func setFailing() { failing = true }
    func fetch(_ symbol: String) async throws -> Quote {
        calls += 1
        if failing { throw URLError(.notConnectedToInternet) }
        return Quote(symbol: symbol, price: 105, previousClose: 100,
                     priceTime: date("2026-12-08T21:00:00Z"), timeIsExact: true, fetchedAt: Date(),
                     timezone: "America/New_York", currency: "USD", points: [], marketStart: nil, marketEnd: nil)
    }
}

@main struct Tests {
    @MainActor static func main() async throws {
        let now = date("2026-12-09T22:00:00Z")
        let daily = try chart(["2026-12-07T14:30:00Z", "2026-12-08T14:30:00Z"], [100, 105],
                              time: "2026-12-08T21:00:00Z", price: 105)
        let minute = try chart(["2026-12-08T14:30:00Z", "2026-12-08T20:59:00Z"], [110, 104])
        let quote = try Quote.make(symbol: "AAPL", daily: daily, intraday: minute, now: now)
        try require(quote.price == 105 && quote.previousClose == 100, "Closing auction must beat an older minute bar")
        try require(abs(quote.percent! - 5) < 0.0001, "Change must use yesterday's close, not today's open")
        try require(quote.points.count == 3 && quote.points.last?.price == 105, "Chart must include the newer closing quote")
        print("PASS closing quote, previous close, chart endpoint")

        let tomorrow = try chart(["2026-12-09T14:30:00Z", "2026-12-09T15:00:00Z"], [110, 112])
        let advanced = try Quote.make(symbol: "AAPL", daily: daily, intraday: tomorrow, now: now)
        try require(advanced.price == 112 && advanced.previousClose == 105, "New session must use the last daily close")
        try require(advanced.points.count == 2, "Do not mix sessions across midnight in Taiwan")
        let old = try chart(["2026-12-07T20:59:00Z"], [99])
        let oldQuote = try Quote.make(symbol: "AAPL", daily: daily, intraday: old, now: now)
        try require(oldQuote.price == 105 && oldQuote.points.isEmpty, "Old intraday must not replace newer daily or appear as today's chart")
        print("PASS new session, timezone separation, stale intraday")

        let only = try chart(["2026-12-08T14:30:00Z"], [105])
        let single = try Quote.make(symbol: "IPO", daily: only, intraday: nil, now: now)
        try require(single.previousClose == nil && single.percent == nil && !single.timeIsExact,
                    "Missing reference must stay absent; daily bar must not claim exact trade time")
        let empty = try chart(["2026-12-08T14:30:00Z", "2026-12-08T15:30:00Z"], [nil, -1])
        do {
            _ = try Quote.make(symbol: "BAD", daily: empty, intraday: nil, now: now)
            throw TestError.failed("Empty data must fail")
        } catch MarketError.empty {}
        try require(normalizedSymbols(" 2330.tw，aapl\nAAPL;^TWII TWD=X invalid! ") == ["2330.TW", "AAPL", "^TWII", "TWD=X"], "Normalize and deduplicate valid symbols")
        let roundtrip = try JSONDecoder().decode(Quote.self, from: JSONEncoder().encode(quote))
        try require(roundtrip.price == quote.price && roundtrip.priceTime == quote.priceTime, "Cache must retain exact quote data")
        print("PASS missing reference, invalid data, symbols, cache roundtrip")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("finance-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("data"), withIntermediateDirectories: true)
        let original = Data("{\"watchlist\":[\"AAPL\",\"2330.TW\"],\"selected\":\"AAPL\",\"unrelated\":42}".utf8)
        let originalPath = project.appendingPathComponent("data/preferences.json")
        try original.write(to: originalPath)
        let client = FakeClient()
        let store = DeskStore(dataFolder: root.appendingPathComponent("desktop"), projectFolder: project, client: client)
        try require(store.preferences.symbols == ["AAPL", "2330.TW"], "First run must import web watchlist")
        store.refresh()
        store.refresh()
        while store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        let calls = await client.calls
        try require(calls == 2, "Concurrent refresh should not duplicate requests")
        try require(store.quotes.count == 2 && store.failures.isEmpty, "Successful quotes must become visible")
        await client.setFailing()
        store.refresh()
        while store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(store.quotes["AAPL"]?.price == 105 && store.failures["AAPL"] != nil, "Offline mode must retain and mark last good quote")
        store.apply(symbols: ["NVDA"], interval: 180)
        while store.refreshing { try await Task.sleep(nanoseconds: 10_000_000) }
        store.stop()
        let restarted = DeskStore(dataFolder: root.appendingPathComponent("desktop"), projectFolder: project, client: client)
        try require(restarted.preferences.symbols == ["NVDA"] && restarted.preferences.interval == 180,
                    "Desktop preferences must survive restart")
        let unchanged = try Data(contentsOf: originalPath)
        try require(unchanged == original, "Desktop edits must preserve original web settings")
        print("PASS import, refresh guard, offline retention, restart, web settings preserved")
        print("All checks passed.")
    }
}
