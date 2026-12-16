import NovaCore
import SwiftUI

struct IslandView: View {
    @ObservedObject var model: AppModel
    let toggle: () -> Void
    let close: () -> Void

    var body: some View {
        Group {
            if model.expanded { expanded } else { collapsed }
        }
        .foregroundStyle(Palette.primary)
        .font(.system(size: 13))
        .preferredColorScheme(.dark)
        .tint(Palette.codex)
    }

    private var collapsed: some View {
        let waiting = model.waiting.count
        let count = model.running.count
        let provider = (model.waiting.first ?? model.running.first)?.id.provider
        return Button(action: toggle) {
            HStack(spacing: 0) {
                Group {
                    if let provider {
                        ProviderIcon(provider: provider, size: 15)
                    } else {
                        Image(systemName: "terminal").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.secondary)
                    }
                }.frame(maxWidth: .infinity)
                Spacer(minLength: model.layout.notchWidth)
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
            .frame(width: model.layout.collapsedWidth - 2 * model.layout.shoulder, height: model.layout.notchHeight)
            .padding(.horizontal, model.layout.shoulder)
            .contentShape(Rectangle())
            .background(Color.black, in: IslandContour(shoulder: model.layout.shoulder, radius: 13))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Nova Island, \(waiting) need attention, \(count) running")
    }

    private var expanded: some View {
        let shape = IslandContour(shoulder: model.layout.shoulder, radius: 27)
        return VStack(spacing: 0) {
            header
            if let session = model.selection {
                SessionDetail(model: model, session: session, close: close)
                    .id(session.id)
            } else {
                switch model.selectedTab {
                case .usage: UsageDashboard(model: model)
                case .activity: SessionsView(model: model, close: close)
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
            if model.selectedTab == .integrations {
                Button {
                    model.selectedTab = .usage
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                        Text("Integrations").font(.system(size: 14, weight: .semibold))
                    }.frame(height: 28)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Back to usage")
            } else {
                HStack(spacing: 1) {
                    tab(.usage)
                    tab(.activity)
                }
                .padding(2)
                .background(Color(white: 0.075), in: Capsule())
            }
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                if model.selectedTab == .usage && model.selection == nil && !model.needsSetup {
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
                        }.frame(height: 27)
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.button)
                    .buttonStyle(PressStyle())
                    .fixedSize()
                    .padding(.horizontal, 3)
                    .accessibilityLabel("History period, \(model.period) days")
                }
                if model.selectedTab != .integrations {
                    IconAction(symbol: "gearshape", label: "Integrations") {
                        model.selectedSession = nil
                        model.selectedTab = .integrations
                    }
                } else {
                    IconAction(symbol: "arrow.clockwise", label: "Refresh connections and usage") {
                        model.refreshUsage()
                    }
                    .disabled(model.showDemo || model.indexing)
                }
                IconAction(symbol: "chevron.up", label: "Collapse island", action: close)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 11)
        .frame(height: max(47, model.layout.notchHeight + 14))
    }

    private func tab(_ tab: IslandTab) -> some View {
        let selected = model.selectedTab == tab
        return Button {
            model.selectedSession = nil
            model.selectedTab = tab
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
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(selected ? Color(white: 0.205) : .clear, in: Capsule())
            .contentShape(Capsule())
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
        let limits = [Provider.claude, .codex].compactMap { provider -> (Provider, Limit)? in
            guard let limit = model.usage(for: provider)?.limits.first,
                  limit.reset.map({ $0 > Date() }) ?? true else { return nil }
            return (provider, limit)
        }
        HStack(spacing: 4) {
            if limits.isEmpty { Circle().fill(Palette.secondary).frame(width: 4, height: 4) }
            ForEach(limits, id: \.0) { provider, limit in
                ZStack {
                    Circle().stroke(Color.white.opacity(0.18), lineWidth: 2)
                    Circle().trim(from: 0, to: 1 - limit.used / 100)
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

    func path(in rect: CGRect) -> Path {
        if shoulder == 0 {
            return RoundedRectangle(cornerRadius: 23, style: .continuous).path(in: rect)
        }
        let left = rect.minX + shoulder
        let right = rect.maxX - shoulder
        let bottom = rect.maxY
        let r = min(radius, rect.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addQuadCurve(to: CGPoint(x: left, y: shoulder), control: CGPoint(x: left, y: 0))
        path.addLine(to: CGPoint(x: left, y: bottom - r))
        path.addCurve(to: CGPoint(x: left + r, y: bottom), control1: CGPoint(x: left, y: bottom - r * 0.32),
                      control2: CGPoint(x: left + r * 0.32, y: bottom))
        path.addLine(to: CGPoint(x: right - r, y: bottom))
        path.addCurve(to: CGPoint(x: right, y: bottom - r), control1: CGPoint(x: right - r * 0.32, y: bottom),
                      control2: CGPoint(x: right, y: bottom - r * 0.32))
        path.addLine(to: CGPoint(x: right, y: shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: 0), control: CGPoint(x: right, y: 0))
        path.closeSubpath()
        return path
    }
}
