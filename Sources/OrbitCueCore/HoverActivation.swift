import CoreGraphics
import Foundation

public struct HoverActivation {
    public enum Action: Equatable { case open, close }

    private enum State { case closed, preview, pinned, suppressed }
    private var state: State = .closed
    private var transitionBegan: TimeInterval?

    public init() {}
    public var isPinned: Bool { state == .pinned }
    public static func isOverTrigger(_ point: CGPoint, island: CGRect, statusItem: CGRect) -> Bool {
        // CGRect.contains excludes maxY, the exact pixel where most people park
        // the pointer. Allow it on both the camera housing and menu-bar icon.
        [island, statusItem].contains(where: { rect in
            !rect.isEmpty && rect.insetBy(dx: -1, dy: -1).contains(point)
        })
    }

    public mutating func pin() {
        state = .pinned
        transitionBegan = nil
    }

    public mutating func dismiss(pointerInTrigger: Bool) {
        state = pointerInTrigger ? .suppressed : .closed
        transitionBegan = nil
    }

    public mutating func update(pointerInTrigger: Bool, pointerInPanel: Bool, time: TimeInterval) -> Action? {
        switch state {
        case .pinned:
            return nil
        case .suppressed:
            if !pointerInTrigger { state = .closed }
            return nil
        case .closed:
            guard pointerInTrigger else { transitionBegan = nil; return nil }
            let began = transitionBegan ?? time
            transitionBegan = began
            guard time - began >= 0.075 else { return nil }
            state = .preview
            transitionBegan = nil
            return .open
        case .preview:
            guard !pointerInTrigger, !pointerInPanel else { transitionBegan = nil; return nil }
            let began = transitionBegan ?? time
            transitionBegan = began
            guard time - began >= 0.26 else { return nil }
            state = .closed
            transitionBegan = nil
            return .close
        }
    }
}
