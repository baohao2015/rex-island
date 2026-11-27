import Foundation

/// One rate-limit window of a plan, e.g. Claude's 5-hour window at 62%.
struct LimitWindow: Equatable, Identifiable {
    enum Span: String { case fiveHour, weekly }

    var span: Span
    var usedPercent: Double
    var resetsAt: Date?

    var id: String { span.rawValue }
    var length: TimeInterval { span == .fiveHour ? 5 * 3600 : 7 * 86400 }

    /// After its reset time a window starts over: nothing used yet, next reset unknown until new data.
    func current(now: Date = Date()) -> LimitWindow {
        guard let resetsAt, resetsAt <= now else { return self }
        return LimitWindow(span: span, usedPercent: 0, resetsAt: nil)
    }

    /// How far usage runs ahead of time: +0.12 means 12 points more used than the window has elapsed.
    func pace(now: Date = Date()) -> Double? {
        guard let resetsAt else { return nil }
        let elapsed = 1 - resetsAt.timeIntervalSince(now) / length
        guard elapsed > 0.02, elapsed <= 1 else { return nil }
        return usedPercent / 100 - elapsed
    }
}

struct TokenTotals: Equatable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0

    var total: Int { input + output + cacheRead + cacheWrite }

    static func + (lhs: TokenTotals, rhs: TokenTotals) -> TokenTotals {
        TokenTotals(input: lhs.input + rhs.input, output: lhs.output + rhs.output,
                    cacheRead: lhs.cacheRead + rhs.cacheRead, cacheWrite: lhs.cacheWrite + rhs.cacheWrite)
    }

    static func - (lhs: TokenTotals, rhs: TokenTotals) -> TokenTotals {
        TokenTotals(input: lhs.input - rhs.input, output: lhs.output - rhs.output,
                    cacheRead: lhs.cacheRead - rhs.cacheRead, cacheWrite: lhs.cacheWrite - rhs.cacheWrite)
    }

    var isNegative: Bool { input < 0 || output < 0 || cacheRead < 0 || cacheWrite < 0 }
}

/// One quota pool for a multi-model provider like Antigravity (e.g. Gemini vs 3P Claude/GPT).
struct QuotaPool: Equatable, Identifiable {
    var id: String
    var label: String
    var windows: [LimitWindow]
    var today: TokenTotals?

    var isThirdParty: Bool { id != "gemini" && !id.hasPrefix("gemini-") }

    func window(_ span: LimitWindow.Span) -> LimitWindow? { windows.first { $0.span == span } }
}

struct ProviderUsage: Equatable {
    var provider: AgentKind
    var plan: String?
    /// Windows past their reset time read as fresh (0%).
    var windows: [LimitWindow]
    var today: TokenTotals
    /// Separate quota pools when one provider serves multiple model families (e.g. Antigravity Gemini + 3P).
    var pools: [QuotaPool] = []
    /// Optional overage credits balance (e.g. Antigravity Google AI credits).
    var aiCredits: Double? = nil

    func window(_ span: LimitWindow.Span) -> LimitWindow? { windows.first { $0.span == span } }

    /// Every limit window across all pools (or top-level `windows` for single-pool providers).
    var labeledWindows: [(group: String?, window: LimitWindow)] {
        if !pools.isEmpty {
            return pools.flatMap { pool in pool.windows.map { (pool.label, $0) } }
        }
        return windows.map { (nil, $0) }
    }
}

/// What the status line wrapper recorded for one Claude Code session.
struct ClaudeSessionStatus: Equatable {
    var sessionID: String
    var block: String?
    var at: Date
    var model: String?
    var contextPercent: Double?
    var costUSD: Double?
    var limits: [LimitWindow]

    static func parse(_ data: Data) -> ClaudeSessionStatus? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["session_id"] as? String,
              let at = (object["at"] as? NSNumber)?.doubleValue else { return nil }
        return ClaudeSessionStatus(
            sessionID: id,
            block: object["block"] as? String,
            at: Date(timeIntervalSince1970: at),
            model: object["model"] as? String,
            contextPercent: (object["context_used_percentage"] as? NSNumber)?.doubleValue,
            costUSD: (object["cost_usd"] as? NSNumber)?.doubleValue,
            limits: claudeLimits(object["rate_limits"] as? [String: Any] ?? [:])
        )
    }

    /// `rate_limits` from Claude Code's status line input: `used_percentage`, `resets_at` in epoch seconds.
    static func claudeLimits(_ limits: [String: Any]) -> [LimitWindow] {
        [("five_hour", LimitWindow.Span.fiveHour), ("seven_day", .weekly)].compactMap { key, span in
            guard let entry = limits[key] as? [String: Any],
                  let used = (entry["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
            let resets = (entry["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return LimitWindow(span: span, usedPercent: used, resetsAt: resets)
        }
    }

    /// Reads every session file, deleting ones older than two days.
    static func loadAll(in directory: URL, now: Date = Date()) -> [ClaudeSessionStatus] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        return files.compactMap { url in
            guard url.pathExtension == "json" else { return nil }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > 2 * 86400 {
                try? fm.removeItem(at: url)
                return nil
            }
            return (try? Data(contentsOf: url)).flatMap(parse)
        }
    }

    /// Plan limits are account-wide, so each window takes the newest report that has it: Claude Code
    /// leaves a window out of some reports (e.g. a session that hasn't sent a request in the current
    /// 5-hour window). Windows that reset since read as fresh.
    static func currentLimits(_ sessions: [ClaudeSessionStatus], now: Date = Date()) -> [LimitWindow] {
        var newest: [LimitWindow.Span: (at: Date, window: LimitWindow)] = [:]
        for session in sessions {
            for window in session.limits where newest[window.span].map({ $0.at < session.at }) ?? true {
                newest[window.span] = (session.at, window)
            }
        }
        return [LimitWindow.Span.fiveHour, .weekly].compactMap { newest[$0]?.window.current(now: now) }
    }
}

/// The Claude plan, from the account Claude Code caches in `~/.claude.json` (not the login itself).
enum ClaudeAccount {
    /// "Pro", "Max 5x", "Max 20x", "Team", "Enterprise"…; nil when unknown.
    static func plan(fromConfig data: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let account = object["oauthAccount"] as? [String: Any],
              let type = RexParse.nonEmpty(account["organizationType"] as? String) else { return nil }
        let name = type.hasPrefix("claude_") ? String(type.dropFirst("claude_".count)) : type
        guard !name.isEmpty else { return nil }
        let tier = (account["organizationRateLimitTier"] as? String ?? "") + " " + (account["userRateLimitTier"] as? String ?? "")
        if name == "max", let multiple = ["20x", "5x"].first(where: { tier.contains("max_\($0)") }) {
            return "Max \(multiple)"
        }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

/// What the status line wrapper recorded for one Antigravity CLI session.
struct AgySessionStatus: Equatable {
    var sessionID: String
    var block: String?
    var at: Date
    var modelID: String?
    var model: String?
    var contextPercent: Double?
    var costUSD: Double?
    var planTier: String?
    var conversationTitle: String?
    var agentState: String?
    var aiCredits: Double?
    var pools: [QuotaPool]

    var modelFamily: ModelFamily { ModelFamily.classify(modelID ?? model) }
    var displayModel: String? { ModelFamily.shortLabel(model ?? modelID) }

    static func parse(_ data: Data) -> AgySessionStatus? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["session_id"] as? String,
              let atSeconds = (object["at"] as? NSNumber)?.doubleValue else { return nil }
        let at = Date(timeIntervalSince1970: atSeconds)
        return AgySessionStatus(
            sessionID: id,
            block: object["block"] as? String,
            at: at,
            modelID: RexParse.nonEmpty(object["model_id"] as? String),
            model: RexParse.nonEmpty(object["model"] as? String),
            contextPercent: (object["context_used_percentage"] as? NSNumber)?.doubleValue,
            costUSD: (object["cost_usd"] as? NSNumber)?.doubleValue,
            planTier: RexParse.nonEmpty(object["plan_tier"] as? String),
            conversationTitle: RexParse.nonEmpty(object["conversation_title"] as? String),
            agentState: RexParse.nonEmpty(object["agent_state"] as? String),
            aiCredits: parseCredits(object["ai_credits"]),
            pools: agyPools(object["quota"], at: at)
        )
    }

    static func parseCredits(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber { return number.doubleValue }
        if let dict = raw as? [String: Any] {
            for key in ["remaining", "balance", "available", "count"] {
                if let number = dict[key] as? NSNumber { return number.doubleValue }
            }
        }
        return nil
    }

    /// Parses Antigravity's `quota` object (e.g. `gemini-5h`, `gemini-weekly`, `3p-5h`, `3p-weekly`)
    /// into sorted `QuotaPool`s so Gemini and non-Gemini (Claude/GPT/3P) limits stay distinct.
    static func agyPools(_ raw: Any?, at: Date) -> [QuotaPool] {
        var entries: [(name: String, bucket: [String: Any])] = []
        if let dict = raw as? [String: Any] {
            for (k, v) in dict {
                if let bucket = v as? [String: Any] { entries.append((k, bucket)) }
            }
        } else if let list = raw as? [[String: Any]] {
            for item in list {
                let name = (item["id"] as? String) ?? (item["name"] as? String) ?? (item["bucket"] as? String) ?? (item["label"] as? String) ?? "quota"
                entries.append((name, item))
            }
        }

        var grouped: [String: (label: String, windows: [LimitWindow.Span: LimitWindow])] = [:]
        for (name, bucket) in entries {
            if bucket["disabled"] as? Bool == true { continue }
            guard let used = usedPercent(from: bucket) else { continue }
            let resetsAt = resetDate(from: bucket, at: at)
            let resetSeconds = resetInSeconds(from: bucket)
            let (poolID, poolLabel, span) = classifyBucket(name, resetInSeconds: resetSeconds)
            let window = LimitWindow(span: span, usedPercent: used, resetsAt: resetsAt)
            var existing = grouped[poolID] ?? (label: poolLabel, windows: [:])
            existing.windows[span] = window
            grouped[poolID] = existing
        }

        return grouped.map { id, value in
            let ordered = [LimitWindow.Span.fiveHour, .weekly].compactMap { value.windows[$0] }
            return QuotaPool(id: id, label: value.label, windows: ordered)
        }
        .sorted { poolSortKey($0.id) < poolSortKey($1.id) }
    }

    static func usedPercent(from bucket: [String: Any]) -> Double? {
        for key in ["remaining_fraction", "remainingFraction"] {
            if let v = (bucket[key] as? NSNumber)?.doubleValue {
                return min(100, max(0, (1.0 - v) * 100.0))
            }
        }
        for key in ["remaining_percentage", "remainingPercentage", "remaining_pct", "remainingPct"] {
            if let v = (bucket[key] as? NSNumber)?.doubleValue {
                return min(100, max(0, 100.0 - v))
            }
        }
        for key in ["used_percentage", "usedPercentage", "used_pct", "usedPct"] {
            if let v = (bucket[key] as? NSNumber)?.doubleValue {
                return min(100, max(0, v))
            }
        }
        for key in ["used_fraction", "usedFraction"] {
            if let v = (bucket[key] as? NSNumber)?.doubleValue {
                return min(100, max(0, v * 100.0))
            }
        }
        return nil
    }

    private static func resetInSeconds(from bucket: [String: Any]) -> Double? {
        for key in ["reset_in_seconds", "resetInSeconds", "resets_in_seconds", "ttl_seconds"] {
            if let v = (bucket[key] as? NSNumber)?.doubleValue { return v }
        }
        return nil
    }

    private static func resetDate(from bucket: [String: Any], at: Date) -> Date? {
        for key in ["reset_time", "resetTime", "resets_at", "resetsAt"] {
            if let text = bucket[key] as? String, let date = RexParse.date(text) {
                return date.timeIntervalSince1970 > 0 ? date : nil
            }
            if let epoch = (bucket[key] as? NSNumber)?.doubleValue {
                return epoch > 0 ? Date(timeIntervalSince1970: epoch) : nil
            }
        }
        if let seconds = resetInSeconds(from: bucket), seconds > 0 {
            return at.addingTimeInterval(seconds)
        }
        return nil
    }

    static func classifyBucket(_ rawName: String, resetInSeconds: Double?) -> (id: String, label: String, span: LimitWindow.Span) {
        let low = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "-")
        let span: LimitWindow.Span
        if low.contains("5h") || low.contains("hour") || low.contains("short") {
            span = .fiveHour
        } else if low.contains("week") || low.contains("7d") {
            span = .weekly
        } else if let resetInSeconds, resetInSeconds <= 6 * 3600 {
            span = .fiveHour
        } else {
            span = .weekly
        }

        // Strip trailing window tokens to isolate the model pool prefix.
        let tokens = low.split(separator: "-").map(String.init).filter {
            !["5h", "hour", "hours", "short", "weekly", "week", "7d", "limit", "quota"].contains($0)
        }
        let base = tokens.joined(separator: "-")
        switch base {
        case "", "gemini", "g":
            return ("gemini", "Gemini", span)
        case "gemini-pro":
            return ("gemini-pro", "Gemini Pro", span)
        case "gemini-flash":
            return ("gemini-flash", "Gemini Flash", span)
        case "3p", "third-party", "thirdparty", "partner", "external":
            return ("3p", "3P", span)
        case "claude", "anthropic":
            return ("claude", "Claude", span)
        case "gpt", "openai":
            return ("gpt", "GPT", span)
        default:
            if base.hasPrefix("gemini-") {
                let suffix = base.dropFirst("gemini-".count).split(separator: "-").map { $0.capitalized }.joined(separator: " ")
                return (base, "Gemini \(suffix)", span)
            }
            if base.contains("3p") || base.contains("third-party") || base.contains("partner") {
                return ("3p", "3P", span)
            }
            let pretty = base.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
            return (base, pretty.isEmpty ? "Quota" : pretty, span)
        }
    }

    static func poolSortKey(_ id: String) -> (Int, String) {
        if id == "gemini" { return (0, id) }
        if id.hasPrefix("gemini-") { return (1, id) }
        if id == "3p" { return (2, id) }
        if id == "claude" { return (3, id) }
        if id == "gpt" { return (4, id) }
        return (5, id)
    }

    /// Reads every session file, deleting ones older than two days.
    static func loadAll(in directory: URL, now: Date = Date()) -> [AgySessionStatus] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        return files.compactMap { url in
            guard url.pathExtension == "json" else { return nil }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > 2 * 86400 {
                try? fm.removeItem(at: url)
                return nil
            }
            return (try? Data(contentsOf: url)).flatMap(parse)
        }
    }

    /// Merges quota pools across sessions: newest report for each (pool, span) wins.
    static func currentPools(_ sessions: [AgySessionStatus], now: Date = Date()) -> [QuotaPool] {
        var labels: [String: String] = [:]
        var newest: [String: [LimitWindow.Span: (at: Date, window: LimitWindow)]] = [:]
        for session in sessions {
            for pool in session.pools {
                labels[pool.id] = pool.label
                var spans = newest[pool.id] ?? [:]
                for window in pool.windows where spans[window.span].map({ $0.at < session.at }) ?? true {
                    spans[window.span] = (session.at, window)
                }
                newest[pool.id] = spans
            }
        }
        return newest.keys.sorted { poolSortKey($0) < poolSortKey($1) }.compactMap { id in
            let spans = newest[id] ?? [:]
            let windows = [LimitWindow.Span.fiveHour, .weekly].compactMap { spans[$0]?.window.current(now: now) }
            guard !windows.isEmpty else { return nil }
            return QuotaPool(id: id, label: labels[id] ?? id, windows: windows)
        }
    }

    /// Shortens verbose Antigravity tier names for the compact footer badge, e.g. "Google AI Pro" → "Pro".
    static func shortPlan(_ raw: String?) -> String? {
        guard var text = RexParse.nonEmpty(raw) else { return nil }
        for prefix in ["Google AI ", "Google One AI ", "Google One ", "Antigravity ", "Gemini "] {
            if text.lowercased().hasPrefix(prefix.lowercased()) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        if let range = text.range(of: #"\s*(\(trial\)|trial)$"#, options: [.regularExpression, .caseInsensitive]) {
            let trimmed = text.replacingCharacters(in: range, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { text = trimmed }
        }
        switch text.lowercased() {
        case "pro": return "Pro"
        case "ultra": return "Ultra"
        case "plus": return "Plus"
        case "free": return "Free"
        case "team": return "Team"
        case "business": return "Biz"
        case "enterprise": return "Ent"
        default: return RexParse.nonEmpty(text)
        }
    }

    static func currentPlan(_ sessions: [AgySessionStatus]) -> String? {
        sessions.filter { $0.planTier != nil }.max { $0.at < $1.at }.flatMap { shortPlan($0.planTier) }
    }

    static func currentCredits(_ sessions: [AgySessionStatus]) -> Double? {
        sessions.filter { $0.aiCredits != nil }.max { $0.at < $1.at }?.aiCredits
    }
}

/// Today's token use from local transcripts, plus Codex's latest plan limits. Reads files incrementally:
/// transcripts only grow, so each scan reads just the bytes appended since the last one.
/// Not thread-safe: the app confines it to one serial queue, hence `@unchecked Sendable`.
final class UsageScanner: @unchecked Sendable {
    private struct FileState {
        var offset: UInt64 = 0
        /// Codex reports running totals; today's use is the sum of the increases.
        var codexTotal = TokenTotals()
    }

    private(set) var claudeToday = TokenTotals()
    private(set) var codexToday = TokenTotals()
    private(set) var agyToday = TokenTotals()
    private(set) var agyGeminiToday = TokenTotals()
    private(set) var agyThirdPartyToday = TokenTotals()
    private(set) var agyByFamily: [ModelFamily: TokenTotals] = [:]
    private(set) var codexLimits: [LimitWindow] = []
    private(set) var codexPlan: String?
    private var codexLimitsAt = Date.distantPast
    private var files: [String: FileState] = [:]
    private var claudeSeen = Set<String>()
    private var agySeen = Set<String>()
    private var day: Date?
    private let claudeRoot: URL
    private let codexRoot: URL
    private let agyRoot: URL?

    init(claudeRoot: URL, codexRoot: URL, agyRoot: URL? = nil) {
        self.claudeRoot = claudeRoot
        self.codexRoot = codexRoot
        self.agyRoot = agyRoot
    }

    func scan(now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        if day != today {
            day = today
            files = [:]
            claudeSeen = []
            agySeen = []
            claudeToday = TokenTotals()
            codexToday = TokenTotals()
            agyToday = TokenTotals()
            agyGeminiToday = TokenTotals()
            agyThirdPartyToday = TokenTotals()
            agyByFamily = [:]
        }
        for url in Self.jsonl(under: claudeRoot, modifiedSince: today) {
            read(url) { line, _ in self.claudeLine(line, since: today) }
        }
        for url in Self.jsonl(under: codexRoot, modifiedSince: today) {
            read(url) { line, state in self.codexLine(line, since: today, state: &state) }
        }
        if let agyRoot {
            for url in Self.agyTranscripts(under: agyRoot, modifiedSince: today) {
                let path = url.path
                read(url) { line, _ in self.agyLine(line, path: path, since: today) }
            }
        }
        codexLimits = codexLimits.map { $0.current(now: now) }
    }

    // MARK: Antigravity: `PLANNER_RESPONSE` lines carry `model` and token counts.

    private func agyLine(_ line: Substring, path: String, since day: Date) {
        guard line.contains("\"PLANNER_RESPONSE\""),
              let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              object["type"] as? String == "PLANNER_RESPONSE",
              let date = RexParse.date(object["created_at"] as? String), date >= day else { return }
        func int(_ name: String) -> Int { (object[name] as? NSNumber)?.intValue ?? 0 }
        let input = int("input_tokens")
        let output = int("output_tokens")
        let cacheRead = int("cache_read_tokens")
        let cacheWrite = max(int("cache_write_tokens"), int("cache_creation_input_tokens"))
        let totals = TokenTotals(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
        guard totals.total > 0 else { return }
        let stepKey: String
        if let step = (object["step_index"] as? NSNumber)?.intValue {
            stepKey = "\(path)|\(step)"
        } else {
            stepKey = "\(path)|\(object["created_at"] as? String ?? "")|\(input)|\(output)"
        }
        guard agySeen.insert(stepKey).inserted else { return }
        let family = ModelFamily.classify(object["model"] as? String)
        agyToday = agyToday + totals
        if family.isGemini {
            agyGeminiToday = agyGeminiToday + totals
        } else {
            agyThirdPartyToday = agyThirdPartyToday + totals
        }
        agyByFamily[family] = (agyByFamily[family] ?? TokenTotals()) + totals
    }

    /// Reads the tail of an Antigravity `transcript.jsonl` to find the latest assistant reply text.
    static func lastAgyAssistantMessage(at path: String, maxTailBytes: UInt64 = 128 * 1024) -> String? {
        let url = URL(fileURLWithPath: path)
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()) ?? 0
        guard size > 0 else { return nil }
        let start = size > maxTailBytes ? size - maxTailBytes : 0
        try? file.seek(toOffset: start)
        guard let data = try? file.readToEnd() else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            guard line.contains("\"PLANNER_RESPONSE\""),
                  let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  object["type"] as? String == "PLANNER_RESPONSE",
                  let content = RexParse.nonEmpty(object["content"] as? String) else { continue }
            return content
        }
        return nil
    }

    /// Antigravity stores transcripts at `<brain>/<conversationId>/.system_generated/logs/transcript.jsonl`.
    /// `.system_generated` is a hidden directory, so we probe it directly instead of walking with `.skipsHiddenFiles`,
    /// which also avoids double-counting `transcript_full.jsonl`.
    static func agyTranscripts(under root: URL, modifiedSince date: Date) -> [URL] {
        let fm = FileManager.default
        guard let conversations = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        var result: [URL] = []
        for dir in conversations {
            let file = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= date else { continue }
            result.append(file)
        }
        return result
    }

    // MARK: Claude: assistant lines carry `message.usage`; one API response can span several lines.

    private func claudeLine(_ line: Substring, since day: Date) {
        guard line.contains("\"usage\""),
              let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              object["type"] as? String == "assistant",
              let date = RexParse.date(object["timestamp"] as? String), date >= day,
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else { return }
        let key = (message["id"] as? String ?? "") + "|" + (object["requestId"] as? String ?? "")
        guard key != "|", claudeSeen.insert(key).inserted else { return }
        func int(_ name: String) -> Int { (usage[name] as? NSNumber)?.intValue ?? 0 }
        claudeToday = claudeToday + TokenTotals(input: int("input_tokens"), output: int("output_tokens"),
                                                cacheRead: int("cache_read_input_tokens"),
                                                cacheWrite: int("cache_creation_input_tokens"))
    }

    // MARK: Codex: `token_count` events with running totals and the plan's rate limits.

    private func codexLine(_ line: Substring, since day: Date, state: inout FileState) {
        guard line.contains("\"token_count\""),
              let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let payload = object["payload"] as? [String: Any],
              payload["type"] as? String == "token_count" else { return }
        let date = RexParse.date(object["timestamp"] as? String) ?? Date()

        if let total = ((payload["info"] as? [String: Any])?["total_token_usage"] as? [String: Any]).map(Self.codexTotals) {
            var delta = total - state.codexTotal
            if delta.isNegative { delta = total } // a new run in the same file restarted its count
            if date >= day { codexToday = codexToday + delta }
            state.codexTotal = total
        }
        if let limits = payload["rate_limits"] as? [String: Any], date >= codexLimitsAt {
            let windows = Self.codexLimits(limits)
            if !windows.isEmpty {
                codexLimits = windows
                codexPlan = (limits["plan_type"] as? String).flatMap(RexParse.nonEmpty).map { $0.prefix(1).uppercased() + $0.dropFirst() }
                codexLimitsAt = date
            }
        }
    }

    /// Codex counts cached tokens inside `input_tokens`; split them out so totals match Claude's.
    static func codexTotals(_ usage: [String: Any]) -> TokenTotals {
        func int(_ name: String) -> Int { (usage[name] as? NSNumber)?.intValue ?? 0 }
        let cached = int("cached_input_tokens")
        return TokenTotals(input: max(0, int("input_tokens") - cached), output: int("output_tokens"), cacheRead: cached, cacheWrite: 0)
    }

    static func codexLimits(_ limits: [String: Any]) -> [LimitWindow] {
        ["primary", "secondary"].compactMap { key in
            guard let entry = limits[key] as? [String: Any],
                  let used = (entry["used_percent"] as? NSNumber)?.doubleValue else { return nil }
            let minutes = (entry["window_minutes"] as? NSNumber)?.doubleValue ?? (key == "primary" ? 300 : 10_080)
            let resets = (entry["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return LimitWindow(span: minutes <= 600 ? .fiveHour : .weekly, usedPercent: used, resetsAt: resets)
        }
    }

    // MARK: Files

    /// Reads complete lines appended since the last scan; a half-written last line waits for the next one.
    private func read(_ url: URL, _ handle: (Substring, inout FileState) -> Void) {
        var state = files[url.path] ?? FileState()
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()) ?? 0
        if size < state.offset { state = FileState() } // truncated or replaced
        guard size > state.offset else { files[url.path] = state; return }
        try? file.seek(toOffset: state.offset)
        guard let data = try? file.readToEnd(), let lastNewline = data.lastIndex(of: 0x0A) else { return }
        let complete = data[data.startIndex...lastNewline]
        let text = String(decoding: complete, as: UTF8.self)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            handle(line, &state)
        }
        state.offset += UInt64(complete.count)
        files[url.path] = state
    }

    static func jsonl(under root: URL, modifiedSince date: Date) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= date else { continue }
            result.append(url)
        }
        return result
    }
}
