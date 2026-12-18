import AppKit
import Carbon
import OrbitCueCore
import SwiftUI

enum PromptShortcut: String, CaseIterable {
    case optionSpace = "⌥ Space"
    case controlOptionSpace = "⌃⌥ Space"
    case commandShiftSpace = "⇧⌘ Space"
    case off = "Off"

    var modifiers: UInt32 {
        switch self {
        case .optionSpace: UInt32(optionKey)
        case .controlOptionSpace: UInt32(controlKey | optionKey)
        case .commandShiftSpace: UInt32(shiftKey | cmdKey)
        case .off: 0
        }
    }

    func matches(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == kVK_Space else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch self {
        case .optionSpace: return flags == .option
        case .controlOptionSpace: return flags == [.control, .option]
        case .commandShiftSpace: return flags == [.command, .shift]
        case .off: return false
        }
    }
}

/// Register a single system hotkey without reading the user's key stream.
@MainActor
final class PromptHotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?

    func register(_ shortcut: PromptShortcut) -> Bool {
        stop()
        guard shortcut != .off else { return true }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == 0x4f524254, key.id == 1 else { return OSStatus(eventNotHandledErr) }
            let hotkey = Unmanaged<PromptHotKey>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in hotkey.onPress?() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        let key = EventHotKeyID(signature: 0x4f524254, id: 1)
        guard RegisterEventHotKey(UInt32(kVK_Space), shortcut.modifiers, key, target, 0, &reference) == noErr else {
            stop()
            return false
        }
        return true
    }

    func stop() {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
        reference = nil
        handler = nil
    }

    #if DEBUG
    /// Send a Carbon event directly to our application target. No global
    /// keyboard event, accessibility permission or other app is involved.
    static func checkDelivery() throws {
        let hotkey = PromptHotKey()
        var delivered = 0
        hotkey.onPress = { delivered += 1 }
        guard hotkey.register(.optionSpace) else {
            fputs("Option Space is in use. Quit other OrbitCue instances before this check.\n", stderr)
            throw CocoaError(.featureUnsupported)
        }
        defer { hotkey.stop() }
        func send(_ id: UInt32) throws {
            var result: EventRef?
            guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0,
                              &result) == noErr, let event = result else { throw CocoaError(.coderInvalidValue) }
            defer { ReleaseEvent(event) }
            var key = EventHotKeyID(signature: 0x4f524254, id: id)
            guard SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    MemoryLayout<EventHotKeyID>.size, &key) == noErr else { throw CocoaError(.coderInvalidValue) }
            SendEventToEventTarget(event, GetApplicationEventTarget())
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        }
        try send(2)
        guard delivered == 0 else { throw CocoaError(.coderInvalidValue) }
        try send(1)
        guard delivered == 1 else { throw CocoaError(.coderInvalidValue) }
        _ = hotkey.register(.off)
        try send(1)
        guard delivered == 1 else { throw CocoaError(.coderInvalidValue) }
        print("Option Space registration, application hotkey dispatch, identity check and unregister passed")
    }
    #endif
}

@MainActor
final class PromptDraft: ObservableObject, Identifiable {
    let id = UUID()
    let folder: String?
    let provider: Provider?
    let isDiagnostic: Bool
    @Published var text: String
    @Published var destination: SessionKey?

    init(text: String, destination: SessionKey?, folder: String?, provider: Provider?, diagnostic: Bool) {
        self.text = text
        self.destination = destination
        self.folder = folder
        self.provider = provider
        self.isDiagnostic = diagnostic
    }

    func accepts(_ session: Session) -> Bool {
        if let provider, provider != session.id.provider { return false }
        guard let folder else { return true }
        guard let dir = session.directory else { return false }
        return dir == folder || URL(fileURLWithPath: dir).resolvingSymlinksInPath().path ==
            URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
    }
}

struct QuickPromptView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var draft: PromptDraft
    @FocusState private var focused: Bool
    var candidates: [Session] { model.destinations(for: draft) }
    var selected: Session? { candidates.first { $0.id == draft.destination } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let selected { ProviderIcon(provider: selected.id.provider, size: 18) }
                Menu {
                    ForEach(candidates) { session in
                        Button {
                            draft.destination = session.id
                            focused = true
                        } label: {
                            let name = label(session)
                            if session.id == draft.destination { Label(name, systemImage: "checkmark") }
                            else { Text(name) }
                        }
                    }
                } label: {
                    HStack {
                        Text(selected.map(label) ?? (candidates.isEmpty ? "No connected session" : "Choose a session"))
                            .lineLimit(1).truncationMode(.middle).font(.system(size: 13, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }.frame(minHeight: 28).contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(PressStyle()).menuIndicator(.hidden)
                    .disabled(candidates.isEmpty)
                Spacer(minLength: 0)
                if selected != nil {
                    Text(selected?.phase == .running ? "In progress" : "Ready")
                        .foregroundStyle(Palette.mint).font(.system(size: 11, weight: .semibold))
                }
                projectActions
            }
            if draft.isDiagnostic {
                Label("Review this excerpt before sending. Redaction can miss sensitive text.",
                      systemImage: "eye").foregroundStyle(Palette.amber).font(.system(size: 11.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ZStack(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text("What should the agent do?").foregroundStyle(Palette.secondary)
                        .padding(.leading, 5).padding(.top, 1)
                }
                TextEditor(text: $draft.text)
                    .font(.system(size: 13, design: draft.isDiagnostic ? .monospaced : .default))
                    .scrollContentBackground(.hidden).focused($focused)
            }
            .padding(11).frame(minHeight: 72, maxHeight: .infinity).surface(radius: 13)
            if candidates.isEmpty {
                HStack(spacing: 8) {
                    Text(draft.folder == nil ? "Open a shared Codex chat or a Claude terminal channel." :
                            "No matching live session for this project. Copy the draft or connect an agent.")
                        .foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Connect") { model.navigate(.integrations) }.buttonStyle(IslandButton())
                }.font(.system(size: 11.5))
            }
            HStack {
                Button("Copy") { model.dev.copy(draft.text, note: "Draft copied.") }
                    .buttonStyle(IslandButton()).disabled(draft.text.isEmpty || model.showDemo)
                Spacer()
                let tooLong = draft.text.utf8.count > 12_000
                Text(tooLong ? "12 KB maximum" : "⌘ Return")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(tooLong ? Palette.red : Palette.secondary)
                Button("Send") { model.sendPrompt(draft) }
                    .buttonStyle(IslandButton(primary: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(selected == nil || tooLong || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.dashboardPadding()
            .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func label(_ session: Session) -> String {
        let detail = session.title ?? String(session.id.id.suffix(6))
        return session.id.provider.title + " · " + session.project + " · " + detail
    }

    private var projectActions: some View {
        Menu {
            Button("Open Dev") { model.navigate(.dev); model.dev.overview() }
            Button("Saved clips") { model.navigate(.dev); model.dev.page = .clips }
            if let folder = draft.folder ?? selected?.directory {
                Button("Review changes in " + (folder as NSString).lastPathComponent) {
                    model.reviewChanges(for: folder)
                }
            }
            if !model.dev.data.projects.isEmpty {
                Divider()
                ForEach(model.dev.data.projects) { project in
                    Menu(project.name) {
                        Button("Launch project") {
                            model.dev.launch(project, sessions: model.sessions, openSession: model.openSource)
                        }.disabled(model.showDemo)
                        Button("Review Git changes") { model.reviewChanges(for: project.folder) }
                        if !project.checks.isEmpty {
                            Button("Run checks · " + project.checks) {
                                model.dev.startJob(project, type: .checks)
                            }.disabled(model.showDemo || model.dev.jobs[.init(projectID: project.id, type: .checks)] != nil)
                        }
                        Button("Localhost") {
                            model.navigate(.dev)
                            model.dev.select(project)
                            model.dev.page = .servers
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "folder").font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28).background(.white.opacity(0.1), in: Circle())
                .contentShape(Rectangle())
        }.menuIndicator(.hidden).menuStyle(.button).buttonStyle(PressStyle()).fixedSize()
            .accessibilityLabel("Project actions").help("Project actions")
    }
}
