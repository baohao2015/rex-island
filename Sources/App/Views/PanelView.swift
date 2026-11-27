import SwiftUI

/// The open panel: what needs you first, then what's running, then plan limits.
struct PanelView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: NotchState
    let actions: NotchActions
    @State private var contentHeight: CGFloat = 0
    @State private var showAllIdle = false
    @AppStorage("setupHintDismissed") private var setupHintDismissed = false

    private static let maxContentHeight: CGFloat = 540

    var body: some View {
        let board = model.board
        VStack(spacing: 0) {
            header(board)
            ScrollView(.vertical, showsIndicators: contentHeight > Self.maxContentHeight) {
                sections(board)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .background(GeometryReader { proxy in
                        Color.clear
                            .onAppear { contentHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { _, height in contentHeight = height }
                    })
            }
            .frame(height: min(max(contentHeight, 1), Self.maxContentHeight))
            UsageFooter(model: model, actions: actions)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private func header(_ board: Board) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Eyes(mood: board.mood, face: state.face).frame(width: 30, height: state.notchSize.height)
                Text(summary(board))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(board.attention.isEmpty ? Theme.secondary : Theme.amber)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: state.notchSize.width)
            HStack(spacing: 2) {
                Spacer()
                IconButton(symbol: model.soundsEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                           help: model.soundsEnabled ? "静音" : "打开提示音") { model.soundsEnabled.toggle() }
                IconButton(symbol: "gearshape.fill", help: "设置") { actions.openSettings() }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: state.notchSize.height)
    }

    @ViewBuilder private func sections(_ board: Board) -> some View {
        let attention = board.attention
        let working = board.panes(in: .working)
        let errored = board.panes(in: .error)
        let done = board.panes(in: .done)
        let idle = board.panes(in: .idle)

        VStack(alignment: .leading, spacing: 12) {
            banners
            if board.agentPanes.isEmpty && attention.isEmpty {
                EmptyState(rexHealth: model.rexHealth)
            }
            if !attention.isEmpty {
                Section(title: "等你", count: attention.count, tint: Theme.amber) {
                    ForEach(attention) { item in
                        AttentionCard(item: item, model: model, state: state, actions: actions,
                                      selected: state.selection == item.id)
                    }
                }
            }
            if !working.isEmpty {
                Section(title: "在忙", count: working.count, tint: Theme.blue) {
                    ForEach(working) { PaneRow(pane: $0, model: model, actions: actions) }
                }
            }
            if !errored.isEmpty {
                Section(title: "出错", count: errored.count, tint: Theme.red) {
                    ForEach(errored) { PaneRow(pane: $0, model: model, actions: actions) }
                }
            }
            if !done.isEmpty {
                Section(title: "刚完成", count: done.count, tint: Theme.green) {
                    ForEach(done) { PaneRow(pane: $0, model: model, actions: actions) }
                }
            }
            if !idle.isEmpty {
                Section(title: "空闲", count: idle.count, tint: Theme.tertiary) {
                    let shown = showAllIdle ? idle : Array(idle.prefix(3))
                    ForEach(shown) { PaneRow(pane: $0, model: model, actions: actions) }
                    if idle.count > 3 {
                        Button(showAllIdle ? "收起" : "还有 \(idle.count - 3) 个") { showAllIdle.toggle() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.tertiary)
                            .padding(.leading, 8)
                    }
                }
            }
        }
    }

    @ViewBuilder private var banners: some View {
        let status = model.integrations
        if model.revealNeedsRemoteControl {
            Banner(symbol: "arrow.up.forward.app.fill", tint: Theme.amber, title: "要跳到对应的标签页，需要打开 Rex 的 Remote Control",
                   detail: "Rex 只允许开启了 Remote Control 的程序切换它正在显示的标签页。在 Rex 设置的 Rex Server 页面打开即可，只需一次。",
                   button: "打开 Rex 设置", action: { model.openRexServerSettings() },
                   onDismiss: { model.revealNeedsRemoteControl = false })
        }
        if case .missing = model.rexHealth {
            Banner(symbol: "exclamationmark.triangle.fill", tint: Theme.amber, title: "找不到 rex 命令",
                   detail: "装好 Rex 后重开 Rex Island。", button: nil, action: {})
        } else if case .unreachable = model.rexHealth {
            Banner(symbol: "bolt.horizontal.circle", tint: Theme.amber, title: "连不上 Rex 服务",
                   detail: "Rex 没在运行时会自动重连。", button: nil, action: {})
        }
        let missing = [status.claudePresent && !status.claudeHooks ? "Claude Code" : nil,
                       status.codexPresent && !status.codexHooks ? "Codex" : nil].compactMap { $0 }
        if !missing.isEmpty, !setupHintDismissed {
            Banner(symbol: "hand.raised.fill", tint: Theme.blue, title: "现在只能看状态，还不能在这里审批",
                   detail: "\(missing.joined(separator: " 和 ")) 还没装上 Rex Island 的 hook。装上以后，授权、提问和计划都能直接在刘海里处理。",
                   button: "打开设置", action: actions.openSettings, onDismiss: { setupHintDismissed = true })
        }
        if let error = status.lastError {
            Banner(symbol: "xmark.octagon.fill", tint: Theme.red, title: "出了点问题", detail: error, button: "设置", action: actions.openSettings)
        }
    }

    private func summary(_ board: Board) -> String {
        var parts: [String] = []
        let waiting = board.attention.count
        if waiting > 0 { parts.append("\(waiting) 等你") }
        let working = board.panes(in: .working).count
        if working > 0 { parts.append("\(working) 在忙") }
        let done = board.panes(in: .done).count
        if done > 0 { parts.append("\(done) 完成") }
        if parts.isEmpty { return board.agentPanes.isEmpty ? "Rex Island" : "都歇着呢" }
        return parts.joined(separator: " · ")
    }
}

private struct Section<Content: View>: View {
    let title: String
    let count: Int
    let tint: Color
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                Text("\(count)").font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(Theme.tertiary)
            }
            .padding(.leading, 6)
            content
        }
    }
}

private struct Banner: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    let button: String?
    let action: () -> Void
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.primary)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let button { Button(button, action: action).buttonStyle(PillButtonStyle(kind: .secondary)) }
            if let onDismiss { IconButton(symbol: "xmark", help: "不再提示", action: onDismiss) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
    }
}

private struct EmptyState: View {
    let rexHealth: AppModel.RexHealth

    var body: some View {
        VStack(spacing: 6) {
            Text("Rex 里还没有 agent 在跑").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.primary)
            Text("在 Rex 里启动 claude、codex 或 agy，它们会出现在这里。")
                .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(hovering ? Color.white : Theme.secondary)
                .frame(width: 28, height: 24)
                .background(Circle().fill(hovering ? Theme.card : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: Rows

/// One agent pane. Click to jump to it in Rex.
struct PaneRow: View {
    let pane: Pane
    @ObservedObject var model: AppModel
    let actions: NotchActions
    @State private var hovering = false

    var body: some View {
        Button { actions.reveal(pane.id) } label: {
            HStack(alignment: .center, spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    AgentBadge(agent: pane.agent, size: 22)
                    Circle().fill(Theme.color(for: pane.state))
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(PaneText.title(pane, fallbackTitle: agySession?.conversationTitle))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(pane.state == .idle ? Theme.secondary : Theme.primary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if let badge = modelBadge {
                            Text(badge.label)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(badge.tint)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 4).fill(badge.tint.opacity(0.12)))
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(badge.tint.opacity(0.28), lineWidth: 0.5))
                                .lineLimit(1)
                                .fixedSize()
                                .help(badge.help)
                        }
                        if let context = contextPercent {
                            Text("ctx \(Format.percent(context))")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Theme.color(forUsage: context))
                        }
                        TimelineView(.periodic(from: .now, by: 15)) { context in
                            Text(Format.ago(pane.stateSince, now: context.date))
                                .font(.system(size: 10.5, design: .rounded))
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    HStack(spacing: 6) {
                        if pane.state == .working { Spinner(size: 9) }
                        Text(PaneText.activity(pane))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(PaneText.place(pane))
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.secondary)
                            .opacity(hovering ? 1 : 0)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? Theme.card : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("在 Rex 里打开")
    }

    private var agySession: AgySessionStatus? {
        pane.agent == .agy ? model.agySessions[pane.id] : nil
    }

    private var contextPercent: Double? {
        pane.agent == .agy ? agySession?.contextPercent : model.claudeSessions[pane.id]?.contextPercent
    }

    private var modelBadge: (label: String, tint: Color, help: String)? {
        guard let session = agySession, let label = session.displayModel else { return nil }
        let family = session.modelFamily
        let tint = family.isGemini ? Theme.secondary : Theme.color(for: family)
        let poolHint = family.isGemini ? "Gemini 额度通道" : "第三方（3P）额度通道"
        return (label, tint, "Antigravity 当前模型：\(session.model ?? label)（\(poolHint)）")
    }
}

// MARK: Usage

/// Plan limits and today's tokens, one row per provider or quota pool, aligned in one grid.
struct UsageFooter: View {
    @ObservedObject var model: AppModel
    let actions: NotchActions

    private struct FooterRow: Identifiable {
        var id: String
        var agent: AgentKind
        var title: String
        var plan: String?
        var windows: [LimitWindow]
        var today: TokenTotals?
        var empty: String
        var setup: (() -> Void)?
        var badgeDimmed = false
        var extraHelp: String? = nil

        func window(_ span: LimitWindow.Span) -> LimitWindow? { windows.first { $0.span == span } }
    }

    private var rows: [FooterRow] {
        var result: [FooterRow] = [
            FooterRow(
                id: "claude",
                agent: .claude,
                title: "Claude",
                plan: model.claudeUsage?.plan,
                windows: model.claudeUsage?.windows ?? [],
                today: model.claudeUsage?.today,
                empty: model.integrations.claudeStatusLine ? "等 Claude Code 下次刷新状态栏" : "接入状态栏后显示额度",
                setup: model.integrations.claudeStatusLine ? nil : actions.openSettings
            ),
            FooterRow(
                id: "codex",
                agent: .codex,
                title: "Codex",
                plan: model.codexUsage?.plan,
                windows: model.codexUsage?.windows ?? [],
                today: model.codexUsage?.today,
                empty: "用一次 Codex 后显示额度",
                setup: nil
            ),
        ]

        let showAgy = model.integrations.agyPresent
            || model.agyUsage != nil
            || model.board.agentPanes.contains { $0.agent == .agy }
        if showAgy {
            if let agy = model.agyUsage, !agy.pools.isEmpty {
                let showPoolSuffix = agy.pools.count > 1 || agy.pools.contains(where: \.isThirdParty)
                for (index, pool) in agy.pools.enumerated() {
                    let creditsNote = (index == 0 ? agy.aiCredits : nil).map { "AI Credits \(Int($0.rounded()))" }
                    let poolNote = pool.isThirdParty ? "非 Gemini（第三方）模型额度" : "Gemini 模型额度"
                    let helpParts = [poolNote, creditsNote].compactMap { $0 }
                    result.append(FooterRow(
                        id: "agy:\(pool.id)",
                        agent: .agy,
                        title: showPoolSuffix ? "Agy · \(pool.label)" : "Agy",
                        plan: index == 0 ? agy.plan : nil,
                        windows: pool.windows,
                        today: pool.today,
                        empty: pool.isThirdParty ? "暂未返回 3P 额度" : "等 Antigravity 下次刷新状态栏",
                        setup: nil,
                        badgeDimmed: index > 0,
                        extraHelp: helpParts.joined(separator: " · ")
                    ))
                }
            } else {
                result.append(FooterRow(
                    id: "agy",
                    agent: .agy,
                    title: "Agy",
                    plan: model.agyUsage?.plan,
                    windows: model.agyUsage?.windows ?? [],
                    today: model.agyUsage?.today,
                    empty: model.integrations.agyStatusLine ? "等 Antigravity 下次刷新状态栏" : "接入状态栏后显示额度",
                    setup: model.integrations.agyStatusLine ? nil : actions.openSettings,
                    extraHelp: model.agyUsage?.aiCredits.map { "AI Credits \(Int($0.rounded()))" }
                ))
            }
        }
        return result
    }

    var body: some View {
        let currentRows = rows
        VStack(spacing: 8) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                // Limits in a grid on the left, today's tokens pinned right; fixed row heights keep the two in step.
                HStack(alignment: .top, spacing: 8) {
                    Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: Self.rowSpacing) {
                        ForEach(currentRows) { item in
                            row(item, now: context.date)
                        }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: Self.rowSpacing) {
                        ForEach(currentRows) { item in
                            today(item.today, extraHelp: item.extraHelp)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private func row(_ item: FooterRow, now: Date) -> some View {
        GridRow(alignment: .center) {
            HStack(spacing: 6) {
                AgentBadge(agent: item.agent, size: 16)
                    .opacity(item.badgeDimmed ? 0.55 : 1)
                Text(item.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.primary)
                if let plan = item.plan {
                    Text(plan).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).stroke(Theme.hairline))
                }
            }
            .fixedSize()
            .frame(height: Self.rowHeight)
            .padding(.trailing, 6)
            .help(item.extraHelp ?? item.agent.displayName)
            if !item.windows.isEmpty {
                cells(item.window(.fiveHour), label: "5h", now: now)
                cells(item.window(.weekly), label: "本周", now: now)
            } else {
                HStack(spacing: 8) {
                    Text(item.empty).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                    if let setup = item.setup {
                        Button("接入", action: setup).buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.blue)
                    }
                }
                .gridCellColumns(8)
            }
        }
    }

    private static let rowHeight: CGFloat = 18
    private static let rowSpacing: CGFloat = 8

    private func today(_ totals: TokenTotals?, extraHelp: String? = nil) -> some View {
        Group {
            if let totals, totals.total > 0 {
                let detail = "输入 \(Format.tokens(totals.input)) · 输出 \(Format.tokens(totals.output)) · 缓存读 \(Format.tokens(totals.cacheRead)) · 缓存写 \(Format.tokens(totals.cacheWrite))"
                Text("今日 \(Format.tokens(totals.total))")
                    .help(extraHelp.map { "\(detail)（\($0)）" } ?? detail)
            } else {
                Text(" ")
            }
        }
        .font(.system(size: 11, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(Theme.secondary)
        .fixedSize()
        .frame(height: Self.rowHeight)
    }

    /// Four grid cells for one window: label, bar, percent (with a pace mark), time to reset.
    @ViewBuilder
    private func cells(_ window: LimitWindow?, label: String, now: Date) -> some View {
        if let window {
            let pace = window.pace(now: now) ?? 0
            Text(label).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).fixedSize()
            UsageBar(percent: window.usedPercent)
            HStack(spacing: 3) {
                Text(Format.percent(window.usedPercent))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.color(forUsage: window.usedPercent))
                if pace > 0.1, window.usedPercent < 100 {
                    Text("偏快").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.amber)
                }
            }
            .monospacedDigit()
            .fixedSize()
            .gridColumnAlignment(.trailing)
            .help(helpText(window, now: now, pace: pace))
            Text(window.resetsAt.map { Format.span($0.timeIntervalSince(now)) } ?? "")
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.tertiary)
                .fixedSize()
                .padding(.trailing, 8)
        } else {
            Color.clear.frame(width: 0, height: 0)
            Color.clear.frame(width: 0, height: 0)
            Color.clear.frame(width: 0, height: 0)
            Color.clear.frame(width: 0, height: 0)
        }
    }

    private func helpText(_ window: LimitWindow, now: Date, pace: Double) -> String {
        var text = "\(window.span == .fiveHour ? "5 小时窗口" : "本周")已用 \(Format.percent(window.usedPercent))"
        if let resets = Format.resets(window.resetsAt, now: now) { text += "，\(resets)" }
        if pace > 0.1 { text += "。用量比时间快 \(Int((pace * 100).rounded())) 个百分点" }
        return text
    }
}

struct UsageBar: View {
    let percent: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.12))
            Capsule().fill(Theme.color(forUsage: percent)).frame(width: max(2, 44 * min(1, percent / 100)))
        }
        .frame(width: 44, height: 5)
    }
}
