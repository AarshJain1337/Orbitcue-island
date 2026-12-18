import OrbitCueCore
import SwiftUI

struct CompletionBanner: View {
    @ObservedObject var model: AppModel
    let cue: IslandCue

    private var session: Session? {
        guard case .session(let id) = cue.target else { return nil }
        return model.activity.sessions[id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                if let provider = cue.provider, provider != .custom { ProviderIcon(provider: provider, size: 15) }
                else {
                    Image(systemName: cue.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(cue.failed ? Palette.amber : Palette.mint)
                }
                Text(cue.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if let session {
                    Text(session.phase == .failed ? "Failed" : cue.failed ? "Checks failed" : "Completed")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(cue.failed ? Palette.amber : Palette.mint)
                }
                IconAction(symbol: "xmark", label: "Dismiss alert", size: 10) { model.dismissCue() }
            }
            Button { model.showCue(cue) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(cue.line).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).truncationMode(.tail)
                    if let session {
                        let details = [session.work.fileLabel, session.work.tests?.label, session.work.diagnostic?.location?.label]
                            .compactMap { $0 }
                        if !details.isEmpty {
                            HStack(spacing: 9) {
                                Text(details.joined(separator: "  ·  ")).font(.system(size: 11.5))
                                    .lineLimit(1).foregroundStyle(Palette.secondary)
                                if let diff = model.dev.completionDelta {
                                    Text("Git").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondary)
                                    LineDelta(added: diff.added, removed: diff.removed)
                                        .help("Tracked changes against HEAD in these files, including any other edits")
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(PressStyle())
            HStack(spacing: 7) {
                Button(cue.failed ? "Review" : "Details") { model.showCue(cue) }
                    .buttonStyle(IslandButton(primary: true))
                if let session, let issue = session.work.diagnostic, let folder = session.directory {
                    if let point = issue.location {
                        Button("Open file") {
                            model.dismissCue()
                            model.dev.openFile(point.path, root: folder, at: point.line, column: point.column)
                        }.buttonStyle(IslandButton()).disabled(model.showDemo)
                    }
                    RescueButtons(model: model, diagnostic: issue, folder: folder, compact: true)
                } else if let session {
                    if let folder = session.directory {
                        if !session.work.files.isEmpty {
                            Button("Changes") { model.dismissCue(); model.reviewChanges(for: folder) }.buttonStyle(IslandButton())
                        }
                        if let server = model.dev.preview(for: folder) {
                            Button("Preview") { model.dev.open(server); model.dismissCue() }.buttonStyle(IslandButton())
                        }
                    }
                    if model.canMessage(session) {
                        Button("Reply") { model.beginPrompt(target: session.id) }.buttonStyle(IslandButton())
                    }
                }
            }
        }
        .padding(.horizontal, 17)
        .padding(.bottom, 7)
        .frame(maxHeight: .infinity)
    }
}

struct ReportActions: View {
    @ObservedObject var model: AppModel
    let diagnostic: Diagnostic
    let folder: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                CardTitle("Error rescue", "wrench.and.screwdriver")
                Spacer()
                IconAction(symbol: "doc.on.doc", label: "Copy redacted error") {
                    model.dev.copy(diagnostic.draft, note: "Diagnostic copied.")
                }.disabled(model.showDemo)
            }
            if let point = diagnostic.location {
                Button {
                    model.dev.openFile(point.path, root: folder, at: point.line, column: point.column)
                } label: {
                    Label(point.label, systemImage: "arrow.up.right.square")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(Palette.codex)
                }.buttonStyle(PressStyle()).help("Open source location").disabled(model.showDemo)
            }
            Text(diagnostic.excerpt).font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            HStack(spacing: 7) {
                Text("Review before sending").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                Spacer()
                RescueButtons(model: model, diagnostic: diagnostic, folder: folder)
            }
        }.padding(12).surface(tint: Palette.red, radius: 14)
    }
}

private struct RescueButtons: View {
    @ObservedObject var model: AppModel
    let diagnostic: Diagnostic
    let folder: String
    var compact = false

    var body: some View {
        ForEach([Provider.claude, .codex], id: \.self) { provider in
            Button {
                model.beginPrompt(text: diagnostic.draft, folder: folder, provider: provider, diagnostic: true)
            } label: {
                HStack(spacing: 5) {
                    if !compact { ProviderIcon(provider: provider, size: 13) }
                    Text(provider == .claude ? "Ask Claude" : "Ask Codex")
                }
            }.buttonStyle(IslandButton()).help("Open a draft for review")
        }
    }
}

struct TurnInspector: View {
    @ObservedObject var model: AppModel
    let session: Session
    @ViewState private var expanded = false

    var body: some View {
        let work = session.work
        if let folder = session.directory {
            if let issue = work.diagnostic {
                ReportActions(model: model, diagnostic: issue, folder: folder)
            }
            if !work.files.isEmpty || work.tests != nil || work.taskLabel != nil ||
                (work.summary != nil && session.reply == nil) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        CardTitle(work.taskLabel == nil ? "Turn details" : "Watched command", "checklist")
                        Spacer()
                        if let tests = work.tests {
                            Text(tests.label).font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(tests.success ? Palette.mint : Palette.red)
                        }
                    }
                    if let command = work.taskLabel {
                        Text(command).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let summary = work.summary, session.reply == nil {
                        Text(summary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let label = work.fileLabel {
                        Button { expanded.toggle() } label: {
                            HStack {
                                Text(label).font(.system(size: 12, weight: .medium))
                                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10))
                            }.frame(minHeight: 23).contentShape(Rectangle())
                        }.buttonStyle(PressStyle())
                        if expanded {
                            ForEach(work.files, id: \.self) { file in
                                Button { model.dev.openFile(file, root: folder) } label: {
                                    Label(file, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(PressStyle()).font(.system(size: 11.5))
                                    .foregroundStyle(Palette.secondary).disabled(model.showDemo)
                            }
                        }
                    }
                    HStack(spacing: 7) {
                        Button("Review Git changes") { model.reviewChanges(for: folder) }.buttonStyle(IslandButton())
                        if let server = model.dev.preview(for: folder) {
                            Button("Preview") { model.dev.open(server) }.buttonStyle(IslandButton()).disabled(model.showDemo)
                        }
                        Spacer()
                        if !model.dev.data.projects.contains(where: { $0.folder == folder }) && !model.showDemo {
                            Button("Save project") { model.navigate(.dev); model.dev.editFolder(folder) }
                                .buttonStyle(IslandButton())
                        }
                    }
                }.padding(12).surface(radius: 14)
            }
        }
    }
}
