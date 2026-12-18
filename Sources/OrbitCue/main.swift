import AppKit
import Combine
import Darwin
import OrbitCueCore
import QuartzCore
import SwiftUI

final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var statusItem: NSStatusItem?
    private var panel: IslandPanel?
    private var mouseMonitor: Any?
    private var localMonitor: Any?
    private var sinks: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?
    private var pointerTimer: Timer?
    private var hover = HoverActivation()
    private var triggerFrame = NSRect.zero
    private var targetFrame = NSRect.zero
    private var instanceLock: Int32 = -1
    private var closing: Task<Void, Never>?
    private var demo: Bool { CommandLine.arguments.contains("--demo") }
    #if DEBUG
    private var testAnchor: CGPoint?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try model.store.prepare()
            let path = model.store.root.appendingPathComponent("instance.lock").path
            instanceLock = Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard instanceLock != -1, flock(instanceLock, LOCK_EX | LOCK_NB) == 0 else {
                NSApp.terminate(nil)
                return
            }
        } catch {
            // The app can still show its local storage error.
        }
        NSApp.setActivationPolicy(.accessory)
        configureEditMenu()
        createStatusItem()
        createPanel()
        model.start(demo: demo)
        if demo || CommandLine.arguments.contains("--show") || model.installed.isEmpty { openPanel() }
        else { position() }
        let timer = Timer(timeInterval: 1.0 / 40, target: self, selector: #selector(checkPointer), userInfo: nil, repeats: true)
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.position() }
        }
        model.$activity.sink { [weak self] _ in
            Task { @MainActor in
                self?.updateStatusItem()
                if self?.model.installed.isEmpty == true { self?.position() }
            }
        }.store(in: &sinks)
        model.$selectedTab.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.position() }
        }.store(in: &sinks)
        model.$showDemo.combineLatest(model.$installed).dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.position() }
        }.store(in: &sinks)
        updateStatusItem()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPanel()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
        pointerTimer?.invalidate()
        if instanceLock != -1 { Darwin.close(instanceLock) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    private func configureEditMenu() {
        let menu = NSMenu()
        let edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Edit")
        for (title, action, key) in [
            ("Cut", #selector(NSText.cut(_:)), "x"),
            ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste(_:)), "v"),
            ("Select All", #selector(NSText.selectAll(_:)), "a")
        ] {
            submenu.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        edit.submenu = submenu
        menu.addItem(edit)
        NSApp.mainMenu = menu
    }

    private func createStatusItem() {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.target = self
        status.button?.action = #selector(statusClicked(_:))
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = status
    }

    private func createPanel() {
        let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.animationBehavior = .none
        let view = IslandHostingView(rootView: IslandView(model: model, toggle: { [weak self] in self?.toggle() },
                                                       close: { [weak self] in self?.closePanel() }))
        view.sizingOptions = []
        panel.contentView = view
        self.panel = panel
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            guard let self, self.model.expanded else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.closePanel()
                return nil
            }
            if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                switch event.charactersIgnoringModifiers {
                case "1": self.model.selectedSession = nil; self.model.selectedTab = .usage
                case "2": self.model.selectedSession = nil; self.model.selectedTab = .activity
                case ",": self.model.selectedSession = nil; self.model.selectedTab = .integrations
                case "r": self.model.refreshUsage()
                default: return event
                }
                return nil
            }
            if event.type != .keyDown {
                if event.window === self.panel {
                    self.hover.pin()
                    if self.panel?.isKeyWindow == false { self.panel?.makeKey() }
                } else if event.window !== self.statusItem?.button?.window, event.window?.level == .normal {
                    self.closePanel()
                }
            }
            return event
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor in
                guard let self, self.model.expanded else { return }
                if !self.isOverPanel(point) && !self.isOverTrigger(point) {
                    self.closePanel()
                }
            }
        }
    }

    private func updateStatusItem() {
        let count = model.waiting.count
        let icon = NSImage(systemSymbolName: count > 0 ? "smallcircle.filled.circle" : "capsule",
                           accessibilityDescription: "OrbitCue")
        icon?.isTemplate = true
        statusItem?.button?.image = icon
        statusItem?.button?.imagePosition = .imageLeading
        statusItem?.button?.title = count > 0 ? " " + String(count) : ""
        statusItem?.button?.toolTip = count == 1 ? "1 coding session needs you" :
            count > 1 ? "\(count) coding sessions need you" : "OrbitCue"
    }

    @objc private func statusClicked(_ sender: Any?) {
        if NSApp.currentEvent?.type == .rightMouseUp, let button = statusItem?.button {
            let menu = NSMenu()
            add("Usage", #selector(showUsage), to: menu)
            add("Sessions", #selector(showActivity), to: menu)
            add("Integrations", #selector(showIntegrations), to: menu)
            add(model.showDemo ? "Exit sample activity" : "View sample activity", #selector(toggleDemo), to: menu)
            menu.addItem(.separator())
            let quit = NSMenuItem(title: "Quit OrbitCue", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            quit.target = NSApp
            menu.addItem(quit)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        } else {
            if model.expanded && hover.isPinned { closePanel() } else { openPanel() }
        }
    }

    private func add(_ title: String, _ action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func showUsage() { model.selectedSession = nil; model.selectedTab = .usage; openPanel() }
    @objc private func showActivity() { model.selectedSession = nil; model.selectedTab = .activity; openPanel() }
    @objc private func showIntegrations() { model.selectedSession = nil; model.selectedTab = .integrations; openPanel() }
    @objc private func toggleDemo() { model.setDemo(!model.showDemo); openPanel() }

    private func toggle() { model.expanded ? closePanel() : openPanel() }

    private func openPanel() {
        hover.pin()
        revealPanel()
        panel?.makeKeyAndOrderFront(nil)
    }

    private func revealPanel() {
        closing?.cancel()
        closing = nil
        panel?.ignoresMouseEvents = false
        model.expanded = true
        position()
        panel?.orderFrontRegardless()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { model.revealed = true }
        else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.closing == nil, self.model.expanded else { return }
                withAnimation(.smooth(duration: 0.18)) { self.model.revealed = true }
            }
        }
    }

    @objc private func checkPointer() {
        guard model.hoverEnabled, !hover.isPinned else { return }
        updatePointer(at: NSEvent.mouseLocation, time: ProcessInfo.processInfo.systemUptime)
    }

    private func updatePointer(at point: CGPoint, time: TimeInterval) {
        let overTrigger = isOverTrigger(point)
        let overPanel = model.expanded && isOverPanel(point)
        switch hover.update(pointerInTrigger: overTrigger, pointerInPanel: overPanel, time: time) {
        case .open:
            revealPanel()
        case .close:
            closePanel()
        case nil:
            break
        }
    }

    private func isOverTrigger(_ point: NSPoint) -> Bool {
        var item = NSRect.zero
        if let button = statusItem?.button, let window = button.window {
            item = window.convertToScreen(button.convert(button.bounds, to: nil))
        }
        return HoverActivation.isOverTrigger(point, island: triggerFrame, statusItem: item)
    }

    private func isOverPanel(_ point: NSPoint) -> Bool {
        var body = targetFrame
        body.size.height = max(0, body.height - model.layout.notchHeight)
        return body.insetBy(dx: -8, dy: -10).contains(point)
    }

    private func closePanel() {
        guard closing == nil, model.expanded else { return }
        hover.dismiss(pointerInTrigger: isOverTrigger(NSEvent.mouseLocation))
        panel?.resignKey()
        panel?.ignoresMouseEvents = true
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(animate ? .easeInOut(duration: 0.15) : nil) { model.revealed = false }
        closing = Task { [weak self] in
            if animate {
                do { try await Task.sleep(for: .milliseconds(155)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.model.expanded = false
            self.model.selectedSession = nil
            self.model.leaveIntegrations()
            self.position()
            self.panel?.ignoresMouseEvents = false
            self.closing = nil
        }
    }

    private func position() {
        #if DEBUG
        if let testAnchor {
            place(model.layout, center: testAnchor.x, top: testAnchor.y)
            return
        }
        #endif
        guard panel != nil, let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ??
                statusItem?.button?.window?.screen ?? NSScreen.main else { return }
        let cutout = screen.safeAreaInsets.top > 0 && screen.auxiliaryTopLeftArea != nil && screen.auxiliaryTopRightArea != nil
        let notch = cutout ? max(screen.safeAreaInsets.top, NSStatusBar.system.thickness,
                                 min(48, screen.frame.maxY - screen.visibleFrame.maxY)) : 0
        let gap = cutout ? max(170, (screen.auxiliaryTopRightArea?.minX ?? 0) - (screen.auxiliaryTopLeftArea?.maxX ?? 0)) : 0
        let collapsed = cutout ? gap + 108 : 0
        let width = min(max(cutout ? 574 : 552, gap + 390), screen.visibleFrame.width - 24)
        let baseHeight: CGFloat = model.needsSetup && model.selectedTab == .usage ? 255 : 462
        let height = min(baseHeight + notch + (model.showDemo ? 27 : 0), screen.visibleFrame.height - 16)
        let layout = IslandLayout(width: width, height: height, notchHeight: cutout ? notch : 0,
                                  notchWidth: gap, collapsedWidth: collapsed)
        let top = cutout ? screen.frame.maxY : screen.visibleFrame.maxY - 8
        let iconCenter = statusItem?.button?.window?.frame.midX ?? screen.visibleFrame.maxX
        let center = cutout ? ((screen.auxiliaryTopLeftArea?.maxX ?? screen.frame.midX) +
                               (screen.auxiliaryTopRightArea?.minX ?? screen.frame.midX)) / 2
            : max(screen.visibleFrame.minX + width / 2 + 12, min(iconCenter, screen.visibleFrame.maxX - width / 2 - 12))
        place(layout, center: center, top: top)
    }

    private func place(_ layout: IslandLayout, center: CGFloat, top: CGFloat) {
        guard let panel else { return }
        if model.layout != layout { model.layout = layout }
        let cutout = layout.notchHeight > 0
        triggerFrame = cutout
            ? NSRect(x: center - layout.collapsedWidth / 2, y: top - layout.notchHeight - 6,
                     width: layout.collapsedWidth, height: layout.notchHeight + 6)
            : .zero
        guard model.expanded || cutout else { panel.orderOut(nil); return }
        let panelWidth = model.expanded ? layout.width : layout.collapsedWidth
        let panelHeight = model.expanded ? layout.height : layout.notchHeight
        let frame = NSRect(x: center - panelWidth / 2, y: top - panelHeight, width: panelWidth, height: panelHeight)
        guard frame != targetFrame || !panel.isVisible else { return }
        targetFrame = frame
        panel.setFrame(frame, display: true)
        if !model.expanded { panel.orderFrontRegardless() }
    }

    #if DEBUG
    /// Exercise actual SwiftUI button hit regions via the app's own panel.
    /// No global event posting, input permissions, or provider connections.
    func testPanel() throws {
        NSApp.setActivationPolicy(.prohibited)
        createPanel()
        guard let panel else { throw CocoaError(.coderInvalidValue) }
        model.setDemo(true)
        for notched in [true, false] {
            let top: CGFloat = notched ? 33 : 0
            let width: CGFloat = notched ? 574 : 552
            let height: CGFloat = 489 + top
            model.layout = IslandLayout(width: width, height: height, notchHeight: top,
                                        notchWidth: notched ? 179 : 0, collapsedWidth: notched ? 287 : 0)
            let anchor = CGPoint(x: -10000, y: -10000)
            testAnchor = anchor
            func settle(_ interval: TimeInterval = 0.08) {
                panel.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(interval))
            }
            hover = HoverActivation()
            model.expanded = false
            model.revealed = false
            position()
            if notched {
                let inside = CGPoint(x: anchor.x + 200, y: anchor.y - 53)
                let outside = CGPoint(x: anchor.x + width, y: anchor.y - 100)
                for cycle in 0..<3 {
                    let start = Double(cycle)
                    updatePointer(at: anchor, time: start)
                    updatePointer(at: anchor, time: start + 0.09)
                    settle(0.21)
                    guard model.expanded, model.revealed, !hover.isPinned, !panel.ignoresMouseEvents,
                          panel.frame.height == height else { throw CocoaError(.coderInvalidValue) }
                    updatePointer(at: outside, time: start + 0.12)
                    updatePointer(at: inside, time: start + 0.32)
                    updatePointer(at: inside, time: start + 0.46)
                    guard model.revealed else { throw CocoaError(.coderInvalidValue) }
                    if cycle < 2 {
                        updatePointer(at: outside, time: start + 0.5)
                        updatePointer(at: outside, time: start + 0.8)
                        guard !model.revealed else { throw CocoaError(.coderInvalidValue) }
                        if cycle == 0 {
                            settle(0.19)
                            guard !model.expanded, panel.frame.height == top else { throw CocoaError(.coderInvalidValue) }
                        }
                        // Cycle two deliberately re-enters before close completes.
                    }
                }
                print("Top-edge dwell, crossing, dismissal and rapid hover re-entry passed")
            } else {
                revealPanel()
                settle(0.21)
            }
            func click(_ x: CGFloat, _ y: CGFloat, expected tab: IslandTab, line: UInt = #line) throws {
                let point = NSPoint(x: x + model.layout.shoulder, y: height - top - y)
                let stamp = ProcessInfo.processInfo.systemUptime
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: stamp,
                                       windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                                       clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                }
                NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
                NSApp.sendEvent(mouse(.leftMouseDown))
                if let release = NSApp.nextEvent(matching: .leftMouseUp, until: .now, inMode: .default, dequeue: true) {
                    NSApp.sendEvent(release)
                }
                settle()
                guard model.selectedTab == tab, hover.isPinned else {
                    fputs("Panel check \(line) expected \(tab), got \(model.selectedTab), notch \(notched)\n", stderr)
                    throw CocoaError(.coderInvalidValue)
                }
            }
            try click(129, 25, expected: .activity)
            try click(485, 25, expected: .integrations)
            try click(59, 25, expected: .activity)
            try click(48, 25, expected: .usage)
            try click(485, 25, expected: .integrations)
            try click(45, 25, expected: .usage)
            try click(111, 16, expected: .activity)
            try click(474, 17, expected: .integrations)
            try click(26, 25, expected: .activity)
            try click(73, 32, expected: .usage)
            print("First click, Sessions, Usage, settings and back passed with notch height \(Int(top))")
        }
        panel.orderOut(nil)
    }
    #endif
}

MainActor.assumeIsolated {
    signal(SIGPIPE, SIG_IGN)
    let application = NSApplication.shared
    #if DEBUG
    if CommandLine.arguments.dropFirst().elementsEqual(["--check-panel"]) {
        let tester = AppDelegate()
        do { try tester.testPanel() }
        catch { fputs("Panel check failed. \(error)\n", stderr); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--render-previews" {
        do { try PreviewRenderer.render(into: URL(fileURLWithPath: CommandLine.arguments[2])) }
        catch { fputs("Preview export failed. \(error)\n", stderr); exit(1) }
        exit(0)
    }
    #endif
    let delegate = AppDelegate()
    application.delegate = delegate
    application.run()
}
