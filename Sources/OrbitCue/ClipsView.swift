import OrbitCueCore
import SwiftUI

private extension SavedClip.Kind {
    var symbol: String {
        switch self {
        case .prompt: "bubble.left"
        case .command: "terminal"
        case .snippet: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        }
    }
}

struct ClipsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hub: DeveloperHub
    @ViewState private var search = ""

    private var matches: [SavedClip] {
        if search.isEmpty { return hub.data.clips }
        return hub.data.clips.filter { item in
            [item.title, item.text, item.kind.rawValue].contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !hub.data.clips.isEmpty {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                    TextField("Search clips", text: $search).textFieldStyle(.plain)
                }.padding(10).surface(radius: 11)
            }
            ScrollView {
                VStack(spacing: 8) {
                    if hub.data.clips.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            CardTitle("Keep useful text close", "doc.on.clipboard")
                            Text("Save a command, prompt, link or snippet. Copy it later or use it as a draft for an agent.")
                                .font(.system(size: 12)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).surface(tint: Palette.codex)
                    } else if matches.isEmpty {
                        Text("No matching clips").foregroundStyle(Palette.secondary)
                    }
                    ForEach(matches) { clip in
                        HStack(spacing: 7) {
                            Button { hub.page = .editClip(clip) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: clip.kind.symbol).font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(Palette.codex).frame(width: 19)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(clip.displayTitle).font(.system(size: 12.5, weight: .semibold))
                                        Text(clip.title.isEmpty ? clip.kind.rawValue : clip.text)
                                            .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                                    }.lineLimit(1)
                                    Spacer(minLength: 1)
                                }.frame(minHeight: 38).contentShape(Rectangle())
                            }.buttonStyle(PressStyle()).help("View or edit clip")
                            IconAction(symbol: "bubble.left.and.text.bubble.right", label: "Use as a prompt", size: 12) {
                                model.beginPrompt(text: clip.text)
                            }
                            IconAction(symbol: "doc.on.doc", label: "Copy clip", size: 12) {
                                hub.copy(clip.text, note: "Clip copied.")
                            }.disabled(hub.demo)
                        }.padding(12).surface(radius: 13)
                    }
                    Text("Only text you save appears here. OrbitCue doesn’t monitor your clipboard.")
                        .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                }
            }.scrollBounceBehavior(.basedOnSize)
        }.dashboardPadding()
    }
}

struct ClipEditor: View {
    @ObservedObject var hub: DeveloperHub
    @ViewState private var clip: SavedClip
    @ViewState private var error: String?
    @ViewState private var deleting = false

    init(hub: DeveloperHub, clip: SavedClip) {
        self.hub = hub
        _clip = ViewState(initialValue: clip)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DevSegments(choices: SavedClip.Kind.allCases, selection: $clip.kind).disabled(hub.demo)
            TextField("Title (optional)", text: $clip.title).devField().surface(radius: 9).disabled(hub.demo)
            ZStack(alignment: .topLeading) {
                if clip.text.isEmpty {
                    Text("Type or paste text to save").foregroundStyle(Palette.secondary).padding(.leading, 5)
                }
                TextEditor(text: $clip.text).scrollContentBackground(.hidden)
                    .font(.system(size: 12.5, design: .monospaced)).disabled(hub.demo)
            }.padding(11).frame(minHeight: 60, maxHeight: .infinity).surface(radius: 11)
            let message = error ?? (!clip.text.isEmpty && !clip.isValid ? DeveloperError.invalidClip.localizedDescription : nil)
            Text(message ?? "Stored locally as plain text. Keep passwords and tokens out of clips.")
                .foregroundStyle(message == nil ? Palette.secondary : Palette.amber)
                .font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 7) {
                if deleting {
                    Text("Delete this clip?").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button("Keep") { deleting = false }.buttonStyle(IslandButton())
                    Button("Delete") { hub.removeClip(clip.id) }.buttonStyle(IslandButton(primary: true))
                } else {
                    if hub.data.clips.contains(where: { $0.id == clip.id }) {
                        IconAction(symbol: "trash", label: "Delete clip") { deleting = true }
                    }
                    if clip.text.isEmpty {
                        Button("Paste text") {
                            if let text = hub.clipboardText() { clip.text = text; error = nil }
                            else { error = "No plain text available, or the clipboard contains protected content." }
                        }.buttonStyle(IslandButton())
                    }
                    Spacer()
                    Button("Save clip") {
                        do {
                            clip.title = clip.title.trimmingCharacters(in: .whitespacesAndNewlines)
                            try hub.saveClip(clip)
                        } catch { self.error = error.localizedDescription }
                    }.buttonStyle(IslandButton(primary: true)).disabled(!clip.isValid).keyboardShortcut(.return, modifiers: .command)
                }
            }.disabled(hub.demo)
        }.dashboardPadding().onChange(of: clip) { _, _ in error = nil }
    }
}
