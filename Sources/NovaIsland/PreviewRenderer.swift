#if DEBUG
import AppKit
import NovaCore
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
        func save(_ name: String, height: CGFloat = 486, expanded: Bool = true) throws {
            let width: CGFloat = expanded ? 574 : 287
            model.layout = IslandLayout(width: 574, height: height, notchHeight: 32, notchWidth: 179, collapsedWidth: 287)
            model.expanded = expanded
            model.revealed = expanded
            let bounds = NSRect(x: 0, y: 0, width: width, height: expanded ? height : 32)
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
            try png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
            window.close()
        }
        try save("welcome", height: 252)
        model.setDemo(true)
        try save("collapsed", expanded: false)
        try save("usage")
        try save("history", height: 770)
        model.selectedTab = .activity
        try save("sessions")
        model.selectedSession = model.waiting.first?.id
        try save("approval")
        model.selectedSession = model.running.first?.id
        try save("reply")
        model.selectedSession = nil
        model.selectedTab = .integrations
        try save("settings")
    }
}
#endif
