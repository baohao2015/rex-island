import Foundation

private func append(_ text: String, to url: URL) {
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        try? handle.close()
    } else {
        try? Data(text.utf8).write(to: url)
    }
}

func usageTests() {
    // Status line snapshots: the newest report wins; windows that already reset are dropped.
    let now = Date(timeIntervalSince1970: 1_794_834_000)
    let snapshot = ClaudeSessionStatus.parse(Data(#"{"at":1794833000,"session_id":"a","block":"b1","model":"Opus 5.5","context_used_percentage":34.5,"cost_usd":1.25,"rate_limits":{"five_hour":{"used_percentage":17,"resets_at":1794835680},"seven_day":{"used_percentage":4,"resets_at":1795080000}}}"#.utf8))
    equal(snapshot?.block, "b1")
    equal(snapshot?.contextPercent, 34.5)
    equal(snapshot?.limits.map(\.span), [.fiveHour, .weekly])
    let older = ClaudeSessionStatus(sessionID: "b", block: nil, at: Date(timeIntervalSince1970: 1_794_000_000), model: nil, contextPercent: nil, costUSD: nil,
                                    limits: [LimitWindow(span: .fiveHour, usedPercent: 99, resetsAt: nil)])
    let current = ClaudeSessionStatus.currentLimits([older, snapshot!], now: now)
    equal(current.first?.usedPercent, 17)
    let afterReset = ClaudeSessionStatus.currentLimits([snapshot!], now: Date(timeIntervalSince1970: 1_794_840_000))
    equal(afterReset.map(\.span), [.fiveHour, .weekly], "a reset window stays, so columns don't shift")
    equal(afterReset.first?.usedPercent, 0, "5h window reset: nothing used in the new one yet")
    equal(afterReset.first?.resetsAt, nil)
    equal(afterReset.last?.usedPercent, 4)

    // A newer report without the 5h window doesn't hide it: each window takes its own newest report.
    let weeklyOnly = ClaudeSessionStatus(sessionID: "c", block: nil, at: Date(timeIntervalSince1970: 1_794_833_500), model: nil, contextPercent: nil, costUSD: nil,
                                         limits: [LimitWindow(span: .weekly, usedPercent: 5, resetsAt: Date(timeIntervalSince1970: 1_795_080_000))])
    let merged = ClaudeSessionStatus.currentLimits([snapshot!, weeklyOnly], now: now)
    equal(merged.map(\.span), [.fiveHour, .weekly])
    equal(merged.map(\.usedPercent), [17, 5], "5h from the older report, weekly from the newer one")

    // Plan names from ~/.claude.json.
    func plan(_ account: String) -> String? { ClaudeAccount.plan(fromConfig: Data(#"{"oauthAccount":\#(account)}"#.utf8)) }
    equal(plan(#"{"organizationType":"claude_pro","organizationRateLimitTier":"default_claude_ai"}"#), "Pro")
    equal(plan(#"{"organizationType":"claude_max","organizationRateLimitTier":"default_claude_max_20x"}"#), "Max 20x")
    equal(plan(#"{"organizationType":"claude_max","organizationRateLimitTier":"default_claude_max_5x"}"#), "Max 5x")
    equal(plan(#"{"organizationType":"claude_max"}"#), "Max")
    equal(plan(#"{"organizationType":"claude_enterprise"}"#), "Enterprise")
    equal(plan(#"{"organizationType":""}"#), nil)
    equal(ClaudeAccount.plan(fromConfig: Data(#"{"projects":{}}"#.utf8)), nil)

    // Pace: 89% used with 86.5% of the week gone runs 2.5 points ahead.
    let week = LimitWindow(span: .weekly, usedPercent: 89, resetsAt: now.addingTimeInterval(0.135 * 7 * 86400))
    check(abs((week.pace(now: now) ?? 0) - 0.025) < 0.001)

    // Transcripts, read incrementally.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("rexisland-usage-\(UUID().uuidString)")
    let claude = root.appendingPathComponent("claude/projects/p")
    let codex = root.appendingPathComponent("codex/sessions/2026/11/16")
    try? FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let scanNow = RexParse.date("2026-11-16T21:00:00+08:00")!
    let transcript = claude.appendingPathComponent("s.jsonl")
    append("""
    {"type":"user","timestamp":"2026-11-16T10:00:00+08:00","message":{"content":"hi"}}
    {"type":"assistant","timestamp":"2026-11-15T23:59:00+08:00","requestId":"r0","message":{"id":"m0","usage":{"input_tokens":999,"output_tokens":999}}}
    {"type":"assistant","timestamp":"2026-11-16T10:00:01+08:00","requestId":"r1","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":300,"cache_creation_input_tokens":40}}}
    {"type":"assistant","timestamp":"2026-11-16T10:00:02+08:00","requestId":"r1","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":300,"cache_creation_input_tokens":40}}}

    """, to: transcript)

    let rollout = codex.appendingPathComponent("rollout-x.jsonl")
    append("""
    {"timestamp":"2026-11-15T23:00:00+08:00","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":100}}}}
    {"timestamp":"2026-11-16T09:00:00+08:00","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1500,"cached_input_tokens":1200,"output_tokens":150}},"rate_limits":{"primary":{"used_percent":1.0,"window_minutes":300,"resets_at":1794838584},"secondary":{"used_percent":89.0,"window_minutes":10080,"resets_at":1794916049},"plan_type":"plus"}}}
    {"timestamp":"2026-11-16T09:00:01+08:00","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1500,"cached_input_tokens":1200,"output_tokens":150}}}}

    """, to: rollout)

    let scanner = UsageScanner(claudeRoot: root.appendingPathComponent("claude/projects"), codexRoot: root.appendingPathComponent("codex/sessions"))
    scanner.scan(now: scanNow, calendar: calendar)
    equal(scanner.claudeToday, TokenTotals(input: 10, output: 20, cacheRead: 300, cacheWrite: 40), "yesterday's line skipped, repeated message counted once")
    equal(scanner.codexToday, TokenTotals(input: 100, output: 50, cacheRead: 400, cacheWrite: 0), "only today's increase; a repeated total adds nothing")
    equal(scanner.codexLimits.map(\.span), [.fiveHour, .weekly])
    equal(scanner.codexLimits.last?.usedPercent, 89)
    equal(scanner.codexPlan, "Plus")

    // Appended lines are read once; a half-written line waits for the next scan.
    append(#"{"type":"assistant","timestamp":"2026-11-16T11:00:00+08:00","requestId":"r2","message":{"id":"m2","usage":{"input_tokens":1,"output_tokens":2}}}"#, to: transcript)
    scanner.scan(now: scanNow, calendar: calendar)
    equal(scanner.claudeToday.output, 20, "partial line not read yet")
    append("\n", to: transcript)
    scanner.scan(now: scanNow, calendar: calendar)
    equal(scanner.claudeToday.output, 22)
    scanner.scan(now: scanNow, calendar: calendar)
    equal(scanner.claudeToday.output, 22, "scanning again adds nothing")

    // A new day starts from zero.
    scanner.scan(now: RexParse.date("2026-11-17T08:00:00+08:00")!, calendar: calendar)
    equal(scanner.claudeToday, TokenTotals())

    // Antigravity CLI status snapshots: Gemini + 3P (non-Gemini) dual quota pools, remaining_fraction → usedPercent.
    let agySnap1 = AgySessionStatus.parse(Data(#"""
    {
      "at": 1794833000,
      "session_id": "conv-1",
      "block": "b-agy-1",
      "model": "Claude Opus 5.5 (High)",
      "model_id": "claude-opus-5-5-high",
      "context_used_percentage": 28.4,
      "plan_tier": "Pro",
      "conversation_title": "支持多模型额度",
      "ai_credits": 120,
      "quota": {
        "gemini-5h": {"remaining_fraction": 0.85, "reset_in_seconds": 7200},
        "gemini-weekly": {"remaining_fraction": 0.94, "reset_time": "2026-11-22T00:00:00Z"},
        "3p-5h": {"remaining_fraction": 0.55, "reset_in_seconds": 3600},
        "3p-weekly": {"remaining_fraction": 0.60, "reset_time": "2026-11-20T00:00:00Z"},
        "disabled-bucket": {"remaining_fraction": 0.0, "disabled": true}
      }
    }
    """#.utf8))
    check(agySnap1 != nil, "agy snapshot parses")
    equal(agySnap1?.modelFamily, .claude)
    equal(agySnap1?.displayModel, "Claude Opus 5.5")
    equal(agySnap1?.planTier, "Pro")
    equal(AgySessionStatus.shortPlan("Google AI Pro"), "Pro")
    equal(AgySessionStatus.shortPlan("Google AI Ultra"), "Ultra")
    equal(AgySessionStatus.shortPlan("Google AI Plus"), "Plus")
    equal(AgySessionStatus.shortPlan("Google AI Pro (Trial)"), "Pro")
    equal(AgySessionStatus.shortPlan("Gemini Enterprise"), "Ent")
    equal(AgySessionStatus.shortPlan("  "), nil)
    equal(agySnap1?.conversationTitle, "支持多模型额度")
    equal(agySnap1?.aiCredits, 120)
    equal(agySnap1?.pools.map(\.id), ["gemini", "3p"])
    check(abs((agySnap1?.pools[0].window(.fiveHour)?.usedPercent ?? -1) - 15.0) < 0.01)
    check(abs((agySnap1?.pools[0].window(.weekly)?.usedPercent ?? -1) - 6.0) < 0.01)
    check(abs((agySnap1?.pools[1].window(.fiveHour)?.usedPercent ?? -1) - 45.0) < 0.01)
    check(abs((agySnap1?.pools[1].window(.weekly)?.usedPercent ?? -1) - 40.0) < 0.01)

    // Merging across Antigravity sessions keeps newest per (pool, span) and resets expired windows.
    let agySnap2 = AgySessionStatus.parse(Data(#"""
    {
      "at": 1794833500,
      "session_id": "conv-2",
      "block": "b-agy-2",
      "model": "GPT-OSS 120B (Medium)",
      "model_id": "gpt-oss-120b-medium",
      "plan_tier": "Google AI Pro",
      "quota": {
        "3p-5h": {"remaining_fraction": 0.12, "reset_in_seconds": 600},
        "3p-weekly": {"remaining_fraction": 1.0, "reset_in_seconds": 0, "reset_time": "1970-01-01T00:00:00Z"}
      }
    }
    """#.utf8))!
    equal(agySnap2.modelFamily, .gpt)
    equal(AgySessionStatus.currentPlan([agySnap1!, agySnap2]), "Pro")
    equal(agySnap2.pools.first?.window(.weekly)?.resetsAt, nil, "epoch 0 reset_time reads as unset")
    let mergedPools = AgySessionStatus.currentPools([agySnap1!, agySnap2], now: now)
    equal(mergedPools.map(\.id), ["gemini", "3p"])
    check(abs((mergedPools[0].window(.fiveHour)?.usedPercent ?? -1) - 15.0) < 0.01, "gemini pool kept from earlier session")
    check(abs((mergedPools[1].window(.fiveHour)?.usedPercent ?? -1) - 88.0) < 0.01, "newer 3p 5h wins")
    check(abs((mergedPools[1].window(.weekly)?.usedPercent ?? -1) - 0.0) < 0.01, "newer 3p weekly wins")

    // Antigravity transcript scanner: reads hidden .system_generated/logs/transcript.jsonl, ignores transcript_full.jsonl,
    // and separates Gemini vs non-Gemini (Claude / GPT) tokens today.
    let agyBrain = root.appendingPathComponent("agy/brain")
    let agyLogs = agyBrain.appendingPathComponent("conv-abc/.system_generated/logs")
    try? FileManager.default.createDirectory(at: agyLogs, withIntermediateDirectories: true)
    let agyTranscript = agyLogs.appendingPathComponent("transcript.jsonl")
    let agyFull = agyLogs.appendingPathComponent("transcript_full.jsonl")
    let agyLines = """
    {"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-11-16T10:00:00+08:00","content":"hi"}
    {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-11-15T23:55:00+08:00","model":"gemini-4-neon-high","input_tokens":500,"cache_read_tokens":100,"output_tokens":50}
    {"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-11-16T10:00:05+08:00","model":"gemini-4-neon-high","input_tokens":100,"cache_read_tokens":200,"output_tokens":30}
    {"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-11-16T10:05:00+08:00","model":"claude-opus-5-5-high","input_tokens":400,"cache_read_tokens":500,"output_tokens":60,"content":"已改成非 Gemini 兼容方案。"}
    {"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-11-16T10:10:00+08:00","model":"gpt-oss-120b-medium","input_tokens":50,"cache_read_tokens":10,"output_tokens":20,"content":"补充了 GPT 模型测试。"}

    """
    append(agyLines, to: agyTranscript)
    append(agyLines, to: agyFull)

    let agyScanner = UsageScanner(
        claudeRoot: root.appendingPathComponent("claude/projects"),
        codexRoot: root.appendingPathComponent("codex/sessions"),
        agyRoot: agyBrain
    )
    agyScanner.scan(now: scanNow, calendar: calendar)
    equal(agyScanner.agyGeminiToday, TokenTotals(input: 100, output: 30, cacheRead: 200, cacheWrite: 0))
    equal(agyScanner.agyThirdPartyToday, TokenTotals(input: 450, output: 80, cacheRead: 510, cacheWrite: 0))
    equal(agyScanner.agyToday, TokenTotals(input: 550, output: 110, cacheRead: 710, cacheWrite: 0), "transcript_full.jsonl ignored")
    equal(agyScanner.agyByFamily[.claude], TokenTotals(input: 400, output: 60, cacheRead: 500, cacheWrite: 0))
    equal(agyScanner.agyByFamily[.gpt], TokenTotals(input: 50, output: 20, cacheRead: 10, cacheWrite: 0))
    equal(UsageScanner.lastAgyAssistantMessage(at: agyTranscript.path), "补充了 GPT 模型测试。")
}

func formatTests() {
    equal(Format.tokens(950), "950")
    equal(Format.tokens(32_500), "32.5K")
    equal(Format.tokens(999_950), "1M")
    equal(Format.tokens(1_400_000), "1.4M")
    equal(Format.tokens(12_000_000), "12M")
    equal(Format.span(45), "45秒")
    equal(Format.span(3720), "1时02分")
    equal(Format.span(2 * 86400 + 20 * 3600 + 59), "2天20时")
    equal(Format.ago(Date().addingTimeInterval(-10)), "刚刚")
    equal(Format.resets(Date().addingTimeInterval(-1)), "已重置")
    equal(Format.oneLine("first line\nsecond"), "first line")
    equal(Format.oneLine("  \n"), nil)
}

func markdownTests() {
    let blocks = MarkdownBlock.parse("""
    # Title
    Some text
    continues here.

    ## Steps
    1. First
      - nested
    - [ ] todo
    - [x] done
    > careful
    ```
    let x = 1
    ```
    ---
    """)
    equal(blocks, [
        .heading(1, "Title"),
        .paragraph("Some text continues here."),
        .heading(2, "Steps"),
        .item(indent: 0, marker: "1.", text: "First"),
        .item(indent: 1, marker: "•", text: "nested"),
        .item(indent: 0, marker: "☐", text: "todo"),
        .item(indent: 0, marker: "☑", text: "done"),
        .quote("careful"),
        .code("let x = 1"),
        .rule,
    ])
    equal(MarkdownBlock.parse("#hashtag not a heading"), [.paragraph("#hashtag not a heading")])
    equal(MarkdownBlock.parse("```\nunclosed"), [.code("unclosed")])
}
