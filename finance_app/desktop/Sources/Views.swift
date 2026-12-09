import SwiftUI

private let muted = Color(red: 0.57, green: 0.64, blue: 0.73)
private let rise = Color(red: 1.0, green: 0.39, blue: 0.43)
private let fall = Color(red: 0.27, green: 0.82, blue: 0.63)
private let ink = Color(red: 0.06, green: 0.09, blue: 0.14)

func priceText(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(2)))
}

func timeText(_ date: Date, zone: String = "Asia/Taipei", exact: Bool = true) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_TW")
    formatter.timeZone = TimeZone(identifier: zone)
    formatter.dateFormat = exact ? "MM/dd HH:mm" : "MM/dd"
    return formatter.string(from: date)
}

struct Sparkline: View {
    let points: [PricePoint]
    let color: Color
    var body: some View {
        GeometryReader { geometry in
            let values = points.map(\.price)
            let low = values.min() ?? 0
            let high = values.max() ?? 1
            let span = max(high - low, max(abs(high) * 0.0001, 0.0001))
            let start = points.first?.time ?? Date()
            let duration = max(points.last?.time.timeIntervalSince(start) ?? 1, 1)
            Path { path in
                for (index, point) in points.enumerated() {
                    let x = point.time.timeIntervalSince(start) / duration * geometry.size.width
                    let y = geometry.size.height * (0.9 - (point.price - low) / span * 0.8)
                    if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }.stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }.accessibilityLabel("最近交易日分時走勢")
    }
}

struct StockRow: View {
    let symbol: String
    let name: String
    let quote: Quote?
    let failure: String?
    let updating: Bool
    let now: Date
    private var stale: Bool { failure != nil || (quote.map { now.timeIntervalSince($0.fetchedAt) > 600 } ?? false) }
    private var tint: Color {
        guard let change = quote?.change else { return muted }
        return change > 0 ? rise : change < 0 ? fall : muted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(symbol).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(muted)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let quote {
                    if quote.points.count > 1 {
                        Sparkline(points: quote.points, color: tint).frame(width: 68, height: 28)
                    }
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(priceText(quote.price)).font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit()
                        HStack(spacing: 5) {
                            if let change = quote.change, let percent = quote.percent {
                                Text("\(change > 0 ? "+" : "")\(priceText(change))")
                                Text(String(format: "%+.2f%%", percent))
                            } else { Text("昨收未提供") }
                        }.font(.system(size: 10, weight: .semibold)).monospacedDigit().foregroundStyle(tint)
                    }
                } else {
                    Text("—").font(.system(size: 24)).foregroundStyle(muted)
                }
            }
            HStack(spacing: 5) {
                if let quote {
                    Text("\(quote.currency) · \(timeText(quote.priceTime, zone: quote.timezone, exact: quote.timeIsExact))")
                    Spacer(minLength: 4)
                    Text(stale ? "舊資料" : marketLabel(quote))
                        .foregroundStyle(stale ? Color.orange : muted)
                } else {
                    Text(updating ? "正在取得行情…" : "尚無行情")
                }
            }.font(.system(size: 10)).foregroundStyle(muted)
            if let failure {
                Text(failure).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 12)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
        .help(quote.map { "行情時間：\(timeText($0.priceTime, zone: $0.timezone, exact: $0.timeIsExact))（\($0.timezone)）\n擷取時間：\(timeText($0.fetchedAt))（台灣）\n\($0.points.count > 1 ? "圖表：最近交易日分時" : "分時走勢未提供")" } ?? "等待資料來源回應")
    }

    private func marketLabel(_ quote: Quote) -> String {
        guard let start = quote.marketStart, let end = quote.marketEnd else { return "時段未知" }
        return now >= start && now < end ? "交易時段" : "時段外"
    }
}

struct DeskView: View {
    @ObservedObject var store: DeskStore
    let settings: () -> Void
    let hide: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "chart.xyaxis.line").font(.system(size: 19, weight: .medium)).foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Finance Desk").font(.system(size: 15, weight: .semibold))
                    Text(store.preferences.pinned ? "置頂看盤" : "桌面看盤").font(.system(size: 10)).foregroundStyle(muted)
                }
                Spacer()
                icon("arrow.clockwise", label: "更新行情") { store.refresh() }.disabled(store.refreshing)
                icon(store.preferences.pinned ? "pin.fill" : "pin", label: "切換桌面／置頂") { store.setPinned(!store.preferences.pinned) }
                icon("slider.horizontal.3", label: "自選與設定", action: settings)
                icon("xmark", label: "隱藏小窗；可從選單列叫回", action: hide)
            }.padding(.horizontal, 4)
            if let notice = store.notice {
                Text(notice).font(.system(size: 11)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                ScrollView {
                    LazyVStack(spacing: 7) {
                        if store.preferences.symbols.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "chart.line.uptrend.xyaxis").font(.largeTitle).foregroundStyle(muted)
                                Text("加入你的第一檔自選股票").font(.callout)
                                Button("編輯自選", action: settings)
                            }.frame(maxWidth: .infinity).padding(.vertical, 40)
                        }
                        ForEach(store.preferences.symbols, id: \.self) { symbol in
                            StockRow(symbol: symbol, name: store.names[symbol] ?? symbol, quote: store.quotes[symbol],
                                     failure: store.failures[symbol], updating: store.refreshing, now: timeline.date)
                        }
                    }
                }
            }
            HStack(spacing: 5) {
                Circle().fill(store.refreshing ? Color.cyan : muted).frame(width: 5, height: 5)
                Text(store.refreshing ? "正在更新…" : "每 \(store.preferences.interval / 60) 分鐘更新")
                Spacer()
                Text("Yahoo · 行情可能延遲")
            }.font(.system(size: 10)).foregroundStyle(muted).padding(.horizontal, 4)
        }
        .padding(16)
        .background(LinearGradient(colors: [Color(red: 0.09, green: 0.14, blue: 0.21), ink], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .preferredColorScheme(.dark)
    }
    private func icon(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).frame(width: 21, height: 25).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(muted).help(label).accessibilityLabel(label)
    }
}

final class PreferencesDraft: ObservableObject {
    @Published var text = ""
    @Published var interval = 60
    @Published var error: String?
}

struct PreferencesView: View {
    @ObservedObject var store: DeskStore
    let done: () -> Void
    @ObservedObject var draft: PreferencesDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("你的桌面看盤").font(.title2.bold())
            Text("輸入 Yahoo 代碼，以空白、逗號或換行分隔，最多 50 檔。\n台股上市加 .TW，上櫃加 .TWO，例如 2330.TW、NVDA。").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $draft.text).font(.system(.body, design: .monospaced))
                .frame(height: 130).padding(6).overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                Menu("加入常用標的") {
                    ForEach(store.names.keys.sorted(), id: \.self) { symbol in
                        Button("\(store.names[symbol] ?? symbol)（\(symbol)）") { draft.text += "\n" + symbol }
                    }
                }
                Button("匯入網頁版自選") {
                    do { draft.text = try store.readProjectWatchlist().joined(separator: "\n"); draft.error = nil }
                    catch { draft.error = "無法讀取原專案自選清單，請手動輸入。" }
                }
            }
            Text("首次開啟會讀取網頁版自選；之後各自儲存，可隨時重新匯入。").font(.caption).foregroundStyle(.secondary)
            Picker("更新頻率", selection: $draft.interval) {
                Text("每 1 分鐘").tag(60); Text("每 3 分鐘").tag(180); Text("每 5 分鐘").tag(300)
            }.pickerStyle(.segmented)
            Toggle("顯示在其他視窗上方", isOn: Binding(get: { store.preferences.pinned }, set: { store.setPinned($0) }))
            Toggle("登入 Mac 時自動開啟", isOn: Binding(get: { store.loginEnabled }, set: { store.setLogin($0) }))
            Text("未置頂時貼在桌面，其他視窗可覆蓋；拖曳小窗上方空白處可移動。行情時間依交易所時區，滑鼠停留可查看擷取時間。").font(.caption).foregroundStyle(.secondary)
            if let error = draft.error { Text(error).foregroundStyle(.red).font(.caption) }
            if let notice = store.notice { Text(notice).foregroundStyle(.orange).font(.caption) }
            HStack {
                Spacer()
                Button("取消", action: done).keyboardShortcut(.cancelAction)
                Button("儲存自選") { save() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 460)
        .onAppear { draft.text = store.preferences.symbols.joined(separator: "\n"); draft.interval = store.preferences.interval; store.updateLoginStatus() }
    }
    private func save() {
        let symbols = normalizedSymbols(draft.text)
        let raw = draft.text.components(separatedBy: CharacterSet(charactersIn: ",，；;\n\t ")).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard raw.allSatisfy({ normalizedSymbols($0).count == 1 }) else {
            draft.error = "有無效代碼，請使用代碼而非公司名稱，例如 2330.TW。"; return
        }
        guard symbols.count <= 50 else { draft.error = "最多顯示 50 檔，請減少標的。"; return }
        store.apply(symbols: symbols, interval: draft.interval)
        done()
    }
}
