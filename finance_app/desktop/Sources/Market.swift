import Foundation

struct ChartEnvelope: Decodable {
    struct Body: Decodable { let result: [ChartResult]? }
    let chart: Body
}

struct ChartResult: Decodable {
    struct Meta: Decodable {
        struct Periods: Decodable {
            struct Period: Decodable { let start: Double?; let end: Double? }
            let regular: Period?
        }
        let currency: String?
        let exchangeTimezoneName: String?
        let regularMarketPrice: Double?
        let regularMarketTime: Double?
        let currentTradingPeriod: Periods?
    }
    struct Indicators: Decodable {
        struct Series: Decodable { let close: [Double?]? }
        let quote: [Series]?
    }
    let meta: Meta
    let timestamp: [Double]?
    let indicators: Indicators

    var points: [PricePoint] {
        zip(timestamp ?? [], indicators.quote?.first?.close ?? []).compactMap { time, price in
            guard time.isFinite, let price, price.isFinite, price > 0 else { return nil }
            return PricePoint(time: Date(timeIntervalSince1970: time), price: price)
        }.sorted { $0.time < $1.time }
    }
}

struct PricePoint: Codable { let time: Date; let price: Double }

struct Quote: Codable {
    let symbol: String
    let price: Double
    let previousClose: Double?
    let priceTime: Date
    let timeIsExact: Bool
    let fetchedAt: Date
    let timezone: String
    let currency: String
    let points: [PricePoint]
    let marketStart: Date?
    let marketEnd: Date?

    var change: Double? { previousClose.map { price - $0 } }
    var percent: Double? { previousClose.map { (price / $0 - 1) * 100 } }

    static func make(symbol: String, daily: ChartResult, intraday: ChartResult?, now: Date = Date()) throws -> Quote {
        guard let lastDaily = daily.points.last else { throw MarketError.empty }
        let zone = TimeZone(identifier: daily.meta.exchangeTimezoneName ?? "") ?? TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func day(_ date: Date) -> Date { calendar.startOfDay(for: date) }
        var latest = lastDaily
        var exact = false
        // A daily bar timestamp is its trading date, not its latest trade time.
        for meta in [daily.meta, intraday?.meta].compactMap({ $0 }) {
            if let price = meta.regularMarketPrice, price.isFinite, price > 0,
               let timestamp = meta.regularMarketTime, timestamp.isFinite {
                let time = Date(timeIntervalSince1970: timestamp)
                if time <= now.addingTimeInterval(300), day(time) >= day(lastDaily.time), time >= latest.time {
                    latest = PricePoint(time: time, price: price)
                    exact = true
                }
            }
        }
        if let minute = intraday?.points.last, minute.time >= latest.time {
            latest = minute
            exact = true
        }
        let reference = daily.points.last { day($0.time) < day(latest.time) }?.price
        var points = (intraday?.points ?? []).filter { day($0.time) == day(latest.time) && $0.time <= latest.time }
        if let last = points.last, latest.time > last.time { points.append(latest) }
        let regular = daily.meta.currentTradingPeriod?.regular
        return Quote(symbol: symbol, price: latest.price, previousClose: reference,
                     priceTime: latest.time, timeIsExact: exact, fetchedAt: now,
                     timezone: zone.identifier, currency: daily.meta.currency ?? "—", points: points,
                     marketStart: regular?.start.map(Date.init(timeIntervalSince1970:)),
                     marketEnd: regular?.end.map(Date.init(timeIntervalSince1970:)))
    }
}

enum MarketError: LocalizedError {
    case empty, response(Int)
    var errorDescription: String? {
        switch self {
        case .empty: return "來源未提供有效行情，請確認代碼。"
        case .response(429): return "來源暫時限制請求，稍後會重試。"
        case .response(let code): return "行情服務暫時無法使用（\(code)）。"
        }
    }
}

protocol QuoteFetching: Sendable {
    func fetch(_ symbol: String) async throws -> Quote
}

struct MarketClient: QuoteFetching {
    private func chart(_ symbol: String, interval: String, range: String) async throws -> ChartResult {
        var url = URLComponents(string: "https://query1.finance.yahoo.com")!
        url.path = "/v8/finance/chart/\(symbol)"
        url.queryItems = [URLQueryItem(name: "interval", value: interval), URLQueryItem(name: "range", value: range),
                          URLQueryItem(name: "includePrePost", value: "false")]
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("FinanceDesk/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw MarketError.response((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let body = try JSONDecoder().decode(ChartEnvelope.self, from: data)
        guard let result = body.chart.result?.first else { throw MarketError.empty }
        return result
    }

    func fetch(_ symbol: String) async throws -> Quote {
        async let daily = chart(symbol, interval: "1d", range: "1mo")
        async let intraday = try? chart(symbol, interval: "1m", range: "5d")
        return try await Quote.make(symbol: symbol, daily: daily, intraday: intraday)
    }
}

func normalizedSymbols(_ text: String) -> [String] {
    var seen = Set<String>()
    return text.uppercased().components(separatedBy: CharacterSet(charactersIn: ",，；;\n\t ")).compactMap {
        let value = $0.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: "^[A-Z0-9^][A-Z0-9.^=_-]{0,29}$", options: .regularExpression) != nil,
              seen.insert(value).inserted else { return nil }
        return value
    }
}
