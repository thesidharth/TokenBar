import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class UsageStore: ObservableObject {
    @Published var selectedRange: TimeRange = .today {
        didSet { recomputeSnapshots() }
    }
    @Published var selectedTab: DashboardTab = .overview
    @Published var isRefreshing = false
    @Published var lastScannedAt: Date?
    @Published var now: Date = Date()

    @Published var providerSnapshots: [ProviderSnapshot] = []
    @Published var totalTotals: TokenTotals = TokenTotals()
    @Published var dailyBuckets: [DailyBucket] = []
    @Published var modelBreakdown: [ModelBreakdown] = []
    @Published var menuBarImage: NSImage = NSImage(size: NSSize(width: 24, height: 18))

    private var lastMenuBarKey: String = ""

    // User-configurable settings persisted in UserDefaults
    @AppStorage("menuBarMode") var menuBarModeRaw: String = MenuBarMode.limitAndTime.rawValue {
        didSet { updateMenuBarImageIfNeeded(force: true) }
    }
    @AppStorage("showRemainingPercent") var showRemainingPercent: Bool = false {
        didSet { updateMenuBarImageIfNeeded(force: true) }
    }
    @AppStorage("refreshIntervalSeconds") var refreshIntervalSeconds: Int = 60
    @AppStorage("showChatGPT") var showChatGPT: Bool = true {
        didSet { updateMenuBarImageIfNeeded(force: true) }
    }
    @AppStorage("showClaude") var showClaude: Bool = true {
        didSet { updateMenuBarImageIfNeeded(force: true) }
    }
    @AppStorage("showAntigravity") var showAntigravity: Bool = true {
        didSet { updateMenuBarImageIfNeeded(force: true) }
    }
    @AppStorage("includeCacheInCount") var includeCacheInCount: Bool = true
    @AppStorage("claude5hBudget") var claude5hBudget: Double = 250_000
    @AppStorage("claude7dBudget") var claude7dBudget: Double = 5_750_000
    @AppStorage("claudePlanLabel") var claudePlanLabel: String = "Pro"
    @AppStorage("antigravity5hBudget") var antigravity5hBudget: Double = 500_000
    @AppStorage("antigravity7dBudget") var antigravity7dBudget: Double = 5_000_000
    @AppStorage("antigravityPlanLabel") var antigravityPlanLabel: String = "AI Pro"

    // Optional manual refill overrides (epoch seconds, 0 = auto)
    @AppStorage("manualReset_chatgpt") var manualResetChatGPT: Double = 0
    @AppStorage("manualReset_claude") var manualResetClaude: Double = 0
    @AppStorage("manualReset_antigravity") var manualResetAntigravity: Double = 0

    var menuBarMode: MenuBarMode {
        get { MenuBarMode(rawValue: menuBarModeRaw) ?? .limitAndTime }
        set { menuBarModeRaw = newValue.rawValue; objectWillChange.send() }
    }

    private let parser = LogParser()
    private var dataset: ParsedDataset?
    private var refreshTimer: Timer?
    private var tickTimer: Timer?

    private let launchAgentLabel = "com.tokenbar.agent"
    private var launchAgentURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    init() {
        updateMenuBarImageIfNeeded(force: true)
        Task { await refresh() }
        startTimers()
    }

    deinit {
        refreshTimer?.invalidate()
        tickTimer?.invalidate()
    }

    func startTimers() {
        refreshTimer?.invalidate()
        let interval = max(15, TimeInterval(refreshIntervalSeconds))
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in await self.refresh() }
        }

        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.now = Date()
                self.updateMenuBarImageIfNeeded()
            }
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let parsed = await parser.scanAll()
        self.dataset = parsed
        self.lastScannedAt = parsed.scannedAt
        self.now = Date()
        recomputeSnapshots()
        isRefreshing = false
    }

    func manualResetEpoch(for provider: Provider) -> Double {
        switch provider {
        case .chatgpt: return manualResetChatGPT
        case .claude: return manualResetClaude
        case .antigravity: return manualResetAntigravity
        }
    }

    func setManualReset(for provider: Provider, date: Date?) {
        let value = date?.timeIntervalSince1970 ?? 0
        switch provider {
        case .chatgpt: manualResetChatGPT = value
        case .claude: manualResetClaude = value
        case .antigravity: manualResetAntigravity = value
        }
        recomputeSnapshots()
    }

    func recomputeSnapshots() {
        guard let dataset else { return }
        let current = Date()
        let rangeCutoff = selectedRange.cutoff(relativeTo: current)
        let fiveHourCutoff = current.addingTimeInterval(-5 * 3600)
        let sevenDayCutoff = current.addingTimeInterval(-7 * 24 * 3600)

        var rangeEventsByProvider: [Provider: [UsageEvent]] = [.chatgpt: [], .claude: [], .antigravity: []]
        var allEventsByProvider: [Provider: [UsageEvent]] = [.chatgpt: [], .claude: [], .antigravity: []]
        var globalTotals = TokenTotals()
        var globalSessions = Set<String>()
        var modelMap: [String: (provider: Provider, model: String, total: Int, active: Int, cost: Double, count: Int)] = [:]

        for ev in dataset.events {
            allEventsByProvider[ev.provider, default: []].append(ev)
            if let cutoff = rangeCutoff, ev.timestamp < cutoff { continue }
            rangeEventsByProvider[ev.provider, default: []].append(ev)

            globalTotals.uncachedInput += ev.uncachedInput
            globalTotals.cacheWrite += ev.cacheWrite
            globalTotals.cacheRead += ev.cacheRead
            globalTotals.output += ev.output
            globalTotals.reasoning += ev.reasoning
            globalTotals.estimatedCost += ev.estimatedCost
            globalTotals.eventCount += 1
            globalSessions.insert("\(ev.provider.rawValue):\(ev.sessionID)")

            let mKey = "\(ev.provider.rawValue):\(ev.model)"
            var entry = modelMap[mKey] ?? (ev.provider, ev.model, 0, 0, 0, 0)
            entry.total += ev.totalTokens
            entry.active += ev.activeTokens
            entry.cost += ev.estimatedCost
            entry.count += 1
            modelMap[mKey] = entry
        }
        globalTotals.sessionCount = globalSessions.count
        totalTotals = globalTotals

        modelBreakdown = modelMap.values
            .map { ModelBreakdown(provider: $0.provider, model: $0.model, totalTokens: $0.total, activeTokens: $0.active, estimatedCost: $0.cost, count: $0.count) }
            .sorted { $0.estimatedCost > $1.estimatedCost }

        // Build 7-day history buckets
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: current)
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "EEE"
        var buckets: [Date: DailyBucket] = [:]
        for offset in (0..<7).reversed() {
            if let day = cal.date(byAdding: .day, value: -offset, to: todayStart) {
                let label = offset == 0 ? "Today" : dayFormatter.string(from: day)
                buckets[day] = DailyBucket(date: day, dayLabel: label, byProvider: [:], costByProvider: [:])
            }
        }
        for ev in dataset.events {
            let day = cal.startOfDay(for: ev.timestamp)
            guard var bucket = buckets[day] else { continue }
            let val = includeCacheInCount ? ev.totalTokens : ev.activeTokens
            bucket.byProvider[ev.provider, default: 0] += val
            bucket.costByProvider[ev.provider, default: 0] += ev.estimatedCost
            buckets[day] = bucket
        }
        dailyBuckets = buckets.values.sorted { $0.date < $1.date }

        // Build per-provider snapshots
        var snapshots: [ProviderSnapshot] = []
        for provider in Provider.allCases {
            let pRange = rangeEventsByProvider[provider] ?? []
            let pAll = allEventsByProvider[provider] ?? []

            var totals = TokenTotals()
            var sessions = Set<String>()
            for ev in pRange {
                totals.uncachedInput += ev.uncachedInput
                totals.cacheWrite += ev.cacheWrite
                totals.cacheRead += ev.cacheRead
                totals.output += ev.output
                totals.reasoning += ev.reasoning
                totals.estimatedCost += ev.estimatedCost
                totals.eventCount += 1
                sessions.insert(ev.sessionID)
            }
            totals.sessionCount = sessions.count

            let fiveHourEvents = pAll.filter { $0.timestamp >= fiveHourCutoff }
            let sevenDayEvents = pAll.filter { $0.timestamp >= sevenDayCutoff }

            let h5Active = fiveHourEvents.reduce(0) { $0 + $1.activeTokens }
            let h5Total = fiveHourEvents.reduce(0) { $0 + $1.totalTokens }
            let d7Active = sevenDayEvents.reduce(0) { $0 + $1.activeTokens }
            let d7Total = sevenDayEvents.reduce(0) { $0 + $1.totalTokens }

            let latestEvent = pAll.max(by: { $0.timestamp < $1.timestamp })
            let manualEpoch = manualResetEpoch(for: provider)
            let manualDate: Date? = manualEpoch > current.timeIntervalSince1970
                ? Date(timeIntervalSince1970: manualEpoch) : nil

            let primary: RateLimitWindow
            let secondary: RateLimitWindow
            var planLabel: String?

            switch provider {
            case .chatgpt:
                let codex = dataset.codexLimits
                planLabel = codex?.planType?.capitalized ?? "Plus"
                if let liveP = codex?.primary {
                    primary = RateLimitWindow(
                        usedPercent: (liveP.resetsAt.map { $0 <= current } ?? false) ? 0 : liveP.usedPercent,
                        windowMinutes: liveP.windowMinutes,
                        resetsAt: manualDate ?? liveP.resetsAt,
                        sourceLabel: manualDate != nil ? "Manual" : "Live",
                        updatedAt: liveP.updatedAt
                    )
                } else {
                    primary = estimatedWindow(events: fiveHourEvents, budget: 500_000, minutes: 300, manualReset: manualDate, now: current)
                }
                if let liveS = codex?.secondary {
                    secondary = RateLimitWindow(
                        usedPercent: (liveS.resetsAt.map { $0 <= current } ?? false) ? 0 : liveS.usedPercent,
                        windowMinutes: liveS.windowMinutes,
                        resetsAt: liveS.resetsAt,
                        sourceLabel: "Live",
                        updatedAt: liveS.updatedAt
                    )
                } else {
                    secondary = estimatedWindow(events: sevenDayEvents, budget: 5_000_000, minutes: 10080, manualReset: nil, now: current)
                }

            case .claude:
                planLabel = claudePlanLabel
                primary = estimatedWindow(events: fiveHourEvents, budget: max(10_000, claude5hBudget), minutes: 300, manualReset: manualDate, now: current)
                secondary = estimatedWindow(events: sevenDayEvents, budget: max(100_000, claude7dBudget), minutes: 10080, manualReset: nil, now: current)

            case .antigravity:
                planLabel = antigravityPlanLabel
                primary = estimatedWindow(events: fiveHourEvents, budget: max(10_000, antigravity5hBudget), minutes: 300, manualReset: manualDate, now: current)
                secondary = estimatedWindow(events: sevenDayEvents, budget: max(100_000, antigravity7dBudget), minutes: 10080, manualReset: nil, now: current)
            }

            snapshots.append(ProviderSnapshot(
                provider: provider,
                totals: totals,
                fiveHourActiveTokens: h5Active,
                fiveHourTotalTokens: h5Total,
                sevenDayActiveTokens: d7Active,
                sevenDayTotalTokens: d7Total,
                primaryWindow: primary,
                secondaryWindow: secondary,
                latestModel: latestEvent?.model,
                planLabel: planLabel,
                lastActivity: latestEvent?.timestamp,
                filesScanned: dataset.fileCounts[provider] ?? 0
            ))
        }

        providerSnapshots = snapshots
        updateMenuBarImageIfNeeded(force: true)
    }

    private func estimatedWindow(
        events: [UsageEvent],
        budget: Double,
        minutes: Int,
        manualReset: Date?,
        now: Date
    ) -> RateLimitWindow {
        let activeUsed = Double(events.reduce(0) { $0 + $1.activeTokens })
        let pct = min(100, (activeUsed / max(1, budget)) * 100.0)
        var resetDate = manualReset
        if resetDate == nil, let oldest = events.map(\.timestamp).min() {
            let candidate = oldest.addingTimeInterval(Double(minutes) * 60.0)
            if candidate > now {
                resetDate = candidate
            }
        }
        return RateLimitWindow(
            usedPercent: pct,
            windowMinutes: minutes,
            resetsAt: resetDate,
            sourceLabel: manualReset != nil ? "Manual" : "Est.",
            updatedAt: events.map(\.timestamp).max()
        )
    }

    func isProviderVisible(_ provider: Provider) -> Bool {
        switch provider {
        case .chatgpt: return showChatGPT
        case .claude: return showClaude
        case .antigravity: return showAntigravity
        }
    }

    func setProviderVisible(_ provider: Provider, _ visible: Bool) {
        switch provider {
        case .chatgpt: showChatGPT = visible
        case .claude: showClaude = visible
        case .antigravity: showAntigravity = visible
        }
        objectWillChange.send()
    }

    var visibleSnapshots: [ProviderSnapshot] {
        providerSnapshots.filter { isProviderVisible($0.provider) }
    }

    // MARK: - Menu Bar Helpers

    func displayPercent(for window: RateLimitWindow) -> Int {
        let used = window.usedPercent
        let value = showRemainingPercent ? (100.0 - used) : used
        return Int(max(0, min(100, value)).rounded())
    }

    /// Calibrates the estimated 5h or 7d token budget so current local usage equals `actualUsedPercent`.
    func calibrateBudget(provider: Provider, isWeekly: Bool, actualUsedPercent: Double) {
        guard actualUsedPercent > 0,
              let snap = providerSnapshots.first(where: { $0.provider == provider }) else { return }
        let active = Double(isWeekly ? snap.sevenDayActiveTokens : snap.fiveHourActiveTokens)
        guard active > 0 else { return }
        let clampedPct = max(1, min(100, actualUsedPercent))
        let newBudget = max(10_000, (active / (clampedPct / 100.0)).rounded())
        switch provider {
        case .claude:
            if isWeekly { claude7dBudget = newBudget } else { claude5hBudget = newBudget }
        case .antigravity:
            if isWeekly { antigravity7dBudget = newBudget } else { antigravity5hBudget = newBudget }
        case .chatgpt:
            break
        }
        recomputeSnapshots()
    }

    private func currentMenuBarKey(isDark: Bool) -> String {
        let snaps = visibleSnapshots
        if providerSnapshots.isEmpty { return "loading|\(isDark)" }
        if snaps.isEmpty { return "empty|\(isDark)" }
        let parts = snaps.map { snap -> String in
            let pct = displayPercent(for: snap.primaryWindow)
            let cd: String
            if let reset = snap.primaryWindow.resetsAt, reset > now {
                cd = Self.formatShortCountdown(to: reset, from: now)
            } else {
                cd = "ok"
            }
            return "\(snap.provider.rawValue):\(pct):\(cd)"
        }
        return "\(menuBarModeRaw)|\(showRemainingPercent)|\(isDark)|\(parts.joined(separator: ","))"
    }

    func updateMenuBarImageIfNeeded(force: Bool = false) {
        let isDark: Bool = {
            let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua
        }()
        let key = currentMenuBarKey(isDark: isDark)
        guard force || key != lastMenuBarKey else { return }
        lastMenuBarKey = key
        menuBarImage = makeMenuBarStripImage(isDark: isDark)
    }

    /// Generates a pixel-crisp FULL-COLOR NSImage containing the exact original brand logos,
    /// limit %, and refill timers with appearance-aware text color for Dark/Light macOS menu bars.
    func makeMenuBarStripImage(isDark: Bool) -> NSImage {
        let snaps = visibleSnapshots
        let mode = menuBarMode
        let textColor: NSColor = isDark ? .white : .black
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let sepFont = NSFont.systemFont(ofSize: 11, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        let sepAttrs: [NSAttributedString.Key: Any] = [
            .font: sepFont,
            .foregroundColor: textColor.withAlphaComponent(0.35)
        ]

        struct Item {
            let provider: Provider
            let text: String
        }

        var items: [Item] = []

        if providerSnapshots.isEmpty {
            let fallback = NSImage(size: NSSize(width: 48, height: 18), flipped: false) { _ in
                let logo = BrandLogos.menuBarImage(for: .chatgpt, isDarkMenuBar: isDark)
                logo.draw(in: NSRect(x: 0, y: 2.25, width: 13.5, height: 13.5))
                let s = NSAttributedString(string: "…", attributes: attrs)
                s.draw(at: NSPoint(x: 17, y: 2))
                return true
            }
            fallback.isTemplate = false
            return fallback
        }

        if snaps.isEmpty {
            let fallback = NSImage(size: NSSize(width: 24, height: 18), flipped: false) { _ in
                if let sym = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "AI Limits") {
                    sym.draw(in: NSRect(x: 4, y: 2, width: 15, height: 14))
                }
                return true
            }
            fallback.isTemplate = true
            return fallback
        }

        switch mode {
        case .limitAndTime:
            for snap in snaps {
                let pct = "\(displayPercent(for: snap.primaryWindow))%"
                if let reset = snap.primaryWindow.resetsAt, reset > now {
                    let cd = Self.formatShortCountdown(to: reset, from: now)
                    items.append(Item(provider: snap.provider, text: "\(pct) \(cd)"))
                } else {
                    items.append(Item(provider: snap.provider, text: "\(pct) ✓"))
                }
            }
        case .limitOnly:
            for snap in snaps {
                items.append(Item(provider: snap.provider, text: "\(displayPercent(for: snap.primaryWindow))%"))
            }
        case .soonestRefill:
            let upcoming = snaps
                .compactMap { snap -> (ProviderSnapshot, Date)? in
                    guard let r = snap.primaryWindow.resetsAt, r > now else { return nil }
                    return (snap, r)
                }
                .min(by: { $0.1 < $1.1 })
            if let (snap, reset) = upcoming {
                let pct = "\(displayPercent(for: snap.primaryWindow))%"
                let cd = Self.formatShortCountdown(to: reset, from: now)
                items.append(Item(provider: snap.provider, text: "\(pct) · \(cd)"))
            } else if let highest = snaps.max(by: { $0.primaryWindow.usedPercent < $1.primaryWindow.usedPercent }) {
                items.append(Item(provider: highest.provider, text: "\(displayPercent(for: highest.primaryWindow))% · Ready"))
            }
        }

        let iconSize: CGFloat = 14.0
        let iconGap: CGFloat = 4.0
        let sepText = "  "
        let sepSize = (sepText as NSString).size(withAttributes: sepAttrs)
        let height: CGFloat = 18

        var totalWidth: CGFloat = 2
        let textSizes = items.map { ($0.text as NSString).size(withAttributes: attrs) }
        for idx in items.indices {
            totalWidth += iconSize + iconGap + textSizes[idx].width
            if idx < items.count - 1 {
                totalWidth += sepSize.width + 2
            }
        }
        totalWidth += 2

        let img = NSImage(size: NSSize(width: ceil(totalWidth), height: height), flipped: false) { _ in
            NSGraphicsContext.current?.imageInterpolation = .high
            var x: CGFloat = 2
            for idx in items.indices {
                let item = items[idx]
                let logo = BrandLogos.menuBarImage(for: item.provider, isDarkMenuBar: isDark)
                let iconY = (height - iconSize) / 2.0
                logo.draw(in: NSRect(x: x, y: iconY, width: iconSize, height: iconSize))
                x += iconSize + iconGap

                let ts = textSizes[idx]
                let textY = (height - ts.height) / 2.0 - 0.5
                (item.text as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: attrs)
                x += ts.width

                if idx < items.count - 1 {
                    (sepText as NSString).draw(at: NSPoint(x: x + 1, y: textY), withAttributes: sepAttrs)
                    x += sepSize.width + 2
                }
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    static func formatShortCountdown(to target: Date, from now: Date) -> String {
        let seconds = Int(target.timeIntervalSince(now))
        if seconds <= 0 { return "✓" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        if days > 0 { return "\(days)d\(hours)h" }
        if hours > 0 { return "\(hours)h\(mins)m" }
        if mins > 0 { return "\(mins)m" }
        return "\(seconds)s"
    }

    func displayedTokens(_ totals: TokenTotals) -> Int {
        includeCacheInCount ? totals.totalTokens : totals.activeTokens
    }

    // MARK: - Launch at Login (LaunchAgent)

    var isLaunchAtLoginEnabled: Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let fm = FileManager.default
        if enabled {
            let exePath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0]
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [exePath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            try? fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try? data?.write(to: launchAgentURL)
        } else {
            try? fm.removeItem(at: launchAgentURL)
        }
        objectWillChange.send()
    }

    // MARK: - Formatters

    static func formatCompact(_ value: Int) -> String {
        let v = Double(value)
        if v >= 1_000_000_000 { return String(format: "%.1fB", v / 1_000_000_000) }
        if v >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
        if v >= 10_000 { return String(format: "%.0fk", v / 1_000) }
        if v >= 1_000 { return String(format: "%.1fk", v / 1_000) }
        return "\(value)"
    }

    static func formatCurrency(_ value: Double) -> String {
        if value >= 100 { return String(format: "$%.0f", value) }
        if value >= 10 { return String(format: "$%.1f", value) }
        if value >= 0.01 { return String(format: "$%.2f", value) }
        if value > 0 { return "<$0.01" }
        return "$0.00"
    }

    static func formatCountdown(to target: Date, from now: Date) -> String {
        let seconds = Int(target.timeIntervalSince(now))
        if seconds <= 0 { return "Refilled" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        let secs = seconds % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        if mins > 0 { return "\(mins)m \(String(format: "%02d", secs))s" }
        return "\(secs)s"
    }

    static func formatClockTime(_ date: Date) -> String {
        let f = DateFormatter()
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            f.dateFormat = "HH:mm"
        } else {
            f.dateFormat = "EEE HH:mm"
        }
        return f.string(from: date)
    }

    static func formatRelative(_ date: Date, from now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "\(s)s ago" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }
}
