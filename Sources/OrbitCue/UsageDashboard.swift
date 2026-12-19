import OrbitCueCore
import SwiftUI

struct UsageDashboard: View {
    @ObservedObject var model: AppModel
    @ViewState private var showTokens = false
    @ViewState private var showCalculation = false
    @ViewState private var selectedQuota: Provider?

    private var tokens: Bool { showTokens || !model.summary.total.hasPrice }

    var body: some View {
        ScrollView {
            VStack(spacing: 9) {
                if model.needsSetup {
                    Welcome(model: model)
                } else {
                    if !model.showDemo,
                       let session = model.waiting.first(where: { !$0.requests.isEmpty }),
                       let request = session.requests.first {
                        Button {
                            model.selectedTab = .activity
                            model.selectedSession = session.id
                        } label: {
                            HStack(spacing: 9) {
                                ProviderIcon(provider: session.id.provider, size: 16)
                                Text(request.questions.first?.title ?? request.title)
                                    .font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                Spacer()
                                Text(request.kind == .approval ? "Review" : "Respond")
                                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.amber)
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            }
                            .padding(.horizontal, 13).frame(height: 37).surface(tint: Palette.amber, radius: 13)
                            .contentShape(Rectangle())
                        }.buttonStyle(PressStyle())
                    }
                    TimelineView(.periodic(from: .now, by: 10)) { context in
                        VStack(spacing: 9) {
                            HStack(alignment: .top, spacing: 9) {
                                ForEach([Provider.claude, .codex], id: \.self) { provider in
                                    QuotaCard(model: model, provider: provider, now: context.date, selected: $selectedQuota)
                                }
                            }
                            if let provider = selectedQuota {
                                let liveCodex = provider == .codex && !model.showDemo
                                let meters = liveCodex ? model.codexMeters : []
                                let usage = model.usage(for: provider)
                                if usage?.limits.isEmpty == false || !meters.isEmpty {
                                    ResetDetails(provider: provider, reading: usage, pace: model.showDemo ? nil : model.pace,
                                                 account: liveCodex ? model.codexAccount : nil,
                                                 additional: meters, now: context.date)
                                }
                            }
                        }
                    }
                    HStack(spacing: 9) {
                        ValueCard(model: model, showTokens: $showTokens, showCalculation: $showCalculation)
                        LiveCard(model: model)
                    }
                    if showCalculation {
                        CalculationDetails(summary: model.summary)
                    }
                    if model.summary.total.tokens > 0 {
                        TrendCard(summary: model.summary, tokens: tokens)
                            .id(model.period)
                            .padding(.bottom, 7)
                        HStack(alignment: .top, spacing: 9) {
                            RankingCard(models: true, totals: model.summary.models, tokens: tokens)
                            RankingCard(models: false, totals: model.summary.projects, tokens: tokens)
                        }
                        ActivityMap(summary: model.summary)
                    } else {
                        historyMessage
                    }
                    if !model.showDemo { refreshRow }
                }
            }
            .dashboardPadding()
        }
        .scrollIndicators(.automatic)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var historyMessage: some View {
        HStack(spacing: 10) {
            if model.indexing {
                ProgressView().controlSize(.small)
                Text("Reading local usage…")
            } else if !model.collectHistory {
                Text("Local history is off.")
                Spacer()
                Button("Show history") { model.toggleHistory() }.buttonStyle(IslandButton())
            } else {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 16))
                Text("No token activity in the last \(model.period) days.")
                Spacer()
                Button("Integrations") { model.selectedTab = .integrations }.buttonStyle(IslandButton())
            }
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
        .padding(14).frame(maxWidth: .infinity, minHeight: 78).surface()
    }

    private var refreshRow: some View {
        HStack(spacing: 6) {
            if model.history.skippedFiles > 0 {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.amber)
                Text("Some local usage records were unavailable.")
            } else if let updated = model.refreshed, model.collectHistory {
                Text("History updated " + updated.formatted(date: .omitted, time: .shortened))
            }
            Spacer()
            Button {
                model.refreshUsage()
            } label: {
                Label(model.indexing ? "Refreshing" : "Refresh", systemImage: "arrow.clockwise")
            }.buttonStyle(.plain).disabled(model.indexing)
        }
        .foregroundStyle(Palette.secondary).font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 7).frame(height: 25)
    }
}

private struct Welcome: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                ProviderIcon(provider: .claude, size: 24)
                ProviderIcon(provider: .codex, size: 24)
            }
            Text("Start with a project or an agent")
                .font(.system(size: 23, weight: .semibold)).tracking(-0.5)
            Text("Connect an agent for replies and limits, or open Dev for local servers, checks and Git changes.")
                .font(.system(size: 14)).foregroundStyle(Palette.secondary)
            HStack(spacing: 8) {
                Button("Connect agents") { model.navigate(.integrations) }.buttonStyle(IslandButton(primary: true))
                Button("Open Dev") { model.navigate(.dev) }.buttonStyle(IslandButton())
                Button("Try a preview") { model.setDemo(true) }.buttonStyle(IslandButton())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22).surface()
    }
}

private struct QuotaCard: View {
    @ObservedObject var model: AppModel
    let provider: Provider
    let now: Date
    @Binding var selected: Provider?
    private var reading: Usage? { model.usage(for: provider) }
    private var tint: Color { Palette.tint(provider) }
    private var hasOtherQuotas: Bool { provider == .codex && !model.showDemo && !model.codexMeters.isEmpty }
    private var hasLimits: Bool { reading?.limits.isEmpty == false || hasOtherQuotas }
    private var title: String { provider == .claude ? "Claude" : "Codex" }

    var body: some View {
        Button {
            if hasLimits { selected = selected == provider ? nil : provider }
            else { model.selectedTab = .integrations }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    ProviderIcon(provider: provider, size: 17)
                    Text(title).font(.system(size: 13.5, weight: .semibold)).fixedSize()
                    Spacer(minLength: 4)
                    if hasOtherQuotas {
                        Text("+\(model.codexMeters.count)")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                            .help("Show additional Codex quotas")
                    }
                    if let plan = reading?.plan ?? (provider == .claude && !model.showDemo ? model.claudePlan : nil),
                       !plan.isEmpty, plan != "unknown" {
                        Text(plan.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint)
                            .lineLimit(1).padding(.horizontal, 7).padding(.vertical, 2)
                            .background(tint.opacity(0.135), in: Capsule())
                    }
                }
                .frame(height: 18)
                if let reading, let first = reading.limits.first {
                    ForEach(Array(reading.limits.prefix(2).enumerated()), id: \.offset) { _, limit in
                        LimitMeter(limit: limit, observation: reading.observation(for: limit, now: now),
                                   tint: tint, now: now)
                            .padding(.top, 9)
                    }
                    if reading.limits.count == 1 {
                        Text("Only one window reported")
                            .foregroundStyle(Palette.secondary).font(.system(size: 11)).padding(.top, 11)
                    }
                    Spacer(minLength: 5)
                    HStack(spacing: 4) {
                        let observation = reading.observation(for: first, now: now)
                        if let second = reading.limits.dropFirst().first,
                           (second.sampledAt ?? reading.date) != observation.date {
                            ReadingAge(observation: observation, prefix: first.shortLabel)
                            Spacer(minLength: 0)
                            ReadingAge(observation: reading.observation(for: second, now: now), prefix: second.shortLabel)
                        } else {
                            ReadingAge(observation: observation)
                            Spacer(minLength: 0)
                            if observation.isStale {
                                Text("Stale").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.amber)
                            }
                        }
                    }
                } else if hasOtherQuotas {
                    Spacer()
                    Text("No account window reported").font(.system(size: 12, weight: .medium))
                    Label("View other quotas", systemImage: "chevron.down")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(tint).padding(.top, 5)
                } else {
                    Spacer(minLength: 5)
                    noQuota
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            .frame(height: 112, alignment: .top)
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
            .surface(tint: tint)
            .overlay {
                if selected == provider && hasLimits {
                    RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(tint.opacity(0.6), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(hasLimits ? "Show reset times and last update" : "Manage \(title) in Integrations")
    }

    private var noQuota: some View {
        let connected = model.installed.contains(where: { $0.provider == provider })
        let enabled = provider == .claude ? model.claudeUsageEnabled : model.codexLiveEnabled
        let amount = model.summary.providers[provider]
        return VStack(alignment: .leading, spacing: 5) {
            if let amount, amount.tokens > 0 {
                Text(Display.quantity(amount.tokens) + " tokens")
                    .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
            } else {
                Text(connected ? "Limits unavailable" : "Connect \(title)")
                    .font(.system(size: 13, weight: .medium))
            }
            HStack(spacing: 4) {
                Text(!connected ? "Set up integration" : !enabled ? "Enable live limits"
                     : provider == .claude ? "Requires a Claude Code response" : "Check connection")
                    .lineLimit(2).multilineTextAlignment(.leading)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
        }.padding(.bottom, 2)
    }
}

private struct ReadingAge: View {
    let observation: QuotaObservation
    var prefix = "Updated"
    var body: some View {
        HStack(spacing: 3) {
            if observation.isStale { Image(systemName: "clock.badge.exclamationmark").font(.system(size: 10)) }
            Text(prefix + " " + observation.age).lineLimit(1).minimumScaleFactor(0.9)
        }.font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(observation.isStale ? Palette.amber : Palette.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((observation.isStale ? "Stale reading, " : "") + prefix + " " + observation.age)
            .help(observation.isStale ? "Stale reading · last updated " + observation.age : "Updated " + observation.age)
    }
}

private extension Limit {
    var shortLabel: String {
        switch label {
        case "5-hour window": "Session"
        case "Weekly window": "Week"
        default: label.replacingOccurrences(of: " window", with: "")
        }
    }
}

private struct LimitMeter: View {
    let limit: Limit
    let observation: QuotaObservation
    let tint: Color
    let now: Date
    private var duration: TimeInterval? {
        switch limit.label {
        case "5-hour window": 5 * 3600
        case "Weekly window": 7 * 86400
        default: nil
        }
    }
    var body: some View {
        let time = limit.reset?.timeIntervalSince(now)
        let expired = observation.hasReset
        let remaining = observation.remaining ?? 0
        let color = observation.isStale ? Palette.amber : remaining <= 10 ? Palette.red : tint
        let value = remaining > 0 && remaining < 0.1 ? "<0.1%" :
            remaining > 99.9 && remaining < 100 ? ">99.9%" :
            remaining.formatted(.number.precision(.fractionLength(0...1))) + "%"
        return VStack(alignment: .leading, spacing: 4.5) {
            HStack(spacing: 5) {
                Text(limit.shortLabel).font(.system(size: 12, weight: .medium))
                if let time, !expired {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 9, weight: .medium))
                        Text(Display.reset(time))
                    }
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(expired ? "Reset · no new reading" : value + " left")
                    .font(.system(size: expired ? 11 : 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(expired ? Palette.secondary : observation.isStale ? Palette.amber : remaining <= 10 ? Palette.red : .white)
                    .minimumScaleFactor(0.9)
                    .layoutPriority(1)
            }.frame(height: 15).lineLimit(1)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.143))
                    if !expired, remaining > 0 {
                        Capsule().fill(color.opacity(observation.isStale ? 0.6 : 1))
                            .frame(width: min(geo.size.width, max(3, geo.size.width * remaining / 100)))
                    }
                    if let duration, let time, time > 0, time < duration {
                        Capsule().fill(.white.opacity(0.86)).frame(width: 1.6)
                            .offset(x: (geo.size.width - 1.6) * time / duration)
                    }
                }
            }.frame(height: 7)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ResetDetails: View {
    let provider: Provider
    let reading: Usage?
    let pace: UsagePace?
    let account: CodexAccountActivity?
    let additional: [CodexQuotas.Meter]
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                CardTitle(provider.title + " resets", "clock.arrow.circlepath")
                Spacer()
                if let reading, !reading.limits.isEmpty {
                    Text("Updated " + reading.date.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(Palette.secondary)
                }
            }
            if let reading {
                ForEach(Array(reading.limits.enumerated()), id: \.offset) { _, limit in
                    accountWindow(limit, reading: reading)
                }
            }
            ForEach(additional) { meter in
                Divider()
                HStack {
                    Text(meter.name).fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    if let first = meter.usage.limits.first {
                        ReadingAge(observation: meter.usage.observation(for: first, now: now))
                    }
                }
                HStack(spacing: 16) {
                    ForEach(Array(meter.usage.limits.enumerated()), id: \.offset) { _, limit in
                        LimitMeter(limit: limit, observation: meter.usage.observation(for: limit, now: now),
                                   tint: Palette.tint(.codex), now: now)
                    }
                }
            }
            totals
        }.font(.system(size: 11.5)).padding(13).surface()
    }

    @ViewBuilder private func accountWindow(_ limit: Limit, reading: Usage) -> some View {
        let observation = reading.observation(for: limit, now: now)
        HStack {
            Text(limit.label)
            ReadingAge(observation: observation)
            Spacer()
            Text(limit.reset.map { (observation.hasReset ? "Reset " : "Resets ") +
                $0.formatted(date: .abbreviated, time: .shortened) } ?? "Reset time unavailable").monospacedDigit()
        }
        if observation.hasReset {
            Text("No reading for the new window yet.").foregroundStyle(Palette.secondary)
        } else if observation.isStale {
            Text("Stale reading · last known allowance").foregroundStyle(Palette.amber)
        } else if let pace, let estimate = pace.projection(for: provider, limit: limit, now: now) {
            let remaining = Int(estimate.leftAtReset.rounded())
            let result = estimate.depletion.map { "May run out in " + Display.reset($0.timeIntervalSinceNow) }
                ?? "About \(remaining)% left at reset"
            Text(result + " · pace over " + Display.reset(estimate.span))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(estimate.depletion == nil ? Palette.mint : Palette.amber)
        } else if pace != nil && limit.remaining > 0 && (limit.reset ?? .distantPast) > now {
            Text("Forecast needs more recent usage.").font(.system(size: 11)).foregroundStyle(Palette.secondary)
        }
    }

    @ViewBuilder private var totals: some View {
        if let account {
            Divider()
            if let total = account.lifetimeTokens {
                row("Codex account · lifetime", total.formatted() + " tokens")
            }
            if let peak = account.peakDailyTokens {
                row("Peak day", peak.formatted() + " tokens")
            }
            if let streak = account.currentStreakDays {
                row("Current streak", "\(streak) " + (streak == 1 ? "day" : "days"))
            }
            Text("Account totals include other devices and projects excluded from local charts.")
                .foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if provider == .claude, let tokens = reading?.tokens {
            row("Latest session · input + output", tokens.formatted() + " tokens")
        }
        if let value = reading?.estimatedCost {
            HStack {
                Text("Latest session · API estimate")
                Spacer()
                Text(Display.dollars(value)).monospacedDigit()
            }
        }
        Text(provider == .claude
             ? "Claude Code supplies limits after a response. There’s no background refresh. Run a turn to update OrbitCue or use /usage inside Claude Code."
             : "The white tick marks how much of the time window remains.")
            .foregroundStyle(Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack { Text(label); Spacer(); Text(value).monospacedDigit().textSelection(.enabled) }
    }
}

private struct ValueCard: View {
    @ObservedObject var model: AppModel
    @Binding var showTokens: Bool
    @Binding var showCalculation: Bool

    var body: some View {
        let totals = model.summary.total
        let tokens = showTokens || !totals.hasPrice
        let available = totals.tokens > 0
        let claude = model.summary.providers[.claude] ?? UsageTotals()
        let fraction = tokens ? Double(claude.tokens) / Double(max(1, totals.tokens)) : claude.value / max(0.000001, totals.value)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                CardTitle(tokens ? "Tokens" : "API estimate", tokens ? "square.stack.3d.up" : "dollarsign.circle")
                if available {
                    Button { showCalculation.toggle() } label: {
                        Image(systemName: "info.circle").font(.system(size: 11))
                            .foregroundStyle(Palette.secondary).frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Calculation details")
                }
                Spacer(minLength: 0)
                if totals.hasPrice {
                    Button { showTokens.toggle() } label: {
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.secondary).frame(width: 23, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help(tokens ? "Show API estimate" : "Show token counts")
                    .accessibilityLabel(tokens ? "Show API estimate" : "Show token counts")
                }
            }.frame(height: 18)
            Spacer(minLength: 0)
            Text(available ? (tokens ? Display.quantity(totals.tokens) : (totals.unpriced > 0 ? "≥ " : "") + Display.dollars(totals.value)) : "—")
                .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                .tracking(-0.4).minimumScaleFactor(0.68).lineLimit(1)
                .contentTransition(.numericText())
            if available {
                GeometryReader { geo in
                    let gap: CGFloat = fraction > 0 && fraction < 1 ? 2 : 0
                    HStack(spacing: gap) {
                        if fraction > 0 {
                            Capsule().fill(Palette.claude).frame(width: max(0, (geo.size.width - gap) * fraction))
                        }
                        if fraction < 1 { Capsule().fill(Palette.codex) }
                    }
                }.frame(height: 4).padding(.top, 5)
            }
            Spacer(minLength: 0)
            Text(available ? caption(totals, tokens: tokens) : "Last \(model.period) days")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Palette.secondary)
                .lineLimit(1).minimumScaleFactor(0.83)
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 88)
        .padding(.horizontal, 13).padding(.vertical, 11).surface()
    }

    private func caption(_ totals: UsageTotals, tokens: Bool) -> String {
        let cache = Int((100 * Double(totals.cached) / Double(max(1, totals.input))).rounded())
        let count = tokens ? Display.quantity(totals.output) + " output" : Display.quantity(totals.tokens) + " tokens"
        return count + " · \(cache)% cached"
    }
}

private struct CalculationDetails: View {
    let summary: UsageSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach([Provider.claude, .codex], id: \.self) { provider in
                if let total = summary.providers[provider] {
                    HStack(spacing: 6) {
                        ProviderIcon(provider: provider, size: 14)
                        Text(provider.title)
                        Spacer()
                        Text(total.tokens.formatted() + " tokens").foregroundStyle(Palette.secondary)
                        if total.hasPrice {
                            Text((total.unpriced > 0 ? "≥ " : "") + total.value.formatted(.currency(code: "USD")))
                                .frame(minWidth: 64, alignment: .trailing)
                        }
                    }
                    Text("\(total.input.formatted()) input · \(total.cached.formatted()) cached · \(total.output.formatted()) output")
                        .foregroundStyle(Palette.secondary).font(.system(size: 11).monospacedDigit())
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            Text("Local logs on this Mac, priced at estimated API rates. Input includes cache hits. Plan charges and account totals can differ.")
                .foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            if summary.total.unpriced > 0 {
                Text(Display.quantity(summary.total.unpriced) + " tokens have no known price.").foregroundStyle(Palette.amber)
            }
        }.font(.system(size: 11.5, weight: .medium).monospacedDigit()).padding(13).surface()
    }
}

private struct LiveCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let active = model.waiting + model.running
        let ready = model.ready
        let sessions = Array((active.isEmpty ? (ready.isEmpty ? model.recent : ready) : active).prefix(2))
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                model.selectedTab = .activity
            } label: {
                HStack {
                    CardTitle(!active.isEmpty ? "Live" : !ready.isEmpty ? "Ready to message" : "Recent", "waveform.path.ecg")
                    Spacer()
                    if !model.waiting.isEmpty {
                        Text("\(model.waiting.count) waiting")
                            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.amber)
                    } else if active.count > 2 {
                        Text("\(active.count) running").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.secondary)
                }
                .frame(height: 18).contentShape(Rectangle())
            }.buttonStyle(PressStyle()).accessibilityLabel("View all sessions")
            Spacer(minLength: 0)
            if sessions.isEmpty, !model.history.lastSeen.isEmpty {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    ForEach([Provider.claude, .codex], id: \.self) { provider in
                        if let date = model.history.lastSeen[provider] {
                            HStack(spacing: 7) {
                                ProviderIcon(provider: provider, size: 14)
                                Text(provider == .claude ? "Claude" : provider.title)
                                Spacer()
                                Text(Display.age(date, now: context.date)).foregroundStyle(Palette.secondary)
                            }.font(.system(size: 12, weight: .medium)).frame(height: 25)
                        }
                    }
                }
                Spacer(minLength: 0)
            } else if sessions.isEmpty {
                Text("Start a session in a connected tool.")
                    .foregroundStyle(Palette.secondary).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    VStack(spacing: 3) {
                        ForEach(sessions) { session in
                            Button {
                                model.selectedTab = .activity
                                model.selectedSession = session.id
                            } label: {
                                HStack(spacing: 6) {
                                    ProviderIcon(provider: session.id.provider, size: 13.5)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(session.project).lineLimit(1).truncationMode(.middle)
                                            .font(.system(size: 12.5, weight: .semibold))
                                        if sessions.count == 1 {
                                            Text(session.title ?? Display.source(session))
                                                .font(.system(size: 11.5)).lineLimit(1).foregroundStyle(Palette.secondary)
                                        }
                                    }
                                    Spacer(minLength: 3)
                                    if session.phase == .waiting {
                                        Text(session.requests.first.map { $0.kind == .approval ? "Review" : "Respond" } ?? "Open")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Palette.amber)
                                    } else if session.phase == .running {
                                        SignalBars()
                                    } else if model.canMessage(session) {
                                        Image(systemName: "bubble.left").foregroundStyle(Palette.codex)
                                            .accessibilityLabel("Ready to message")
                                    } else {
                                        Text(Display.age(session.updated, now: context.date))
                                            .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Palette.secondary)
                                    }
                                }
                                .padding(.horizontal, 4).frame(height: sessions.count == 1 ? 44 : 26)
                            }.buttonStyle(SessionRowStyle())
                        }
                    }.padding(.horizontal, -4)
                }
                if sessions.count == 1 { Spacer(minLength: 0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 88)
        .padding(.horizontal, 13).padding(.vertical, 11).surface()
    }
}
