import Foundation

/// Fast, low-memory, read-only local JSONL parser for Codex (ChatGPT), Claude Code, and Antigravity.
/// Streams files in 1 MB chunks, filters raw UTF-8 byte slices before allocating Strings or JSON,
/// and supports incremental byte-offset tailing for growing session logs.
/// Never reads credentials, auth.json, cookies, or network endpoints.
actor LogParser {
    private struct CachedFileResult {
        var modDate: Date
        var size: UInt64
        var byteOffset: UInt64
        var events: [UsageEvent]
        var codexLimit: CodexRateLimitSnapshot?
        // Per-file incremental state
        var codexModel: String = "codex"
        var codexPrevTotal: Int?
        var dedupMap: [String: UsageEvent] = [:]
    }

    private var cache: [String: CachedFileResult] = [:]

    private let fm = FileManager.default
    private let home: String = NSHomeDirectory()

    private let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private let isoStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    // Raw UTF-8 needle bytes for zero-allocation line pre-filtering
    private let needleTokenCount = Array("\"token_count\"".utf8)
    private let needleTurnContext = Array("\"turn_context\"".utf8)
    private let needleAssistant = Array("\"assistant\"".utf8)
    private let needleUsage = Array("\"usage\"".utf8)
    private let needleInputTokens = Array("\"input_tokens\"".utf8)
    private let needleOutputTokens = Array("\"output_tokens\"".utf8)

    func scanAll() -> ParsedDataset {
        var allEvents: [UsageEvent] = []
        var latestCodexLimit: CodexRateLimitSnapshot?
        var fileCounts: [Provider: Int] = [.chatgpt: 0, .claude: 0, .antigravity: 0]
        var seenPaths = Set<String>()

        // 1. ChatGPT / Codex sessions
        let codexRoots = [
            home + "/.codex/sessions",
            home + "/.codex/archived_sessions"
        ]
        var codexFiles: [String] = []
        for root in codexRoots {
            codexFiles.append(contentsOf: findJSONLFiles(under: root))
        }
        fileCounts[.chatgpt] = codexFiles.count
        for path in codexFiles {
            seenPaths.insert(path)
            let result = parseCached(path: path, provider: .chatgpt)
            allEvents.append(contentsOf: result.events)
            if let rl = result.codexLimit {
                if latestCodexLimit == nil || rl.updatedAt > latestCodexLimit!.updatedAt {
                    latestCodexLimit = rl
                }
            }
        }

        // 2. Claude Code projects
        let claudeFiles = findJSONLFiles(under: home + "/.claude/projects")
        fileCounts[.claude] = claudeFiles.count
        for path in claudeFiles {
            seenPaths.insert(path)
            let result = parseCached(path: path, provider: .claude)
            allEvents.append(contentsOf: result.events)
        }

        // 3. Antigravity conversation transcripts
        let antigravityFiles = findAntigravityTranscripts()
        fileCounts[.antigravity] = antigravityFiles.count
        for path in antigravityFiles {
            seenPaths.insert(path)
            let result = parseCached(path: path, provider: .antigravity)
            allEvents.append(contentsOf: result.events)
        }

        if cache.count > seenPaths.count {
            cache = cache.filter { seenPaths.contains($0.key) }
        }

        return ParsedDataset(
            events: allEvents,
            codexLimits: latestCodexLimit,
            fileCounts: fileCounts,
            scannedAt: Date()
        )
    }

    private func findJSONLFiles(under root: String) -> [String] {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        var results: [String] = []
        let rootURL = URL(fileURLWithPath: root)
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        for case let url as URL in enumerator {
            if url.pathExtension == "jsonl" {
                results.append(url.path)
            }
        }
        return results
    }

    private func findAntigravityTranscripts() -> [String] {
        let brainRoot = home + "/.gemini/antigravity/brain"
        guard let entries = try? fm.contentsOfDirectory(atPath: brainRoot) else {
            return []
        }
        var results: [String] = []
        for entry in entries {
            let path = "\(brainRoot)/\(entry)/.system_generated/logs/transcript.jsonl"
            if fm.fileExists(atPath: path) {
                results.append(path)
            }
        }
        return results
    }

    private func parseCached(path: String, provider: Provider) -> CachedFileResult {
        let attrs = try? fm.attributesOfItem(atPath: path)
        let modDate = (attrs?[.modificationDate] as? Date) ?? Date.distantPast
        let size = (attrs?[.size] as? UInt64) ?? 0

        if let hit = cache[path], hit.modDate == modDate && hit.size == size {
            return hit
        }

        // Reuse existing incremental state if the file only grew (append-only JSONL)
        var state: CachedFileResult
        if let existing = cache[path], size > existing.size {
            state = existing
        } else {
            state = CachedFileResult(
                modDate: modDate,
                size: size,
                byteOffset: 0,
                events: [],
                codexLimit: nil
            )
        }

        let startOffset = state.byteOffset
        let newOffset = streamLines(path: path, from: startOffset) { lineData in
            autoreleasepool {
                switch provider {
                case .chatgpt:
                    self.processCodexLine(lineData, path: path, modDate: modDate, state: &state)
                case .claude:
                    self.processClaudeLine(lineData, path: path, state: &state)
                case .antigravity:
                    self.processAntigravityLine(lineData, path: path, state: &state)
                }
            }
        }

        if provider == .claude || provider == .antigravity {
            state.events = Array(state.dedupMap.values)
        }

        state.modDate = modDate
        state.size = size
        state.byteOffset = newOffset
        cache[path] = state
        return state
    }

    /// Streams newline-delimited JSON lines from `offset` using fixed 1 MB read chunks.
    /// Skips oversized non-usage lines (e.g. embedded base64 images) without inflating memory.
    private func streamLines(path: String, from startOffset: UInt64, handler: (Data) -> Void) -> UInt64 {
        guard let fh = FileHandle(forReadingAtPath: path) else { return startOffset }
        defer { try? fh.close() }

        if startOffset > 0 {
            do { try fh.seek(toOffset: startOffset) } catch { return startOffset }
        }

        let chunkSize = 1024 * 1024 // 1 MB
        let maxBufferedLine = 512 * 1024 // Discard huge payload lines (>512 KB, e.g. base64 blobs)
        var pending = Data()
        var skippingOversized = false
        var consumed: UInt64 = startOffset

        while true {
            let chunk: Data? = autoreleasepool {
                guard let data = try? fh.read(upToCount: chunkSize), !data.isEmpty else {
                    return nil
                }
                return data
            }
            guard let chunk else { break }

            autoreleasepool {
                let newline = UInt8(ascii: "\n")
                var cursor = chunk.startIndex

                while cursor < chunk.endIndex {
                    if let nl = chunk[cursor...].firstIndex(of: newline) {
                        if !skippingOversized {
                            if pending.isEmpty {
                                let lineSlice = chunk[cursor..<nl]
                                if !lineSlice.isEmpty && lineSlice.count <= maxBufferedLine {
                                    handler(Data(lineSlice))
                                }
                            } else {
                                let segmentLen = chunk.distance(from: cursor, to: nl)
                                if pending.count + segmentLen <= maxBufferedLine {
                                    pending.append(contentsOf: chunk[cursor..<nl])
                                    handler(pending)
                                }
                                pending.removeAll(keepingCapacity: true)
                            }
                        } else {
                            skippingOversized = false
                        }
                        consumed += UInt64(chunk.distance(from: cursor, to: nl) + 1)
                        cursor = chunk.index(after: nl)
                    } else {
                        if !skippingOversized {
                            let restLen = chunk.distance(from: cursor, to: chunk.endIndex)
                            if pending.count + restLen <= maxBufferedLine {
                                pending.append(contentsOf: chunk[cursor..<chunk.endIndex])
                            } else {
                                pending.removeAll(keepingCapacity: false)
                                skippingOversized = true
                            }
                        }
                        break
                    }
                }
            }
        }

        return consumed
    }

    /// Fast raw-byte substring check (zero String allocation).
    private func containsNeedle(_ data: Data, _ needle: [UInt8]) -> Bool {
        let nCount = needle.count
        guard nCount > 0, data.count >= nCount else { return false }
        return data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            let dCount = rawBuf.count
            let first = needle[0]
            let limit = dCount - nCount
            var i = 0
            while i <= limit {
                if base[i] == first {
                    var matched = true
                    var j = 1
                    while j < nCount {
                        if base[i + j] != needle[j] {
                            matched = false
                            break
                        }
                        j += 1
                    }
                    if matched { return true }
                }
                i += 1
            }
            return false
        }
    }

    // MARK: - Codex / ChatGPT

    private func processCodexLine(_ lineData: Data, path: String, modDate: Date, state: inout CachedFileResult) {
        let isTC = containsNeedle(lineData, needleTokenCount)
        let isCtx = !isTC && containsNeedle(lineData, needleTurnContext)
        guard isTC || isCtx else { return }

        guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }

        if type == "turn_context",
           let payload = obj["payload"] as? [String: Any],
           let model = payload["model"] as? String, !model.isEmpty {
            state.codexModel = model
            return
        }

        guard type == "event_msg",
              let payload = obj["payload"] as? [String: Any],
              (payload["type"] as? String) == "token_count" else {
            return
        }

        let timestamp = parseDate(obj["timestamp"] as? String) ?? modDate

        if let rl = payload["rate_limits"] as? [String: Any] {
            let primary = parseCodexWindow(rl["primary"] as? [String: Any], updatedAt: timestamp)
            let secondary = parseCodexWindow(rl["secondary"] as? [String: Any], updatedAt: timestamp)
            let planType = rl["plan_type"] as? String
            let credits = rl["credits"] as? [String: Any]
            let hasCredits = (credits?["has_credits"] as? Bool) ?? false
            let balance = credits?["balance"] as? String

            if primary != nil || secondary != nil {
                if state.codexLimit == nil || timestamp >= state.codexLimit!.updatedAt {
                    state.codexLimit = CodexRateLimitSnapshot(
                        primary: primary,
                        secondary: secondary,
                        planType: planType,
                        hasCredits: hasCredits,
                        creditBalance: balance,
                        updatedAt: timestamp
                    )
                }
            }
        }

        guard let info = payload["info"] as? [String: Any],
              let totalObj = info["total_token_usage"] as? [String: Any] else {
            return
        }
        let cumulativeTotal = intVal(totalObj["total_tokens"])
        if state.codexPrevTotal == cumulativeTotal {
            return
        }
        state.codexPrevTotal = cumulativeTotal

        let usage = (info["last_token_usage"] as? [String: Any]) ?? totalObj
        let rawInput = intVal(usage["input_tokens"])
        let cached = intVal(usage["cached_input_tokens"])
        let cacheWrite = intVal(usage["cache_write_input_tokens"])
        let output = intVal(usage["output_tokens"])
        let reasoning = intVal(usage["reasoning_output_tokens"])
        let uncachedInput = max(0, rawInput - cached)

        if uncachedInput + cached + cacheWrite + output > 0 {
            let sessionID = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            state.events.append(UsageEvent(
                provider: .chatgpt,
                timestamp: timestamp,
                sessionID: sessionID,
                model: state.codexModel,
                uncachedInput: uncachedInput,
                cacheWrite: cacheWrite,
                cacheRead: cached,
                output: output,
                reasoning: reasoning
            ))
        }
    }

    private func parseCodexWindow(_ dict: [String: Any]?, updatedAt: Date) -> RateLimitWindow? {
        guard let dict else { return nil }
        let used = doubleVal(dict["used_percent"])
        let minutes = intVal(dict["window_minutes"])
        var resetsAt: Date?
        if let epoch = dict["resets_at"] as? NSNumber {
            resetsAt = Date(timeIntervalSince1970: epoch.doubleValue)
        }
        return RateLimitWindow(
            usedPercent: min(100, max(0, used)),
            windowMinutes: minutes > 0 ? minutes : 300,
            resetsAt: resetsAt,
            sourceLabel: "Live",
            updatedAt: updatedAt
        )
    }

    // MARK: - Claude Code

    private func processClaudeLine(_ lineData: Data, path: String, state: inout CachedFileResult) {
        guard containsNeedle(lineData, needleAssistant),
              containsNeedle(lineData, needleUsage),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              (obj["type"] as? String) == "assistant",
              let msg = obj["message"] as? [String: Any],
              let usage = msg["usage"] as? [String: Any] else {
            return
        }

        let msgID = (msg["id"] as? String) ?? (obj["requestId"] as? String) ?? UUID().uuidString
        let model = (msg["model"] as? String) ?? "claude"
        let timestamp = parseDate(obj["timestamp"] as? String) ?? Date()

        let input = intVal(usage["input_tokens"])
        let cacheWrite = intVal(usage["cache_creation_input_tokens"])
        let cacheRead = intVal(usage["cache_read_input_tokens"])
        let output = intVal(usage["output_tokens"])
        let total = input + cacheWrite + cacheRead + output
        guard total > 0 else { return }

        if let prev = state.dedupMap[msgID], prev.totalTokens > total {
            return
        }

        let sessionID = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        state.dedupMap[msgID] = UsageEvent(
            provider: .claude,
            timestamp: timestamp,
            sessionID: sessionID,
            model: model,
            uncachedInput: input,
            cacheWrite: cacheWrite,
            cacheRead: cacheRead,
            output: output,
            reasoning: 0
        )
    }

    // MARK: - Antigravity

    private func processAntigravityLine(_ lineData: Data, path: String, state: inout CachedFileResult) {
        guard containsNeedle(lineData, needleInputTokens) || containsNeedle(lineData, needleOutputTokens),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
            return
        }

        let input = intVal(obj["input_tokens"])
        let cacheRead = intVal(obj["cache_read_tokens"])
        let output = intVal(obj["output_tokens"])
        let total = input + cacheRead + output
        guard total > 0 else { return }

        let convID = URL(fileURLWithPath: path)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .lastPathComponent

        let stepIndex = intVal(obj["step_index"])
        let key = "\(convID):\(stepIndex)"
        let model = (obj["model"] as? String) ?? "gemini"
        let timestamp = parseDate(obj["created_at"] as? String) ?? Date()

        if let prev = state.dedupMap[key], prev.totalTokens > total {
            return
        }

        state.dedupMap[key] = UsageEvent(
            provider: .antigravity,
            timestamp: timestamp,
            sessionID: convID,
            model: model,
            uncachedInput: input,
            cacheWrite: 0,
            cacheRead: cacheRead,
            output: output,
            reasoning: 0
        )
    }

    // MARK: - Helpers

    private func parseDate(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        if let d = isoFractional.date(from: string) { return d }
        return isoStandard.date(from: string)
    }

    private func intVal(_ any: Any?) -> Int {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String, let v = Int(s) { return v }
        return 0
    }

    private func doubleVal(_ any: Any?) -> Double {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String, let v = Double(s) { return v }
        return 0
    }
}
