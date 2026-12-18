import AppKit
import OrbitCueCore
import SwiftUI

// Select the property wrapper explicitly on Command Line Tools SDKs without SwiftUIMacros.
typealias ViewState<Value> = SwiftUI.State<Value>

enum Palette {
    static let primary = Color(white: 0.965)
    static let secondary = Color(white: 0.665)
    static let quiet = Color(white: 0.555)
    static let rule = Color.white.opacity(0.105)
    static let surface = Color(red: 0.102, green: 0.102, blue: 0.109)
    static let claude = Color(red: 0.94, green: 0.52, blue: 0.35)
    static let codex = Color(red: 0.515, green: 0.615, blue: 1.0)
    static let amber = Color(red: 1, green: 0.69, blue: 0.27)
    static let mint = Color(red: 0.38, green: 0.86, blue: 0.635)
    static let red = Color(red: 1, green: 0.367, blue: 0.34)

    static func tint(_ provider: Provider) -> Color {
        switch provider {
        case .claude: claude
        case .codex: codex
        case .copilot: Color(red: 0.72, green: 0.61, blue: 0.96)
        case .antigravity: mint
        default: primary
        }
    }
}

extension View {
    func surface(tint: Color? = nil, radius: CGFloat = 17) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape.fill(Palette.surface)
            if let tint {
                shape.fill(LinearGradient(colors: [tint.opacity(0.102), tint.opacity(0.035)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            shape.strokeBorder(Color.white.opacity(0.037), lineWidth: 0.7)
        }
    }

    func dashboardPadding() -> some View {
        self.padding(.horizontal, 14)
            .padding(.top, 1)
            .padding(.bottom, 15)
    }
}

struct ProviderIcon: View {
    let provider: Provider
    var size: CGFloat = 17
    private static let images: [Provider: NSImage] = {
        var result: [Provider: NSImage] = [:]
        for provider in Provider.allCases {
            guard let url = Bundle.main.url(forResource: provider.rawValue, withExtension: "png", subdirectory: "Providers"),
                  let image = NSImage(contentsOf: url) else { continue }
            result[provider] = image
        }
        return result
    }()

    var body: some View {
        Group {
            if let image = Self.images[provider] {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: provider == .claude ? "sun.max.fill" : "terminal")
                    .resizable().scaledToFit()
            }
        }
        .foregroundStyle(Palette.tint(provider))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct CardTitle: View {
    let title: String
    let symbol: String

    init(_ title: String, _ symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.secondary).frame(width: 14)
            Text(title).font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.primary)
        }.lineLimit(1)
    }
}

struct SignalBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MeterLayers(animate: !reduceMotion)
            .frame(width: 12, height: 14).accessibilityLabel("Running")
    }

    // Keep this tiny, constantly visible indicator off SwiftUI's layout loop.
    private struct MeterLayers: NSViewRepresentable {
        let animate: Bool

        func makeNSView(context: Context) -> NSView {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 12, height: 14))
            view.wantsLayer = true
            for index in 0..<3 {
                let bar = CALayer()
                bar.bounds = CGRect(x: 0, y: 0, width: 2.5, height: index == 1 ? 13 : 8)
                bar.position = CGPoint(x: 1.5 + CGFloat(index) * 4.5, y: 7)
                bar.cornerRadius = 1.25
                bar.backgroundColor = NSColor(Palette.mint).cgColor
                view.layer?.addSublayer(bar)
            }
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            for (index, bar) in (view.layer?.sublayers ?? []).enumerated() {
                if !animate {
                    bar.removeAnimation(forKey: "pulse")
                } else if bar.animation(forKey: "pulse") == nil {
                    let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                    pulse.fromValue = 1
                    pulse.toValue = 0.42
                    pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    pulse.duration = 0.43 + Double(index) * 0.09
                    pulse.autoreverses = true
                    pulse.repeatCount = .infinity
                    bar.add(pulse, forKey: "pulse")
                }
            }
        }
    }
}

struct IconAction: View {
    let symbol: String
    let label: String
    var size: CGFloat = 13
    var hitSize: CGFloat = 27
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(hovered ? Color.white : Color(white: 0.76))
                .frame(width: 27, height: 27)
                .background(.white.opacity(hovered ? 0.16 : 0.075), in: Circle())
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct PressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(!enabled ? 0.45 : configuration.isPressed ? 0.6 : 1)
    }
}

struct IslandButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(primary ? .black : Palette.primary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 27)
            .background(primary ? Color.white : Color.white.opacity(0.10), in: Capsule())
            .contentShape(Capsule())
            .opacity(!enabled ? 0.36 : configuration.isPressed ? 0.65 : 1)
    }
}

struct SessionRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Highlight(content: configuration.label, pressed: configuration.isPressed)
    }

    private struct Highlight: View {
        let content: ButtonStyleConfiguration.Label
        let pressed: Bool
        @ViewState private var hovered = false
        var body: some View {
            content.background(Color.white.opacity(pressed ? 0.14 : hovered ? 0.07 : 0),
                               in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

enum Display {
    static func quantity(_ value: Int) -> String {
        let number = Double(value)
        for (threshold, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where number >= threshold {
            let scaled = number / threshold
            return scaled.formatted(.number.precision(.fractionLength(0...(scaled >= 100 ? 0 : 1)))) + unit
        }
        return value.formatted()
    }

    static func dollars(_ amount: Double) -> String {
        if amount > 0 && amount < 0.01 { return "<$0.01" }
        let digits = amount >= 1000 ? 0 : 2
        return "$" + amount.formatted(.number.precision(.fractionLength(digits)))
    }

    static func reset(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "Due" }
        let totalMinutes = max(1, Int(ceil(min(seconds, 31_536_000) / 60)))
        let hours = totalMinutes / 60
        if hours >= 24 { return "\(hours / 24)d" + (hours % 24 == 0 ? "" : " \(hours % 24)h") }
        if hours > 0 { return "\(hours)h" + (totalMinutes % 60 == 0 ? "" : " \(totalMinutes % 60)m") }
        return "\(totalMinutes)m"
    }

    static func age(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "Now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
        return "\(Int(seconds / 86400))d ago"
    }

    static func model(_ name: String) -> String {
        if name.hasPrefix("claude-") {
            let parts = name.split(separator: "-")
            if parts.count >= 4 { return parts[1].capitalized + " " + parts[2...3].joined(separator: ".") }
        }
        if name.hasPrefix("gpt-") {
            let parts = name.dropFirst(4).split(separator: "-")
            return "GPT-" + parts.map { $0.capitalized }.joined(separator: " ")
        }
        return name
    }

    static func source(_ session: Session) -> String {
        if session.id.provider == .custom && (session.id.id.hasPrefix("job-") || session.id.id.hasPrefix("run-") ||
                                             session.work.taskLabel != nil) {
            return session.host?.title ?? "OrbitCue"
        }
        let provider = session.id.provider.title
        if session.id.provider == .codex, session.host == .chatgpt { return "Codex Desktop" }
        guard let host = session.host?.title, host != provider else { return provider }
        return provider + " · " + host
    }
}
