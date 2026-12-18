import OrbitCueCore
import SwiftUI

struct TrendCard: View {
    let summary: UsageSummary
    let tokens: Bool
    @ViewState private var hover: Int?
    @ViewState private var selected: Int?

    private var focus: Int? { hover ?? selected }

    private func amount(_ total: UsageTotals) -> Double {
        tokens ? Double(total.tokens) : total.value
    }

    private func format(_ total: UsageTotals) -> String {
        tokens ? Display.quantity(total.tokens) : Display.dollars(total.value)
    }

    private func dayLabel(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    var body: some View {
        let peak = summary.days.map { amount($0.total) }.max() ?? 0
        let day = focus.flatMap { summary.days.indices.contains($0) ? summary.days[$0] : nil }
        let values = day?.providers ?? summary.providers
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                CardTitle(day.map { dayLabel($0.id) } ?? (tokens ? "Daily tokens" : "Daily API value"), "chart.bar.fill")
                Spacer(minLength: 2)
                ForEach([Provider.claude, .codex], id: \.self) { provider in
                    let total = values[provider] ?? UsageTotals()
                    HStack(spacing: 4) {
                        Circle().fill(Palette.tint(provider)).frame(width: 6, height: 6)
                        Text(format(total)).lineLimit(1)
                    }.accessibilityLabel(provider.title + ", " + format(total))
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Palette.secondary)
            }.frame(height: 17)
            GeometryReader { geo in
                let stride = geo.size.width / CGFloat(max(summary.days.count, 1))
                let gap = max(1, min(5, stride * 0.17))
                let width = max(1, stride - gap)
                let height = geo.size.height
                ZStack(alignment: .bottomLeading) {
                    VStack(spacing: 0) {
                        ForEach(0..<3, id: \.self) { index in
                            Rectangle().fill(.white.opacity(index == 2 ? 0.115 : 0.052)).frame(height: 0.5)
                            if index != 2 { Spacer() }
                        }
                    }
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(Array(summary.days.enumerated()), id: \.element.id) { index, day in
                            let value = amount(day.total)
                            let barHeight = value > 0 && peak > 0 ? max(2.5, height * value / peak) : 0
                            let claude = amount(day.providers[.claude] ?? UsageTotals())
                            let lower = barHeight * min(1, claude / max(value, 0.000001))
                            ZStack(alignment: .bottom) {
                                VStack(spacing: 0) {
                                    Rectangle().fill(Palette.codex).frame(height: max(0, barHeight - lower))
                                    Rectangle().fill(Palette.claude).frame(height: lower)
                                }
                                .frame(width: min(width, 40), height: barHeight)
                                .clipShape(RoundedRectangle(cornerRadius: min(width * 0.28, 4), style: .continuous))
                                .opacity(focus == nil || index == focus ? 1 : 0.78)
                            }
                            .frame(width: stride, height: height, alignment: .bottom)
                            .background(.white.opacity(focus == index ? 0.075 : 0), in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                            .onTapGesture { selected = selected == index ? nil : index }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(dayLabel(day.id) + ", " + format(day.total))
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        guard stride > 0 else { return }
                        let index = Int(point.x / stride)
                        if hover != index { hover = summary.days.indices.contains(index) ? index : nil }
                    case .ended: hover = nil
                    }
                }
            }
            .frame(height: 78).padding(.top, 13)
            HStack {
                if let first = summary.days.first { Text(dayLabel(first.id)) }
                Spacer()
                if !summary.days.isEmpty { Text(dayLabel(summary.days[summary.days.count / 2].id)) }
                Spacer()
                Text("Today")
            }
            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(Palette.secondary)
            .padding(.top, 6)
        }
        .padding(.horizontal, 13).padding(.vertical, 12).surface()
    }
}

struct RankingCard: View {
    let models: Bool
    let totals: [String: UsageTotals]
    let tokens: Bool
    @ViewState private var expanded = false

    private func value(_ row: UsageTotals) -> Double {
        tokens ? Double(row.tokens) : row.value
    }

    var body: some View {
        let rows = totals.sorted { left, right in
            if value(left.value) == value(right.value) { return left.key < right.key }
            return value(left.value) > value(right.value)
        }
        let peak = rows.first.map { max(value($0.value), 0.000001) } ?? 1
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                CardTitle(models ? "Models" : "Projects", models ? "cpu" : "folder")
                Spacer()
                if rows.count > 3 {
                    Button(expanded ? "Less" : "All \(rows.count)") { expanded.toggle() }
                        .buttonStyle(PressStyle())
                        .foregroundStyle(Palette.secondary)
                        .font(.system(size: 11.5, weight: .medium))
                }
            }
            .padding(.bottom, 4)
            ForEach(rows.prefix(expanded ? rows.count : 3), id: \.key) { row in
                let color = models ? (row.key.hasPrefix("claude") ? Palette.claude : Palette.codex) : Color(white: 0.84)
                let amount = row.value
                HStack(spacing: 7) {
                    Text(models ? Display.model(row.key) : row.key)
                        .lineLimit(1).truncationMode(.middle)
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.065))
                        Capsule().fill(color).frame(width: max(0, 42 * value(amount) / peak))
                    }
                    .frame(width: 42, height: 4)
                    Text(tokens ? Display.quantity(amount.tokens) : amount.hasPrice ? Display.dollars(amount.value) : "—")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.79)
                        .foregroundStyle(Palette.secondary)
                        .frame(width: 55, alignment: .trailing)
                }
                .help(row.key + " · " + amount.tokens.formatted() + " tokens")
            }
        }
        .padding(13).frame(maxWidth: .infinity, minHeight: 117, alignment: .topLeading).surface()
    }
}

struct ActivityMap: View {
    let summary: UsageSummary
    @ViewState private var inspectedDay: UsageDay?

    var body: some View {
        let peak = summary.busiest?.total.tokens ?? 1
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                CardTitle("Activity", "square.grid.3x3.fill")
                Text("13 weeks").foregroundStyle(Palette.secondary).font(.system(size: 11.5))
                Spacer()
                Label("\(summary.streak) day" + (summary.streak == 1 ? "" : "s"), systemImage: "flame.fill")
                    .foregroundStyle(Palette.amber)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .accessibilityLabel("Current streak, \(summary.streak) days")
            }
            HStack(spacing: 17) {
                grid(peak: peak)
                VStack(alignment: .leading, spacing: 8) {
                    if let day = inspectedDay {
                        Text(day.id.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                            .font(.system(size: 13, weight: .semibold))
                        ForEach([Provider.claude, .codex], id: \.self) { provider in
                            metric(provider.title, Display.quantity(day.providers[provider]?.tokens ?? 0) + " tokens")
                        }
                    } else {
                        metric("Active days", String(summary.activeDays))
                        if let busiest = summary.busiest {
                            metric("Busiest day", busiest.id.formatted(.dateTime.month(.abbreviated).day()))
                            metric("Peak usage", Display.quantity(busiest.total.tokens) + " tokens")
                        }
                    }
                }.frame(maxWidth: .infinity)
            }
        }.padding(13).surface()
    }

    private func grid(peak: Int) -> some View {
        let dates = summary.weeks
        let weekday = dates.first.map { Calendar.current.component(.weekday, from: $0.id) } ?? 1
        let leading = (weekday + 7 - Calendar.current.firstWeekday) % 7
        let width = (dates.count + leading + 6) / 7
        return HStack(spacing: 3) {
            ForEach(0..<width, id: \.self) { column in
                VStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { row in
                        let offset = column * 7 + row - leading
                        if dates.indices.contains(offset) {
                            let day = dates[offset]
                            let fraction = sqrt(Double(day.total.tokens) / Double(max(1, peak)))
                            RoundedRectangle(cornerRadius: 2.6, style: .continuous)
                                .fill(Color.white.opacity(fraction == 0 ? 0.07 : 0.19 + 0.8 * fraction))
                                .frame(width: 10, height: 10)
                                .overlay {
                                    if day.id == inspectedDay?.id || Calendar.current.isDateInToday(day.id) {
                                        RoundedRectangle(cornerRadius: 2.6).strokeBorder(Palette.codex, lineWidth: 1.4)
                                    }
                                }
                                .onHover { hovering in
                                    if hovering { inspectedDay = day }
                                    else if inspectedDay?.id == day.id { inspectedDay = nil }
                                }
                                .accessibilityLabel(day.id.formatted(date: .abbreviated, time: .omitted) + ", \(day.total.tokens) tokens")
                        } else {
                            Color.clear.frame(width: 10, height: 10)
                        }
                    }
                }
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Palette.secondary)
            Spacer(minLength: 5)
            Text(value).monospacedDigit()
        }.font(.system(size: 12, weight: .medium)).lineLimit(1)
    }
}
