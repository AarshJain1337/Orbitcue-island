#if DEBUG
import AppKit
import OrbitCueCore
import SwiftUI

/// Renders the app's own views with synthetic data. Does not read the event store,
/// start a provider, capture the desktop, or require Screen Recording access.
@MainActor
enum PreviewRenderer {
    static func render(into folder: URL) throws {
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = AppModel()
        func save(_ name: String, height: CGFloat = 522, expanded: Bool = true, notched: Bool = true) throws {
            let banner = !expanded && model.cue != nil
            let panelWidth: CGFloat = notched ? 574 : 552
            let width: CGFloat = expanded ? panelWidth : banner ? 446 : 287
            model.layout = IslandLayout(width: banner ? 446 : panelWidth, height: height, notchHeight: notched ? 33 : 0,
                                        notchWidth: notched ? 179 : 0, collapsedWidth: notched ? 287 : 0)
            model.expanded = expanded
            model.revealed = expanded
            let bounds = NSRect(x: 0, y: 0, width: width, height: expanded || banner ? height : 33)
            let view = NSHostingView(rootView: IslandView(model: model, toggle: {}, close: {}))
            view.sizingOptions = []
            view.frame = bounds
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .clear
            window.isOpaque = false
            window.contentView = view
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            view.layoutSubtreeIfNeeded()
            guard let image = view.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw CocoaError(.coderInvalidValue)
            }
            view.cacheDisplay(in: bounds, to: image)
            guard let png = image.representation(using: .png, properties: [:]) else {
                throw CocoaError(.coderInvalidValue)
            }
            try publicPNG(png).write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
            window.close()
        }
        try save("welcome", height: 315)
        model.setDemo(true)
        try save("collapsed", expanded: false)
        try save("usage")
        try ChartVerification.run(model.summary, saving: folder)
        try save("history", height: 806)
        let now = Date()
        let old = now.addingTimeInterval(-19 * 3600)
        let expired = Limit(label: "5-hour window", used: 89, reset: now.addingTimeInterval(-15 * 3600), sampledAt: old)
        let week = Limit(label: "Weekly window", used: 65, reset: now.addingTimeInterval(2 * 86400))
        model.previewUsage(Usage(limits: [expired, week], date: old, plan: "Pro"), for: .claude)
        model.previewUsage(Usage(limits: [week], date: old, plan: "Business"), for: .codex)
        try save("quota-stale")
        model.previewUsage(Usage(limits: [expired, week], date: now, plan: "Pro"), for: .claude)
        try save("quota-partial")
        model.previewUsage(Usage(limits: [expired, week], date: now.addingTimeInterval(-16 * 3600), plan: "Pro"), for: .claude)
        let unknown = Limit(label: "Secondary window", used: 99.96, reset: nil)
        model.previewUsage(Usage(limits: [unknown], date: now, plan: "Business"), for: .codex)
        try save("quota-narrow", height: 489, notched: false)
        model.setDemo(true)
        model.selectedTab = .activity
        try save("sessions")
        model.selectedSession = model.waiting.first?.id
        try save("approval")
        model.previewLegacyApproval()
        try save("approval-legacy")
        model.setDemo(true)
        model.selectedTab = .activity
        model.selectedSession = model.waiting.first { $0.requests.first?.kind == .questions }?.id
        model.responses["demo-question/environment"] = "Staging"
        try save("question")
        model.selectedSession = model.running.first?.id
        try save("reply")
        model.selectedSession = nil
        model.navigate(.dev)
        try save("dev")
        for (page, name) in [(DevPage.changes, "changes"), (.clips, "clips"), (.servers, "servers"),
                             (.deployments, "deployments"), (.builds, "checks")] {
            model.dev.page = page
            try save(name)
        }
        if let item = model.dev.changes?.files.first {
            model.dev.inspect(item)
            try save("patch")
        }
        if let project = model.dev.project {
            model.dev.edit(project)
            try save("project")
            model.dev.edit(project, section: .deployments)
            try save("cloud")
        }
        model.beginPrompt(text: "Review the panel on smaller screens and add a regression test.")
        try save("prompt", height: 330)
        model.prompt = nil
        let completed = SessionKey(.claude, "sample-tests")
        if let sample = model.activity.sessions[completed] { model.dev.prepareCompletion(sample) }
        model.cue = IslandCue(target: .session(completed), provider: .claude, title: "storefront",
                              line: "Fixed discount rounding at checkout.", failed: false)
        try save("completion", height: 159, expanded: false)
        model.dismissCue()
        let failed = SessionKey(.custom, "sample-build")
        model.cue = IslandCue(target: .session(failed), provider: .custom, title: "OrbitCue",
                              line: "Cannot find 'panelHeight' in scope", failed: true)
        try save("failure", height: 159, expanded: false)
        model.dismissCue()
        if let current = SourceUpdates.Release(version: "0.3.0", build: "4"),
           let next = SourceUpdates.Release(version: "0.3.1", build: "5") {
            model.cue = .update(next, installed: current)
            try save("update", height: 159, expanded: false)
            try save("update-compact", height: 126, expanded: false, notched: false)
            model.dismissCue()
        }
        // Settings hide updates in the sample preview. Render the real controls
        // with private defaults and no network request.
        let suite = "dev.orbitcue.preview." + UUID().uuidString
        if let defaults = UserDefaults(suiteName: suite) {
            defer { defaults.removePersistentDomain(forName: suite) }
            let updates = AppUpdates(defaults: defaults, installed: SourceUpdates.Release(version: "0.3.2", build: "6")) {
                throw CocoaError(.featureUnsupported)
            }
            let bounds = NSRect(x: 0, y: 0, width: 524, height: 132)
            let view = NSHostingView(rootView: UpdateControls(updates: updates).foregroundStyle(Palette.primary)
                .preferredColorScheme(.dark).frame(width: bounds.width, height: bounds.height).background(.black))
            view.frame = bounds
            view.layoutSubtreeIfNeeded()
            guard let image = view.bitmapImageRepForCachingDisplay(in: bounds) else { throw CocoaError(.coderInvalidValue) }
            view.cacheDisplay(in: bounds, to: image)
            guard let png = image.representation(using: .png, properties: [:]) else { throw CocoaError(.coderInvalidValue) }
            try publicPNG(png).write(to: folder.appendingPathComponent("updates.png"), options: .atomic)
        }
        model.navigate(.activity)
        model.selectedSession = failed
        try save("rescue")
        model.selectedSession = nil
        model.selectedTab = .integrations
        try save("settings")
    }

    // Preserve image and transparency data verbatim. AppKit can add metadata
    // about the local color profile, screen or image creation environment.
    private static func publicPNG(_ data: Data) throws -> Data {
        let allowed = ["IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "sRGB", "cHRM", "cICP"]
        var result = Data(data.prefix(8))
        var cursor = 8
        while cursor + 12 <= data.count {
            let length = data[cursor..<(cursor + 4)].reduce(0) { $0 * 256 + Int($1) }
            let type = String(decoding: data[(cursor + 4)..<(cursor + 8)], as: UTF8.self)
            let end = cursor + 12 + length
            guard end <= data.count else { throw CocoaError(.fileReadCorruptFile) }
            if allowed.contains(type) { result.append(data[cursor..<end]) }
            if type == "IEND" { return result }
            cursor = end
        }
        throw CocoaError(.fileReadCorruptFile)
    }
}
#endif
