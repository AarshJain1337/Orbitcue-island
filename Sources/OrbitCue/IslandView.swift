import OrbitCueCore
import SwiftUI

struct IslandView: View {
    @ObservedObject var model: AppModel
    let toggle: () -> Void
    let close: () -> Void

    var body: some View {
        Group {
            if model.expanded { expanded }
            else if let cue = model.cue { banner(cue) }
            else { collapsed }
        }
        .foregroundStyle(Palette.primary)
        .font(.system(size: 13))
        .preferredColorScheme(.dark)
        .tint(Palette.codex)
    }

    private var collapsed: some View {
        Button(action: toggle) {
            indicators
                .background(Color.black, in: IslandContour(shoulder: model.layout.shoulder, radius: 13))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open OrbitCue, \(model.waiting.count) need attention, \(model.running.count) running")
    }

    private var indicators: some View {
        let waiting = model.waiting.count
        let count = model.running.count
        let provider = (model.waiting.first ?? model.running.first)?.id.provider
        return HStack(spacing: 0) {
                Group {
                    if let provider {
                        ProviderIcon(provider: provider, size: 15)
                    } else {
                        Image(systemName: "terminal").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.secondary)
                    }
                }.frame(maxWidth: .infinity)
                Color.clear.frame(width: model.layout.notchWidth)
                HStack(spacing: 4) {
                    if waiting > 0 {
                        Circle().fill(Palette.amber).frame(width: 6, height: 6)
                        Text(String(waiting))
                    } else if count > 0 {
                        SignalBars()
                        Text(String(count))
                    } else {
                        IdleMeter(model: model)
                    }
                }
                .foregroundStyle(waiting > 0 ? Palette.amber : Palette.primary)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .frame(maxWidth: .infinity)
            }
            .frame(width: max(0, model.layout.collapsedWidth - 2 * model.layout.shoulder), height: model.layout.notchHeight)
            .padding(.horizontal, model.layout.shoulder)
            .contentShape(Rectangle())
    }

    private func banner(_ cue: IslandCue) -> some View {
        VStack(spacing: 0) {
            if model.layout.notchHeight > 0 { indicators }
            if case .update = cue.target {
                UpdateBanner(model: model, cue: cue)
            } else {
                CompletionBanner(model: model, cue: cue)
            }
        }
        .frame(width: model.layout.width - 2 * model.layout.shoulder, height: model.layout.height)
        .padding(.horizontal, model.layout.shoulder)
        .background(.black)
        .clipShape(IslandContour(shoulder: model.layout.shoulder, radius: 24,
                                 capWidth: model.layout.collapsedWidth, capHeight: model.layout.notchHeight))
    }

    private var expanded: some View {
        let shape = IslandContour(shoulder: model.layout.shoulder, radius: 27,
                                  capWidth: model.layout.collapsedWidth, capHeight: model.layout.notchHeight)
        return VStack(spacing: 0) {
            if model.layout.notchHeight > 0 { indicators.allowsHitTesting(false) }
            header
            if let prompt = model.prompt {
                QuickPromptView(model: model, draft: prompt).id(prompt.id)
            } else if let session = model.selection {
                SessionDetail(model: model, session: session, close: close)
                    .id(session.id)
            } else {
                switch model.selectedTab {
                case .usage: UsageDashboard(model: model)
                case .activity: SessionsView(model: model, close: close)
                case .dev: DeveloperView(model: model, hub: model.dev)
                case .integrations: IntegrationsView(model: model)
                }
            }
            if model.showDemo || model.failure != nil || model.notice != nil {
                footer
            }
        }
        .frame(width: model.layout.width - 2 * model.layout.shoulder, height: model.layout.height)
        .padding(.horizontal, model.layout.shoulder)
        .background(.black)
        .clipShape(shape)
        .overlay {
            shape.stroke(Palette.rule, lineWidth: 1)
                .mask(alignment: .bottom) {
                    Rectangle().padding(.top, model.layout.shoulder > 0 ? 2 : 0)
                }
                .allowsHitTesting(false)
        }
        .mask(alignment: .top) {
            RoundedRectangle(cornerRadius: model.revealed ? 0 : 14, style: .continuous)
                .frame(width: model.revealed ? model.layout.width : max(52, model.layout.collapsedWidth),
                       height: model.revealed ? model.layout.height : max(15, model.layout.notchHeight))
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            if let prompt = model.prompt {
                Button { model.parkPrompt() } label: {
                    Label(prompt.isDiagnostic ? "Review error report" : "Quick prompt", systemImage: "chevron.left")
                        .font(.system(size: 14, weight: .semibold)).frame(height: 36).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).accessibilityLabel("Back from quick prompt")
            } else if model.selectedTab == .integrations {
                Button { model.leaveIntegrations() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                        Text("Integrations").font(.system(size: 14, weight: .semibold))
                    }.frame(height: 36).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Back")
            } else {
                HStack(spacing: 1) {
                    tab(.usage)
                    tab(.activity)
                    tab(.dev)
                }
                .padding(2)
                .background(Color(white: 0.075), in: Capsule())
            }
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                if model.prompt == nil && model.selectedTab == .usage && model.selection == nil && !model.needsSetup {
                    Menu {
                        ForEach([7, 30, 90], id: \.self) { days in
                            Button {
                                model.period = days
                            } label: {
                                if days == model.period { Label("\(days) days", systemImage: "checkmark") }
                                else { Text("\(days) days") }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(model.period) days")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }.frame(height: 34).contentShape(Rectangle())
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.button)
                    .buttonStyle(PressStyle())
                    .fixedSize()
                    .padding(.horizontal, 3)
                    .accessibilityLabel("History period, \(model.period) days")
                }
                if model.prompt != nil {
                    IconAction(symbol: "trash", label: "Discard prompt", hitSize: 34) { model.prompt = nil }
                } else if model.selectedTab != .integrations {
                    IconAction(symbol: "square.and.pencil", label: "Quick prompt", hitSize: 34) {
                        model.beginPrompt()
                    }
                    IconAction(symbol: "gearshape", label: "Integrations", hitSize: 34) {
                        model.selectedSession = nil
                        model.selectedTab = .integrations
                    }
                    .overlay(alignment: .topTrailing) {
                        if !model.showDemo, model.updates.automatic, model.updates.available != nil {
                            Circle().fill(Palette.mint).frame(width: 7, height: 7)
                                .padding(4).allowsHitTesting(false)
                        }
                    }
                    .help(!model.showDemo && model.updates.automatic && model.updates.available != nil
                          ? "Integrations · OrbitCue update available" : "Integrations")
                } else {
                    IconAction(symbol: "arrow.clockwise", label: "Refresh connections and usage", hitSize: 34) {
                        model.refreshUsage()
                    }
                    .disabled(model.showDemo || model.indexing)
                }
                IconAction(symbol: "chevron.up", label: "Collapse island", hitSize: 34, action: close)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 11)
        .frame(height: 50)
    }

    private func tab(_ tab: IslandTab) -> some View {
        let selected = model.selectedTab == tab
        return Button {
            model.navigate(tab)
        } label: {
            HStack(spacing: 5) {
                Text(tab.rawValue)
                    .font(.system(size: 12, weight: .semibold))
                if tab == .activity && !model.waiting.isEmpty {
                    Circle().fill(Palette.amber).frame(width: 6, height: 6)
                }
            }
            .lineLimit(1)
            .foregroundStyle(selected ? .white : Palette.secondary)
            .padding(.horizontal, 12)
            .frame(minWidth: 68, minHeight: 29)
            .background(selected ? Color(white: 0.205) : .clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 7) {
            if let value = model.failure ?? model.notice {
                Image(systemName: model.failure != nil ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(model.failure != nil ? Palette.amber : Palette.mint)
                Text(value).lineLimit(2)
            } else if model.showDemo {
                Text("Sample data")
            }
            Spacer()
            if model.showDemo {
                Button("Exit preview") { model.setDemo(false) }.buttonStyle(.plain).foregroundStyle(.white)
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Palette.secondary)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
        .frame(minHeight: 27)
    }
}

private struct IdleMeter: View {
    @ObservedObject var model: AppModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            rings(now: context.date)
        }
    }

    private func rings(now: Date) -> some View {
        let limits = [Provider.claude, .codex].compactMap { provider -> (Provider, Double)? in
            guard let usage = model.usage(for: provider), let limit = usage.limits.first else { return nil }
            let observation = usage.observation(for: limit, now: now)
            guard !observation.isStale, let remaining = observation.remaining else { return nil }
            return (provider, remaining)
        }
        return HStack(spacing: 4) {
            if limits.isEmpty { Circle().fill(Palette.secondary).frame(width: 4, height: 4) }
            ForEach(limits, id: \.0) { provider, remaining in
                ZStack {
                    Circle().stroke(Color.white.opacity(0.18), lineWidth: 2)
                    Circle().trim(from: 0, to: remaining / 100)
                        .stroke(Palette.tint(provider), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }.frame(width: 10, height: 10)
            }
        }
    }
}

private struct IslandContour: Shape {
    let shoulder: CGFloat
    let radius: CGFloat
    var capWidth: CGFloat = 0
    var capHeight: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        if shoulder == 0 {
            return RoundedRectangle(cornerRadius: 23, style: .continuous).path(in: rect)
        }
        let left = rect.minX + shoulder
        let right = rect.maxX - shoulder
        let bottom = rect.maxY
        let r = min(radius, rect.height / 2)
        var path = Path()
        let inset = capHeight > 0 ? max(0, (rect.width - capWidth) / 2) : 0
        path.move(to: CGPoint(x: inset, y: 0))
        path.addQuadCurve(to: CGPoint(x: left + inset, y: shoulder), control: CGPoint(x: left + inset, y: 0))
        if capHeight > 0 {
            path.addLine(to: CGPoint(x: left + inset, y: capHeight - shoulder))
            path.addQuadCurve(to: CGPoint(x: inset, y: capHeight), control: CGPoint(x: left + inset, y: capHeight))
            path.addLine(to: CGPoint(x: left + r, y: capHeight))
            path.addQuadCurve(to: CGPoint(x: left, y: capHeight + r), control: CGPoint(x: left, y: capHeight))
        }
        path.addLine(to: CGPoint(x: left, y: bottom - r))
        path.addCurve(to: CGPoint(x: left + r, y: bottom), control1: CGPoint(x: left, y: bottom - r * 0.32),
                      control2: CGPoint(x: left + r * 0.32, y: bottom))
        path.addLine(to: CGPoint(x: right - r, y: bottom))
        path.addCurve(to: CGPoint(x: right, y: bottom - r), control1: CGPoint(x: right - r * 0.32, y: bottom),
                      control2: CGPoint(x: right, y: bottom - r * 0.32))
        if capHeight > 0 {
            path.addLine(to: CGPoint(x: right, y: capHeight + r))
            path.addQuadCurve(to: CGPoint(x: right - r, y: capHeight), control: CGPoint(x: right, y: capHeight))
            path.addLine(to: CGPoint(x: rect.maxX - inset, y: capHeight))
            path.addQuadCurve(to: CGPoint(x: right - inset, y: capHeight - shoulder),
                              control: CGPoint(x: right - inset, y: capHeight))
        }
        path.addLine(to: CGPoint(x: right - inset, y: shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - inset, y: 0), control: CGPoint(x: right - inset, y: 0))
        path.closeSubpath()
        return path
    }
}
