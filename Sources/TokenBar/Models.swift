import Foundation
import SwiftUI

enum Provider: String, CaseIterable, Identifiable, Codable {
    case chatgpt
    case claude
    case antigravity

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        }
    }

    var shortCode: String {
        switch self {
        case .chatgpt: return "G"
        case .claude: return "C"
        case .antigravity: return "A"
        }
    }

    var subtitle: String {
        switch self {
        case .chatgpt: return "OpenAI · Codex logs"
        case .claude: return "Anthropic · Claude Code logs"
        case .antigravity: return "Google · Transcript logs"
        }
    }

    var sfSymbol: String {
        switch self {
        case .chatgpt: return "sparkles"
        case .claude: return "asterisk"
        case .antigravity: return "orbit"
        }
    }

    var accentColor: Color {
        switch self {
        case .chatgpt: return Color(red: 0.06, green: 0.64, blue: 0.50)     // #10A37F
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)      // #D97757
        case .antigravity: return Color(red: 0.31, green: 0.55, blue: 0.96) // #4F8CF5
        }
    }

    var defaultLogPath: String {
        switch self {
        case .chatgpt: return "~/.codex/sessions"
        case .claude: return "~/.claude/projects"
        case .antigravity: return "~/.gemini/antigravity/brain"
        }
    }
}

enum TimeRange: String, CaseIterable, Identifiable {
    case fiveHours = "5h"
    case today = "Today"
    case sevenDays = "7d"
    case all = "All"

    var id: String { rawValue }

    func cutoff(relativeTo now: Date = Date()) -> Date? {
        switch self {
        case .fiveHours:
            return now.addingTimeInterval(-5 * 3600)
        case .today:
            return Calendar.current.startOfDay(for: now)
        case .sevenDays:
            return Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: now))
        case .all:
            return nil
        }
    }
}

enum DashboardTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case history = "History"
    case settings = "Settings"

    var id: String { rawValue }
}

enum MenuBarMode: String, CaseIterable, Identifiable {
    case limitAndTime = "Limit & Time"
    case limitOnly = "Limit % Only"
    case soonestRefill = "Soonest Refill"

    var id: String { rawValue }
}

/// Pricing per 1M tokens in USD (estimated API-equivalent rates).
struct ModelPricing {
    let inputPerM: Double
    let cachedReadPerM: Double
    let cacheWritePerM: Double
    let outputPerM: Double

    static func estimate(provider: Provider, model: String?) -> ModelPricing {
        let m = (model ?? "").lowercased()
        switch provider {
        case .chatgpt:
            if m.contains("mini") || m.contains("nano") {
                return ModelPricing(inputPerM: 0.40, cachedReadPerM: 0.10, cacheWritePerM: 0.40, outputPerM: 1.60)
            } else if m.contains("codex") || m.contains("gpt-5") || m.contains("gpt-6") || m.contains("astra") {
                return ModelPricing(inputPerM: 2.50, cachedReadPerM: 0.25, cacheWritePerM: 2.50, outputPerM: 15.00)
            }
            return ModelPricing(inputPerM: 2.50, cachedReadPerM: 0.625, cacheWritePerM: 2.50, outputPerM: 10.00)

        case .claude:
            if m.contains("opus") {
                return ModelPricing(inputPerM: 15.00, cachedReadPerM: 1.50, cacheWritePerM: 18.75, outputPerM: 75.00)
            } else if m.contains("haiku") {
                return ModelPricing(inputPerM: 0.80, cachedReadPerM: 0.08, cacheWritePerM: 1.00, outputPerM: 4.00)
            }
            return ModelPricing(inputPerM: 3.00, cachedReadPerM: 0.30, cacheWritePerM: 3.75, outputPerM: 15.00)

        case .antigravity:
            if m.contains("lite") {
                return ModelPricing(inputPerM: 0.10, cachedReadPerM: 0.025, cacheWritePerM: 0.10, outputPerM: 0.40)
            } else if m.contains("hydrogen") || m.contains("flash") {
                return ModelPricing(inputPerM: 0.30, cachedReadPerM: 0.075, cacheWritePerM: 0.30, outputPerM: 2.50)
            } else if m.contains("neon") || m.contains("carbon") || m.contains("pro") {
                return ModelPricing(inputPerM: 2.00, cachedReadPerM: 0.20, cacheWritePerM: 2.00, outputPerM: 12.00)
            }
            return ModelPricing(inputPerM: 1.25, cachedReadPerM: 0.125, cacheWritePerM: 1.25, outputPerM: 10.00)
        }
    }
}

struct UsageEvent: Sendable {
    let provider: Provider
    let timestamp: Date
    let sessionID: String
    let model: String
    let uncachedInput: Int
    let cacheWrite: Int
    let cacheRead: Int
    let output: Int
    let reasoning: Int

    var totalTokens: Int {
        uncachedInput + cacheWrite + cacheRead + output
    }

    var activeTokens: Int {
        uncachedInput + cacheWrite + output
    }

    var estimatedCost: Double {
        let p = ModelPricing.estimate(provider: provider, model: model)
        return (Double(uncachedInput) * p.inputPerM
              + Double(cacheWrite) * p.cacheWritePerM
              + Double(cacheRead) * p.cachedReadPerM
              + Double(output) * p.outputPerM) / 1_000_000.0
    }
}

struct RateLimitWindow: Sendable {
    let usedPercent: Double      // 0...100
    let windowMinutes: Int
    let resetsAt: Date?
    let sourceLabel: String      // "Live" or "Est."
    let updatedAt: Date?

    var isExpired: Bool {
        guard let resetsAt else { return false }
        return resetsAt <= Date()
    }
}

struct CodexRateLimitSnapshot: Sendable {
    let primary: RateLimitWindow?
    let secondary: RateLimitWindow?
    let planType: String?
    let hasCredits: Bool
    let creditBalance: String?
    let updatedAt: Date
}

struct TokenTotals: Sendable {
    var uncachedInput: Int = 0
    var cacheWrite: Int = 0
    var cacheRead: Int = 0
    var output: Int = 0
    var reasoning: Int = 0
    var estimatedCost: Double = 0
    var eventCount: Int = 0
    var sessionCount: Int = 0

    var totalTokens: Int { uncachedInput + cacheWrite + cacheRead + output }
    var activeTokens: Int { uncachedInput + cacheWrite + output }
}

struct ModelBreakdown: Identifiable, Sendable {
    let provider: Provider
    let model: String
    let totalTokens: Int
    let activeTokens: Int
    let estimatedCost: Double
    let count: Int

    var id: String { "\(provider.rawValue):\(model)" }
}

struct DailyBucket: Identifiable, Sendable {
    let date: Date
    let dayLabel: String
    var byProvider: [Provider: Int]
    var costByProvider: [Provider: Double]

    var id: Date { date }
    var totalTokens: Int { byProvider.values.reduce(0, +) }
    var totalCost: Double { costByProvider.values.reduce(0, +) }
}

struct ProviderSnapshot: Identifiable, Sendable {
    let provider: Provider
    let totals: TokenTotals
    let fiveHourActiveTokens: Int
    let fiveHourTotalTokens: Int
    let sevenDayActiveTokens: Int
    let sevenDayTotalTokens: Int
    let primaryWindow: RateLimitWindow
    let secondaryWindow: RateLimitWindow
    let latestModel: String?
    let planLabel: String?
    let lastActivity: Date?
    let filesScanned: Int

    var id: String { provider.rawValue }
}

struct ParsedDataset: Sendable {
    let events: [UsageEvent]
    let codexLimits: CodexRateLimitSnapshot?
    let fileCounts: [Provider: Int]
    let scannedAt: Date
}
