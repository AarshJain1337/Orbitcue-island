#if DEBUG
import AppKit
import OrbitCueCore
import SwiftUI

/// Drives the real charts with sample data, using mouse events and the same
/// accessibility tree that VoiceOver reads. Nothing appears on screen.
@MainActor
enum ChartVerification {
    private struct Failure: Error, CustomStringConvertible { let description: String }

    /// SwiftUI's nodes answer the accessibility methods without declaring the protocol.
    private struct Element {
        let node: AnyObject
        var label: String { (node.accessibilityLabel?() ?? nil) ?? "" }
        var frame: NSRect { node.accessibilityFrame?() ?? .zero }
        var selected: Bool { node.isAccessibilitySelected?() ?? false }
        func press() -> Bool { node.accessibilityPerformPress?() ?? false }
    }

    static func run(_ summary: UsageSummary, saving folder: URL? = nil) throws {
        let size = NSSize(width: 522, height: 330)
        let view = IslandHostingView(rootView: VStack(spacing: 9) {
            TrendCard(summary: summary, tokens: true, focus: .automatic)
            ActivityMap(summary: summary)
        }.padding(9).frame(width: size.width, height: size.height, alignment: .top).background(.black)
            .foregroundStyle(Palette.primary).preferredColorScheme(.dark))
        let window = IslandPanel(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFrontRegardless()
        defer { window.close() }
        func settle() {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        }
        func days() -> [Element] {
            var found: [Element] = []
            func visit(_ node: AnyObject) {
                let element = Element(node: node)
                if element.label.contains(" total, Claude ") { found.append(element) }
                for child in (node.accessibilityChildren?() ?? nil) ?? [] { visit(child as AnyObject) }
            }
            visit(view)
            return found
        }
        func require(_ condition: Bool, _ reason: String) throws {
            guard condition else { throw Failure(description: reason) }
        }
        func click(_ element: Element) {
            let point = window.convertPoint(fromScreen: NSPoint(x: element.frame.midX, y: element.frame.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                  clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                    window.sendEvent(event)
                }
            }
            settle()
        }
        // SwiftUI builds its tree once an assistive app announces itself.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        settle()
        let count = summary.days.count
        try require(days().count == count + summary.weeks.count, "Expected every day once, found \(days().count)")
        for (name, first, last) in [("chart", 0, count - 1), ("activity grid", count, count + summary.weeks.count - 1)] {
            func selected() -> [Int] {
                days().enumerated().filter { (first...last).contains($0.offset) && $0.element.selected }.map(\.offset)
            }
            try require(days()[first...last].allSatisfy { $0.label.contains(", Codex ") }, "\(name) provider split")
            try require(selected().isEmpty, "\(name) starts clear")
            click(days()[last - 3])
            try require(selected() == [last - 3], "\(name) click selects, got \(selected())")
            click(days()[last - 5])
            try require(selected() == [last - 5], "\(name) click moves the selection")
            click(days()[last - 5])
            try require(selected().isEmpty, "\(name) second click clears")
            try require(days()[last - 3].press(), "\(name) offers a press action")
            settle()
            try require(selected() == [last - 3], "\(name) press selects")
        }
        if let folder, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("chart-selection.png"))
        }
        for index in [count - 4, days().count - 4] {
            _ = days()[index].press()
            settle()
        }
        try require(!days().contains { $0.selected }, "Press clears")
        // Forced focus stands in for the Keyboard navigation setting. Reaching
        // the chart with Tab still needs a check by hand.
        func press(_ code: UInt16, _ text: String) {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: text, charactersIgnoringModifiers: text,
                                            isARepeat: false, keyCode: code) { window.sendEvent(event) }
            settle()
        }
        func chartSelection() -> [Int] { days().prefix(count).enumerated().filter { $0.element.selected }.map(\.offset) }
        window.makeKey()
        settle()
        press(48, "\t")
        press(123, "\u{F702}")
        try require(chartSelection() == [count - 1], "Arrow key starts at today, got \(chartSelection())")
        press(123, "\u{F702}")
        try require(chartSelection() == [count - 2], "Left arrow moves back")
        press(124, "\u{F703}")
        try require(chartSelection() == [count - 1], "Right arrow moves forward")
        press(49, " ")
        try require(chartSelection().isEmpty, "Space clears")
        print("Chart and activity grid clicks, provider labels, selection, press actions and arrow keys passed")
    }
}
#endif
