import OrbitCueCore
import SwiftUI

private extension Deployment.Phase {
    var color: Color {
        switch self {
        case .ready, .passed: Palette.mint
        case .failed: Palette.red
        case .waiting, .queued: Palette.amber
        case .running: Palette.codex
        default: Palette.secondary
        }
    }
}

private extension DeveloperProject {
    var services: [IntegrationService] {
        IntegrationService.allCases.filter { $0 == .github ? !github.isEmpty : !vercel.isEmpty }
    }
}

private struct RunStatus: View {
    let phase: Deployment.Phase
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(phase.color).frame(width: 6, height: 6)
            Text(phase.rawValue).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(phase.color)
        }.fixedSize()
    }
}

struct DeploymentsCard: View {
    @ObservedObject var hub: DeveloperHub
    var body: some View {
        Button { hub.page = .deployments } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    CardTitle("Deployments", "cloud")
                    Spacer()
                    if hub.feedBusy { Text("Refreshing…").font(.system(size: 11)) }
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }.foregroundStyle(Palette.secondary)
                ForEach(hub.project?.services ?? []) { service in
                    HStack(spacing: 8) {
                        Text(service.rawValue).font(.system(size: 12, weight: .medium))
                        if hub.feedErrors[service] != nil {
                            Spacer()
                            Text("Check connection").foregroundStyle(Palette.amber)
                        } else if let row = hub.feeds[service]?.first {
                            Text(row.branch ?? row.title).foregroundStyle(Palette.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 3)
                            RunStatus(phase: row.phase)
                        } else {
                            Spacer()
                            Text(hub.feedBusy ? "Checking…" : "No runs").foregroundStyle(Palette.secondary)
                        }
                    }.font(.system(size: 11.5))
                }
            }.padding(13).surface().contentShape(Rectangle())
        }.buttonStyle(PressStyle())
    }
}

struct DeploymentList: View {
    @ObservedObject var hub: DeveloperHub
    var body: some View {
        if let project = hub.project {
            ScrollView {
                VStack(spacing: 10) {
                    HStack {
                        Text(project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Spacer()
                        if hub.feedBusy { Text("Checking…").foregroundStyle(Palette.secondary) }
                        else if let date = hub.feedDate {
                            Text("Checked \(date, style: .time)").foregroundStyle(Palette.secondary)
                        }
                        Button("Settings") { hub.edit(project, section: .deployments) }.buttonStyle(IslandButton())
                    }.font(.system(size: 11.5))
                    ForEach(project.services) { service in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                CardTitle(service.rawValue, service == .github ? "gearshape.2" : "triangle.fill")
                                Spacer()
                                Text(service == .github ? project.github : project.vercel)
                                    .font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(1)
                            }
                            if let error = hub.feedErrors[service] {
                                Text(error).font(.system(size: 12)).foregroundStyle(Palette.amber)
                            } else if let rows = hub.feeds[service], !rows.isEmpty {
                                ForEach(rows) { entry in
                                    Link(destination: entry.link) {
                                        HStack(spacing: 8) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(entry.title).font(.system(size: 12.5, weight: .medium))
                                                if let branch = entry.branch {
                                                    Text(branch).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                                                }
                                            }.lineLimit(1).truncationMode(.middle)
                                            Spacer(minLength: 2)
                                            if let timestamp = entry.timestamp {
                                                Text(timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                                                    .font(.system(size: 11)).foregroundStyle(Palette.secondary).fixedSize()
                                            }
                                            RunStatus(phase: entry.phase)
                                            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .medium))
                                        }.frame(minHeight: 35).contentShape(Rectangle())
                                    }.buttonStyle(SessionRowStyle()).disabled(hub.demo)
                                }
                            } else {
                                Text(hub.feedBusy ? "Checking…" : "No runs yet").foregroundStyle(Palette.secondary)
                            }
                        }.padding(13).surface()
                    }
                    Text("The last five runs from each service. Select a run to open its details.")
                        .font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                }.dashboardPadding()
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
}
