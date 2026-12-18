import OrbitCueCore
import SwiftUI

private extension Session {
    var checkLabel: String {
        if let tests = work.tests { return tests.label }
        switch phase {
        case .running: return "Running"
        case .interrupted: return "Stopped"
        case .failed: return detail ?? "Failed"
        case .finished: return "Passed"
        default: return "Waiting"
        }
    }

    var checkColor: Color {
        if let tests = work.tests { return tests.success ? Palette.mint : Palette.red }
        switch phase {
        case .failed: return Palette.red
        case .finished: return Palette.mint
        case .running: return Palette.codex
        default: return Palette.secondary
        }
    }
}

@MainActor
private func results(_ model: AppModel, project: DeveloperProject?) -> [Session] {
    model.sessions.filter { row in
        guard row.work.taskLabel != nil || row.work.tests != nil else { return false }
        guard let project else { return true }
        return row.directory == project.folder
    }.sorted { $0.updated > $1.updated }
}

struct ChecksTile: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hub: DeveloperHub

    var body: some View {
        if let project = hub.project {
            let key = DeveloperHub.JobKey(projectID: project.id, type: .checks)
            let latest = results(model, project: project).first
            let active = hub.jobs[key]
            VStack(alignment: .leading, spacing: 3) {
                Button { hub.page = .builds } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            CardTitle("Checks", "checklist")
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.quiet)
                        }
                        Text(active?.command ?? (project.checks.isEmpty ? latest?.work.taskLabel ?? "Set a command" : project.checks))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced)).truncationMode(.middle)
                    }.contentShape(Rectangle())
                }.buttonStyle(PressStyle())
                HStack(spacing: 5) {
                    Button { hub.page = .builds } label: {
                        let status = active == nil ? (latest?.checkLabel ?? "No results yet") :
                            active?.stopping == true ? "Stopping…" : "Running…"
                        Text(status).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(active == nil ? latest?.checkColor ?? Palette.secondary : Palette.codex)
                            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(PressStyle())
                    if let active {
                        Button("Stop") { hub.stopJob(key) }.buttonStyle(IslandButton()).disabled(active.stopping)
                    } else if project.checks.isEmpty {
                        Button("Set up") { hub.edit(project, section: .commands) }.buttonStyle(IslandButton())
                    } else {
                        Button("Run") { hub.startJob(project, type: .checks) }.buttonStyle(IslandButton()).disabled(hub.demo)
                            .help("Run " + project.checks + " in " + project.folder)
                    }
                }
            }.lineLimit(1).frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .topLeading)
                .padding(13).surface(tint: latest?.checkColor ?? Palette.mint)
        }
    }
}

struct ChecksView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hub: DeveloperHub

    var body: some View {
        let history = results(model, project: hub.project)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let project = hub.project {
                    command(project)
                }
                if let latest = history.first, let diagnostic = latest.work.diagnostic, let folder = latest.directory {
                    ReportActions(model: model, diagnostic: diagnostic, folder: folder)
                }
                if !history.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        CardTitle("Recent checks", "clock").padding(.bottom, 3)
                        ForEach(history.prefix(8)) { session in
                            Button {
                                model.navigate(.activity)
                                model.selectedSession = session.id
                            } label: {
                                HStack(spacing: 8) {
                                    ProviderIcon(provider: session.id.provider, size: 14)
                                    Text(session.work.taskLabel ?? session.title ?? session.project)
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(session.checkLabel).foregroundStyle(session.checkColor).lineLimit(1)
                                    Text(session.updated, style: .time).foregroundStyle(Palette.secondary)
                                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Palette.secondary)
                                }.font(.system(size: 12, weight: .medium)).frame(minHeight: 26).contentShape(Rectangle())
                            }.buttonStyle(SessionRowStyle())
                        }
                    }.padding(13).surface()
                }
                VStack(alignment: .leading, spacing: 9) {
                    CardTitle("Watch a terminal command", "terminal")
                    Text("Run this example in your project. Replace swift test with your own command. OrbitCue shows its exit status and a short error excerpt when it fails.")
                        .font(.system(size: 12)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text("orbitcue-bridge run -- swift test").font(.system(size: 11.5, design: .monospaced)).lineLimit(1)
                        Spacer()
                        Button("Copy command") {
                            hub.copy(Integration.quote(model.bridge.path) + " run -- swift test", note: "Command copied.")
                        }.buttonStyle(IslandButton()).disabled(hub.demo)
                    }
                }.padding(13).surface()
            }.dashboardPadding()
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func command(_ project: DeveloperProject) -> some View {
        let key = DeveloperHub.JobKey(projectID: project.id, type: .checks)
        let active = hub.jobs[key]
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                CardTitle(project.name, "checklist")
                Spacer()
                    Button(project.checks.isEmpty ? "Set command" : "Edit") { hub.edit(project, section: .commands) }
                    .buttonStyle(IslandButton())
                if let active {
                    Button(active.stopping ? "Stopping…" : "Stop") { hub.stopJob(key) }
                        .buttonStyle(IslandButton()).disabled(active.stopping)
                } else if !project.checks.isEmpty {
                    Button("Run checks") { hub.startJob(project, type: .checks) }.buttonStyle(IslandButton(primary: true))
                        .disabled(hub.demo)
                }
            }
            if !project.checks.isEmpty || active != nil {
                Text(active?.command ?? project.checks).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            } else {
                Text("Save your test or build command to run it here.").foregroundStyle(Palette.secondary)
            }
        }.padding(13).surface(tint: Palette.codex)
    }
}
