import OrbitCueCore
import SwiftUI

struct ServersCard: View {
    @ObservedObject var hub: DeveloperHub
    var body: some View {
        VStack(spacing: 8) {
            Button { hub.page = .servers } label: {
                HStack(spacing: 6) {
                    CardTitle("Localhost", "network")
                    Spacer()
                    Text(hub.visibleServers.isEmpty ? "Find a port" : "\(hub.visibleServers.count) listening")
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.secondary)
                    .frame(minHeight: 20).contentShape(Rectangle())
            }.buttonStyle(PressStyle())
            if let error = hub.serverError { Text(error).font(.system(size: 12)).foregroundStyle(Palette.amber) }
            else if hub.visibleServers.isEmpty {
                HStack {
                    Text(hub.scanning ? "Checking ports…" : "No development servers found.")
                        .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    Spacer()
                }
            }
            ForEach(hub.visibleServers.prefix(3)) { server in
                ServerRow(hub: hub, server: server)
            }
            ServerControl(hub: hub)
        }.padding(13).surface()
    }
}

private struct ServerControl: View {
    @ObservedObject var hub: DeveloperHub
    var body: some View {
        if let project = hub.project, let owner = hub.portConflict(for: project) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("Port \(String(owner.port)) is in use by \(owner.name) · PID \(String(owner.pid))")
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if hub.page != .servers {
                    Button("Inspect") { hub.page = .servers }.buttonStyle(IslandButton())
                }
            }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.amber)
        } else if let project = hub.project, !project.server.isEmpty, !hub.demo {
            let key = DeveloperHub.JobKey(projectID: project.id, type: .server)
            let managed = hub.jobs[key]
            if managed == nil || !hub.servers.contains(where: { hub.owner(of: $0) == key }) {
                HStack(spacing: 6) {
                    Image(systemName: "terminal").foregroundStyle(Palette.quiet)
                    Text(managed?.command ?? project.server).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let managed {
                        Text(managed.stopping ? "Stopping" : "Starting").font(.system(size: 11)).foregroundStyle(Palette.amber)
                        Button("Stop") { hub.stopJob(key) }.buttonStyle(IslandButton()).disabled(managed.stopping)
                    } else if hub.preview(for: project.folder) == nil {
                        Button("Start server") { hub.startJob(project, type: .server) }.buttonStyle(IslandButton())
                    } else {
                        Text("Already listening").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    }
                }.padding(.top, 2)
            }
        }
    }
}

private struct ServerRow: View {
    @ObservedObject var hub: DeveloperHub
    let server: LocalServer
    var detailed = false

    var body: some View {
        let job = hub.owner(of: server)
        let stopping = job.flatMap { hub.jobs[$0] }?.stopping == true
        let project = hub.data.projects.first { $0.folder == server.folder }
        let name = project?.name ?? (server.folder as NSString).lastPathComponent
        return HStack(spacing: 7) {
            Circle().fill(stopping ? Palette.amber : Palette.mint).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty || name == "/" ? server.name : name)
                    .font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                if detailed {
                    Text(server.name + " · PID \(server.pid)" + (job == nil ? "" : " · Managed"))
                        .font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
                }
            }.help(server.folder)
            Spacer(minLength: 3)
            if !detailed {
                Text(server.name).font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1).foregroundStyle(Palette.secondary)
            }
            Text(":\(String(server.port))").font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.codex).frame(minWidth: 55, alignment: .trailing)
            HStack(spacing: 5) {
                IconAction(symbol: "arrow.up.right", label: "Open localhost port \(server.port)", size: 11) {
                    hub.open(server)
                }
                IconAction(symbol: "doc.on.doc", label: "Copy local URL", size: 11) {
                    hub.copy(server.address, note: "Local URL copied.")
                }
                if let job {
                    IconAction(symbol: "arrow.clockwise", label: "Restart managed server", size: 11) {
                        hub.stopJob(job, restart: true)
                    }.disabled(stopping)
                }
                if job != nil || server.isDeveloperTool {
                    IconAction(symbol: "stop.fill", label: "Stop server on port \(server.port)", size: 9) {
                        hub.page = .stop(server)
                    }.disabled(stopping)
                }
            }.disabled(hub.demo)
        }.frame(minHeight: detailed ? 42 : 29)
    }
}

struct ServerList: View {
    @ObservedObject var hub: DeveloperHub
    @ViewState private var search = ""
    private var matches: [LocalServer] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return hub.visibleServers }
        return hub.servers.filter { entry in
            if let port = Int(query.replacingOccurrences(of: ":", with: "")) { return port == entry.port }
            return entry.name.localizedCaseInsensitiveContains(query) || entry.folder.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                TextField("Find a port, process or folder", text: $search).textFieldStyle(.plain)
            }.padding(10).surface(radius: 11)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if matches.isEmpty {
                        Text(hub.serverError ?? (search.isEmpty ? "No development servers found." : "No matching listener for this user."))
                            .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    }
                    ForEach(matches) { server in
                        ServerRow(hub: hub, server: server, detailed: true).padding(.horizontal, 11)
                            .padding(.vertical, 5).surface(radius: 12)
                    }
                    ServerControl(hub: hub)
                    Text("Search by port to identify other listeners owned by your Mac account. Restart is available for servers you start here.")
                        .font(.system(size: 11.5)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.scrollBounceBehavior(.basedOnSize)
        }.dashboardPadding()
    }
}
