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
        func save(_ name: String, height: CGFloat = 522, expanded: Bool = true) throws {
            let width: CGFloat = expanded ? 574 : 287
            model.layout = IslandLayout(width: 574, height: height, notchHeight: 33, notchWidth: 179, collapsedWidth: 287)
            model.expanded = expanded
            model.revealed = expanded
            let bounds = NSRect(x: 0, y: 0, width: width, height: expanded ? height : 33)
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
        try save("welcome", height: 288)
        model.setDemo(true)
        try save("collapsed", expanded: false)
        try save("usage")
        try save("history", height: 806)
        model.selectedTab = .activity
        try save("sessions")
        model.selectedSession = model.waiting.first?.id
        try save("approval")
        model.selectedSession = model.waiting.first { $0.requests.first?.kind == .questions }?.id
        model.responses["demo-question/environment"] = "Staging"
        try save("question")
        model.selectedSession = model.running.first?.id
        try save("reply")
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
