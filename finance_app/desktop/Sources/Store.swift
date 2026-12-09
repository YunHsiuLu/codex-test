import AppKit
import Combine
import ServiceManagement

struct DesktopPreferences: Codable {
    var symbols: [String] = ["^TWII", "2330.TW", "0050.TW", "NVDA"]
    var pinned = false
    var interval = 60
}

@MainActor final class DeskStore: ObservableObject {
    @Published var preferences = DesktopPreferences()
    @Published var quotes: [String: Quote] = [:]
    @Published var failures: [String: String] = [:]
    @Published var refreshing = false
    @Published var notice: String?
    @Published var lastAttempt: Date?
    @Published var loginEnabled = false
    var onWindowModeChanged: (() -> Void)?
    var names: [String: String] = [:]
    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var refreshAgain = false
    private let folder: URL
    private let project: URL?
    private let demo: Bool
    private let client: any QuoteFetching

    init(dataFolder: URL? = nil, projectFolder: URL? = nil, client: any QuoteFetching = MarketClient()) {
        self.client = client
        demo = CommandLine.arguments.contains("--preview")
        let testDirectory = ProcessInfo.processInfo.environment["FINANCE_DESK_TEST_DATA"]
        folder = dataFolder ?? testDirectory.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("FinanceDesk", isDirectory: true)
        project = projectFolder ?? (Bundle.main.object(forInfoDictionaryKey: "FinanceProjectPath") as? String)
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let url = Bundle.main.url(forResource: "stocks", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let groups = try? JSONDecoder().decode([String: [[String: String]]].self, from: data) {
            for item in groups.values.flatMap({ $0 }) {
                if let symbol = item["ticker"], let name = item["name"] { names[symbol] = name }
            }
        }
        if !demo {
            let settings = folder.appendingPathComponent("preferences.json")
            if FileManager.default.fileExists(atPath: settings.path) {
                do {
                    preferences = try JSONDecoder().decode(DesktopPreferences.self, from: Data(contentsOf: settings))
                    preferences.symbols = Array(normalizedSymbols(preferences.symbols.joined(separator: " ")).prefix(50))
                    if ![60, 180, 300].contains(preferences.interval) { preferences.interval = 60 }
                } catch { notice = "桌面設定無法讀取，暫用預設值；原檔保留。" }
            } else if let symbols = try? readProjectWatchlist() {
                preferences.symbols = symbols
            }
            if let data = try? Data(contentsOf: folder.appendingPathComponent("quotes.json")),
               let cached = try? JSONDecoder().decode([String: Quote].self, from: data) {
                quotes = cached
                for symbol in cached.keys { failures[symbol] = "上次儲存行情，等待更新。" }
            }
        } else {
            notice = "介面預覽・示範資料，非實際行情"
            for (index, symbol) in preferences.symbols.enumerated() {
                let price = [22850.25, 1060.0, 65.35, 182.4][index]
                let now = Date()
                quotes[symbol] = Quote(symbol: symbol, price: price, previousClose: price / (index == 2 ? 0.985 : 1.012),
                    priceTime: now, timeIsExact: true, fetchedAt: now, timezone: "Asia/Taipei", currency: symbol == "NVDA" ? "USD" : "TWD",
                    points: (0..<32).map { PricePoint(time: now.addingTimeInterval(Double($0 - 31) * 60),
                        price: price * (0.99 + Double($0) * 0.0003 + sin(Double($0) * 1.3) * 0.003)) },
                    marketStart: now.addingTimeInterval(-3600), marketEnd: now.addingTimeInterval(3600))
            }
        }
        updateLoginStatus()
    }

    func start() {
        guard !demo else { return }
        schedule()
        refresh()
    }

    func stop() {
        timer?.invalidate()
        refreshTask?.cancel()
    }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Double(preferences.interval), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 5
    }

    func refresh() {
        guard !refreshing, !demo else { return }
        refreshing = true
        lastAttempt = Date()
        let symbols = preferences.symbols
        refreshTask = Task {
            // Bound concurrent requests; one quote needs daily and minute histories.
            for offset in stride(from: 0, to: symbols.count, by: 3) {
                if Task.isCancelled { break }
                let group = Array(symbols[offset..<min(offset + 3, symbols.count)])
                await withTaskGroup(of: (String, Quote?, String?).self) { tasks in
                    for symbol in group {
                        let client = self.client
                        tasks.addTask {
                            do { return (symbol, try await client.fetch(symbol), nil) }
                            catch is CancellationError { return (symbol, nil, "更新已取消。") }
                            catch let error as URLError {
                                return (symbol, nil, error.code == .timedOut ? "連線逾時，稍後會重試。" : "無法連線，請檢查網路；稍後會重試。")
                            } catch { return (symbol, nil, error.localizedDescription) }
                        }
                    }
                    for await (symbol, quote, error) in tasks {
                        guard preferences.symbols.contains(symbol) else { continue }
                        if let quote { quotes[symbol] = quote; failures[symbol] = nil }
                        else { failures[symbol] = error }
                    }
                }
            }
            refreshing = false
            persistQuotes()
            if refreshAgain && !Task.isCancelled { refreshAgain = false; refresh() }
        }
    }

    func setPinned(_ value: Bool) {
        preferences.pinned = value
        persistPreferences()
        onWindowModeChanged?()
    }

    func apply(symbols: [String], interval: Int) {
        preferences.symbols = symbols
        preferences.interval = interval
        quotes = quotes.filter { symbols.contains($0.key) }
        failures = failures.filter { symbols.contains($0.key) }
        persistPreferences()
        schedule()
        if refreshing { refreshAgain = true } else { refresh() }
    }

    func readProjectWatchlist() throws -> [String] {
        guard let project else { throw CocoaError(.fileNoSuchFile) }
        let url = project.appendingPathComponent("data/preferences.json")
        if !FileManager.default.fileExists(atPath: url.path) { return DesktopPreferences().symbols }
        let data = try Data(contentsOf: url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let symbols = object["watchlist"] as? [String] else { throw CocoaError(.coderReadCorrupt) }
        return Array(normalizedSymbols(symbols.joined(separator: " ")).prefix(50))
    }

    private func write<T: Encodable>(_ value: T, name: String) throws {
        guard !demo else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    private func persistPreferences() {
        do { try write(preferences, name: "preferences.json") }
        catch { notice = "設定無法存檔，本次操作仍有效：\(error.localizedDescription)" }
    }

    private func persistQuotes() {
        do { try write(quotes, name: "quotes.json") }
        catch { notice = "離線行情無法存檔，本次顯示仍有效。" }
    }

    func updateLoginStatus() { loginEnabled = SMAppService.mainApp.status == .enabled }

    func setLogin(_ enabled: Bool) {
        guard !demo else { return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            updateLoginStatus()
            if SMAppService.mainApp.status == .requiresApproval {
                notice = "請在「系統設定 → 一般 → 登入項目」允許 Finance Desk。"
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch { notice = "登入啟動設定未完成：\(error.localizedDescription)"; updateLoginStatus() }
    }
}
