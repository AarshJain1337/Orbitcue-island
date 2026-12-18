import OrbitCueCore
import SwiftUI

struct DeveloperView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hub: DeveloperHub

    var body: some View {
        VStack(spacing: 8) {
            if hub.page == .overview { projectBar }
            else {
                HStack(spacing: 8) {
                    IconAction(symbol: "chevron.left", label: "Back in Dev") { back() }
                    Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 1)
                    if hub.page == .clips {
                        Button("Save text") {
                            hub.page = .editClip(SavedClip(title: "", text: "", kind: .snippet))
                        }.buttonStyle(IslandButton(primary: true)).disabled(hub.demo)
                    }
                    if [.changes, .deployments, .servers].contains(hub.page) {
                        IconAction(symbol: "arrow.clockwise", label: "Refresh Dev") { hub.refresh() }.disabled(hub.demo)
                    }
                }.padding(.horizontal, 16).frame(height: 32)
            }
            Group {
                switch hub.page {
                case .overview: overview
                case .project(let project): ProjectEditor(hub: hub, project: project).id(project.id)
                case .changes: ChangesView(hub: hub)
                case .patch(let item): PatchView(hub: hub, item: item)
                case .clips: ClipsView(model: model, hub: hub)
                case .editClip(let item): ClipEditor(hub: hub, clip: item).id(item.id)
                case .servers: ServerList(hub: hub)
                case .builds: ChecksView(model: model, hub: hub)
                case .deployments: DeploymentList(hub: hub)
                case .stop(let server): stopConfirmation(server)
                case .remove(let project): removal(project)
                }
            }.frame(maxHeight: .infinity, alignment: .top)
        }.onAppear { hub.tick(now: Date(), visible: true) }
    }

    private var title: String {
        switch hub.page {
        case .overview: "Dev"
        case .project(let p): hub.data.projects.contains(where: { $0.id == p.id }) ? "Project settings" : "Add project"
        case .changes: "Changes · " + (hub.project?.name ?? "Project")
        case .patch(let item): item.path
        case .clips: "Saved clips"
        case .editClip: "Save a clip"
        case .servers: "Localhost"
        case .builds: "Builds & checks"
        case .deployments: "Deployments"
        case .stop: "Stop server"
        case .remove: "Remove project"
        }
    }

    private func back() {
        switch hub.page {
        case .patch: hub.page = .changes
        case .editClip: hub.page = .clips
        case .stop: hub.page = .servers
        case .remove(let project): hub.page = .project(project)
        default: hub.overview()
        }
    }

    private var projectBar: some View {
        HStack(spacing: 7) {
            if let project = hub.project {
                Menu {
                    ForEach(hub.data.projects) { entry in
                        Button { hub.select(entry) } label: {
                            if entry.id == project.id { Label(entry.name, systemImage: "checkmark") }
                            else { Text(entry.name) }
                        }
                    }
                    if !hub.demo {
                        Divider()
                        Button("Add project…") { hub.chooseFolder() }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").font(.system(size: 13)).foregroundStyle(Palette.codex)
                        Text(project.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").foregroundStyle(Palette.secondary).font(.system(size: 10, weight: .bold))
                    }.frame(height: 32).contentShape(Rectangle())
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(PressStyle()).accessibilityLabel("Switch project")
                Spacer(minLength: 2)
                Button { hub.launch(project, sessions: model.sessions, openSession: model.openSource) } label: {
                    Label("Launch", systemImage: "arrow.up.right")
                }.buttonStyle(IslandButton(primary: true)).disabled(hub.demo)
                    .help("Open the editor and configured tools for " + project.name)
                IconAction(symbol: "slider.horizontal.3", label: "Project settings") { hub.page = .project(project) }
            } else {
                Button { hub.chooseFolder() } label: { Label("Add project", systemImage: "folder.badge.plus") }
                    .buttonStyle(IslandButton(primary: true))
                Spacer()
            }
            IconAction(symbol: "doc.on.clipboard", label: "Saved clips") { hub.page = .clips }
            IconAction(symbol: "arrow.clockwise", label: "Refresh Dev") { hub.refresh() }.disabled(hub.demo)
        }.padding(.horizontal, 17).frame(height: 34)
    }

    private var overview: some View {
        ScrollView {
            VStack(spacing: 9) {
                if let error = hub.setupError { Text(error).foregroundStyle(Palette.amber) }
                if !hub.conflicts.isEmpty { ConflictCard(model: model, conflicts: hub.conflicts) }
                if hub.project != nil {
                    HStack(spacing: 9) {
                        GitTile(hub: hub)
                        ChecksTile(model: model, hub: hub)
                    }
                } else {
                    Button { hub.chooseFolder() } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Pick up a project").font(.system(size: 17, weight: .semibold))
                            Text("Choose a folder to see its Git changes, run a check and launch your tools.")
                                .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(15).surface(tint: Palette.codex).contentShape(Rectangle())
                    }.buttonStyle(PressStyle())
                }
                ServersCard(hub: hub)
                if hub.project?.hasTracking == true {
                    DeploymentsCard(hub: hub)
                } else if let project = hub.project {
                    DevLink(title: "Deployments", symbol: "cloud", detail: "Connect GitHub Actions or Vercel") {
                        hub.edit(project, section: .deployments)
                    }
                }
                DevLink(title: "Saved clips", symbol: "doc.on.clipboard",
                        detail: hub.data.clips.isEmpty ? "Save a command, snippet or prompt" : "\(hub.data.clips.count) saved") {
                    hub.page = .clips
                }
                if hub.project == nil {
                    DevLink(title: "Watch a command", symbol: "terminal", detail: "See failures from your terminal") {
                        hub.page = .builds
                    }
                }
            }.dashboardPadding()
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func stopConfirmation(_ server: LocalServer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle("Stop " + server.name + " on port \(server.port)?", "stop.circle")
            Text("Process \(server.pid) will receive a termination signal. This also closes its other ports.")
                .font(.system(size: 12)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            Text(server.folder).font(.system(size: 11.5, design: .monospaced)).lineLimit(3).truncationMode(.middle)
            HStack {
                Spacer()
                Button("Cancel") { hub.page = .servers }.buttonStyle(IslandButton())
                Button("Stop process") { hub.confirmStop(server) }.buttonStyle(IslandButton(primary: true))
                    .disabled(hub.demo)
            }
        }.padding(15).surface(tint: Palette.red).dashboardPadding()
    }

    private func removal(_ project: DeveloperProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle("Remove \(project.name) from OrbitCue?", "folder.badge.minus")
            Text("This clears the saved launcher and its deployment tokens. Your project files stay in place.")
                .font(.system(size: 12)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { back() }.buttonStyle(IslandButton())
                Button("Remove project") { hub.removeProject(project) }.buttonStyle(IslandButton(primary: true))
                    .disabled(hub.demo)
            }
        }.padding(15).surface(tint: Palette.red).dashboardPadding()
    }
}

struct DevLink: View {
    let title: String
    let symbol: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                CardTitle(title, symbol)
                Spacer(minLength: 4)
                Text(detail).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.secondary)
            }.padding(13).surface(radius: 14).contentShape(Rectangle())
        }.buttonStyle(PressStyle())
    }
}

struct ConflictCard: View {
    @ObservedObject var model: AppModel
    let conflicts: [EditConflict]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            CardTitle("Overlapping edits", "exclamationmark.triangle.fill")
            ForEach(conflicts) { conflict in
                HStack(spacing: 6) {
                    Text((conflict.path as NSString).lastPathComponent)
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                        .help(conflict.path)
                    Spacer()
                    ForEach(conflict.sessions, id: \.self) { id in
                        Button(id.provider.title + " · " + String(id.id.suffix(4))) {
                            model.navigate(.activity)
                            model.selectedSession = id
                        }.buttonStyle(IslandButton())
                    }
                }
            }
        }.padding(12).surface(tint: Palette.amber)
    }
}
