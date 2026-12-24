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
    private let hotkey = PromptHotKey()
    private var lastPromptShortcut = -Double.infinity
    private var triggerFrame = NSRect.zero
    private var targetFrame = NSRect.zero
    private var instanceLock: Int32 = -1
    private var ending = false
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
        model.requestFocus = { [weak self] in self?.openPanel() }
        model.start(demo: demo)
        hotkey.onPress = { [weak self] in self?.activatePromptShortcut() }
        model.dev.$shortcut.removeDuplicates().sink { [weak self] choice in
            guard let self else { return }
            self.model.dev.shortcutError = !self.hotkey.register(choice)
        }.store(in: &sinks)
        model.$cue.combineLatest(model.$prompt).dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.position() }
        }.store(in: &sinks)
        if demo || CommandLine.arguments.contains("--show") || model.needsSetup { openPanel() }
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.dev.hasJobs else { return .terminateNow }
        guard !ending else { return .terminateLater }
        let alert = NSAlert()
        alert.messageText = "Stop active tasks and quit?"
        alert.informativeText = "OrbitCue will stop the servers and checks it started. Other processes will keep running."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Stop and quit")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        ending = true
        model.dev.finishJobs()
        Task { @MainActor in
            for _ in 0..<80 where self.model.dev.hasJobs {
                try? await Task.sleep(for: .milliseconds(50))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkey.stop()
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
            guard let self, !self.model.dev.pickingFolder else { return event }
            if !self.model.dev.shortcutError, self.model.dev.shortcut.matches(event) {
                if !event.isARepeat { self.activatePromptShortcut() }
                return nil
            }
            guard self.model.expanded else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.closePanel()
                return nil
            }
            if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                switch event.charactersIgnoringModifiers {
                case "1": self.model.navigate(.usage)
                case "2": self.model.navigate(.activity)
                case "3": self.model.navigate(.dev)
                case "k": self.showPrompt()
                case ",": self.model.navigate(.integrations)
                case "r":
                    if self.model.selectedTab == .dev { self.model.dev.refresh() }
                    else { self.model.refreshUsage() }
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
                guard let self, self.model.expanded, !self.model.dev.pickingFolder else { return }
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
            add("Dev", #selector(showDev), to: menu)
            add("Quick prompt", #selector(showPrompt), to: menu)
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

    @objc private func showUsage() { model.navigate(.usage); openPanel() }
    @objc private func showActivity() { model.navigate(.activity); openPanel() }
    @objc private func showDev() { model.navigate(.dev); openPanel() }
    @objc private func showIntegrations() { model.navigate(.integrations); openPanel() }
    private func activatePromptShortcut() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPromptShortcut > 0.15 else { return }
        lastPromptShortcut = now
        showPrompt()
    }

    @objc private func showPrompt() {
        guard !model.dev.pickingFolder else { return }
        if model.prompt != nil, model.expanded { closePanel() }
        else { model.beginPrompt() }
    }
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
        model.dismissCue()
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
        if model.cue != nil && !model.expanded {
            let point = NSEvent.mouseLocation
            model.cueHovered = isOverTrigger(point) || isOverPanel(point)
            return
        }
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
            self.model.parkPrompt()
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
        let banner = model.cue != nil && !model.expanded
        let width = min(banner ? max(446, gap + 190) : max(cutout ? 574 : 552, gap + 390), screen.visibleFrame.width - 24)
        let baseHeight: CGFloat
        if banner { baseHeight = 126 }
        else if let prompt = model.prompt { baseHeight = prompt.isDiagnostic ? 375 : 270 }
        else if model.needsSetup && model.selectedTab == .usage { baseHeight = 282 }
        else { baseHeight = 462 }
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
        let showBody = model.expanded || model.cue != nil
        guard showBody || cutout else { panel.orderOut(nil); return }
        let panelWidth = showBody ? layout.width : layout.collapsedWidth
        let panelHeight = showBody ? layout.height : layout.notchHeight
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
                let point = NSPoint(x: x + model.layout.shoulder, y: model.layout.height - top - y)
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
            try click(199, 25, expected: .dev)
            func devClick(_ x: CGFloat, _ y: CGFloat, _ expected: DevPage, line: Int = #line) throws {
                try click(x, y, expected: .dev)
                guard model.dev.page == expected else {
                    fputs("Dev control failed on line \(line), notch \(notched)\n", stderr)
                    throw CocoaError(.coderInvalidValue)
                }
            }
            guard let project = model.dev.project, let file = model.dev.changes?.files.first else {
                throw CocoaError(.coderInvalidValue)
            }
            try devClick(455, 67, .project(project))
            try devClick(32, 66, .overview)
            try devClick(488, 67, .clips)
            try devClick(32, 66, .overview)
            try devClick(131, 135, .changes)
            try devClick(123, 163, .patch(file))
            try devClick(32, 66, .changes)
            try devClick(32, 66, .overview)
            try devClick(370, 125, .builds)
            try devClick(32, 66, .overview)
            try devClick(86, 215, .servers)
            try devClick(32, 66, .overview)
            try devClick(86, 342, .deployments)
            try devClick(32, 66, .overview)
            print("Dev overview, project settings, saved clips, patch, checks, ports and deployments passed")
            try click(485, 25, expected: .integrations)
            try click(54, 25, expected: .dev)
            try click(446, 25, expected: .dev)
            guard model.prompt != nil else { throw CocoaError(.coderInvalidValue) }
            try click(54, 25, expected: .dev)
            guard model.prompt == nil else { throw CocoaError(.coderInvalidValue) }
            try click(48, 25, expected: .usage)
            guard let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                               context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                               isARepeat: false, keyCode: 49) else { throw CocoaError(.coderInvalidValue) }
            NSApp.sendEvent(space)
            settle()
            guard model.prompt != nil else { throw CocoaError(.coderInvalidValue) }
            try click(54, 25, expected: .usage)
            guard model.prompt == nil else { throw CocoaError(.coderInvalidValue) }
            print("First click, Sessions, Usage, Dev, prompt, settings and back passed with notch height \(Int(top))")
            model.previewLegacyApproval()
            settle()
            guard let legacy = model.selectedSession else { throw CocoaError(.coderInvalidValue) }
            try click(478, 255, expected: .activity)
            guard model.selectedSession == legacy else { throw CocoaError(.coderInvalidValue) }
            try click(393, 255, expected: .activity)
            guard model.selectedSession == nil else { throw CocoaError(.coderInvalidValue) }
            model.setDemo(true)
            model.selectedTab = .activity
            model.selectedSession = legacy
            settle()
            try click(478, 318, expected: .activity)
            guard model.selectedSession == nil else { throw CocoaError(.coderInvalidValue) }
            print("Sample approval, missing-command lockout and decline passed")
            model.setDemo(true)
            guard let installed = SourceUpdates.Release(version: "0.3.0", build: "4"),
                  let version = SourceUpdates.Release(version: "0.3.1", build: "5") else {
                throw CocoaError(.coderInvalidValue)
            }
            model.expanded = false
            model.layout = IslandLayout(width: 446, height: 126 + top, notchHeight: top,
                                        notchWidth: notched ? 179 : 0, collapsedWidth: notched ? 287 : 0)
            model.cue = .update(version, installed: installed)
            position()
            settle()
            try click(223, 89, expected: .usage)
            guard model.cue == nil else { throw CocoaError(.coderInvalidValue) }
            model.cue = .update(version, installed: installed)
            settle()
            try click(355, 89, expected: .integrations)
            guard model.cue == nil else { throw CocoaError(.coderInvalidValue) }
            print("Remind tomorrow and Review update passed")
            model.setDemo(true)
        }
        panel.orderOut(nil)
        try ChartVerification.run(model.summary)
    }
    #endif
}

MainActor.assumeIsolated {
    signal(SIGPIPE, SIG_IGN)
    let application = NSApplication.shared
    #if DEBUG
    if CommandLine.arguments.dropFirst().elementsEqual(["--check-prompt-key"]) {
        do { try PromptHotKey.checkDelivery() }
        catch { fputs("Prompt shortcut check failed. \(error)\n", stderr); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.dropFirst().elementsEqual(["--check-developer"]) {
        NSApp.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await DeveloperVerification.run(); exit(0) }
            catch { fputs("Developer verification failed. \(error)\n", stderr); exit(1) }
        }
        RunLoop.main.run()
        exit(1)
    }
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
