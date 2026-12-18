import OrbitCueCore
import SwiftUI

enum ProjectSection: String, CaseIterable {
    case launch = "Launch", commands = "Commands", deployments = "Deployments"
}

struct DevSegments<Option: Hashable & RawRepresentable>: View where Option.RawValue == String {
    let choices: [Option]
    @Binding var selection: Option

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.self) { choice in
                Button { selection = choice } label: {
                    Text(choice.rawValue).font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).foregroundStyle(choice == selection ? Color.white : Palette.secondary)
                        .frame(maxWidth: .infinity, minHeight: 27)
                        .background(choice == selection ? Color(white: 0.21) : Color.clear, in: Capsule())
                        .contentShape(Rectangle())
                }.buttonStyle(PressStyle()).accessibilityAddTraits(choice == selection ? .isSelected : [])
            }
        }.padding(3).background(Color(white: 0.08), in: Capsule())
    }
}

extension View {
    func devField() -> some View {
        textFieldStyle(.plain).font(.system(size: 12.5))
            .padding(.horizontal, 10).frame(height: 32)
            .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.rule, lineWidth: 0.7).allowsHitTesting(false) }
    }
}

struct ProjectEditor: View {
    @ObservedObject var hub: DeveloperHub
    @ViewState private var project: DeveloperProject
    @ViewState private var port: String
    @ViewState private var section: ProjectSection
    @ViewState private var tokens: [IntegrationService: String] = [:]
    @ViewState private var clear = Set<IntegrationService>()
    @ViewState private var error: String?

    init(hub: DeveloperHub, project: DeveloperProject) {
        self.hub = hub
        _project = ViewState(initialValue: project)
        _port = ViewState(initialValue: project.serverPort.map(String.init) ?? "")
        _section = ViewState(initialValue: hub.projectSection)
    }

    private var saved: Bool { hub.data.projects.contains { $0.id == project.id } }

    var body: some View {
        VStack(spacing: 10) {
            DevSegments(choices: ProjectSection.allCases, selection: $section)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch section {
                    case .launch: launch
                    case .commands: commands
                    case .deployments: deployments
                    }
                }.font(.system(size: 12)).toggleStyle(.checkbox)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(hub.demo)
            }.scrollBounceBehavior(.basedOnSize)
            if let error {
                Text(error).foregroundStyle(Palette.amber).font(.system(size: 11.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 7) {
                if saved {
                    Button("Remove…") { hub.page = .remove(project) }.buttonStyle(IslandButton()).disabled(hub.demo)
                }
                Spacer(minLength: 0)
                Button("Cancel") { hub.overview() }.buttonStyle(IslandButton())
                Button("Save project") { save() }.buttonStyle(IslandButton(primary: true))
                    .disabled(hub.demo).keyboardShortcut(.return, modifiers: .command)
            }
        }.dashboardPadding()
            .onDisappear { hub.projectSection = .launch }
    }

    private var launch: some View {
        VStack(alignment: .leading, spacing: 11) {
            CardTitle("Project folder", "folder")
            Text(project.folder).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            TextField("Display name (optional)", text: $project.label).devField()
            Divider()
            HStack {
                CardTitle("Open with", "macwindow")
                Spacer()
                Picker("Editor", selection: $project.editor) {
                    ForEach(DeveloperProject.Editor.allCases, id: \.self) { editor in
                        Text(editor.rawValue).tag(editor)
                    }
                }.labelsHidden().frame(width: 133)
            }
            Toggle("Open Terminal in this folder", isOn: $project.openTerminal)
            Toggle("Open the most recent agent session", isOn: $project.openAgent)
            if project.openAgent {
                Toggle("Open one session per connected tool",
                       isOn: Binding(get: { project.launchEachAgent == true }, set: { project.launchEachAgent = $0 }))
                    .padding(.leading, 20)
            }
            if project.server.isEmpty {
                Button("Add a server or check command  ›") { section = .commands }
                    .buttonStyle(.plain).foregroundStyle(Palette.codex)
            } else {
                Toggle("Start the server on Launch", isOn: $project.launchServer)
            }
        }.padding(14).surface()
    }

    private var commands: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle("Development server", "network")
            HStack(spacing: 8) {
                TextField("npm run dev", text: $project.server).devField()
                TextField("Port (optional)", text: $port).devField().frame(width: 125)
            }
            Text("Set the expected port to check for conflicts. Your command sets the actual port.")
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Start this server when I click Launch", isOn: $project.launchServer)
                .disabled(project.server.isEmpty)
            Divider()
            CardTitle("Build or test", "checklist")
            TextField("swift test", text: $project.checks).devField()
            Text("Enter a program and arguments, without pipes or redirects. Only run commands you trust. Saving doesn’t start them.")
                .font(.system(size: 11.5)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(14).surface()
    }

    @ViewBuilder private var deployments: some View {
        Text("Optional read access. Tokens stay in your Mac’s Keychain. Clear a project identifier to disconnect and remove its token.")
            .foregroundStyle(Palette.secondary).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 8) {
            CardTitle("GitHub Actions", "gearshape.2")
            TextField("owner/repository", text: $project.github).devField()
            token(.github, placeholder: "Read token for private repositories")
        }.padding(12).surface()
        VStack(alignment: .leading, spacing: 8) {
            CardTitle("Vercel", "triangle.fill")
            HStack {
                TextField("Project name or ID", text: $project.vercel).devField()
                TextField("Team ID (optional)", text: $project.team).devField()
            }
            token(.vercel, placeholder: "Required read token")
        }.padding(12).surface()
    }

    private func token(_ service: IntegrationService, placeholder: String) -> some View {
        let old = hub.data.projects.first { $0.id == project.id }
        let existing = (service == .github ? old?.github : old?.vercel)?.isEmpty == false
        return HStack(spacing: 6) {
            SecureField(existing ? "Leave blank to keep token" : placeholder,
                        text: Binding(get: { tokens[service] ?? "" }, set: { tokens[service] = $0 }))
                .devField().disabled(clear.contains(service))
            if existing {
                Toggle("Clear token", isOn: Binding(get: { clear.contains(service) }, set: { remove in
                    if remove { clear.insert(service); tokens.removeValue(forKey: service) }
                    else { clear.remove(service) }
                }))
            }
        }
    }

    private func save() {
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        project.label = trim(project.label)
        project.checks = trim(project.checks)
        project.server = trim(project.server)
        let value = trim(port)
        project.serverPort = value.isEmpty ? nil : Int(value)
        if !value.isEmpty && !(1...65535).contains(project.serverPort ?? 0) {
            section = .commands
            error = DeveloperError.invalidPort.localizedDescription
            return
        }
        project.github = trim(project.github)
        project.vercel = trim(project.vercel)
        project.team = project.vercel.isEmpty ? "" : trim(project.team)
        if project.server.isEmpty { project.launchServer = false }
        do {
            try hub.saveProject(project, credentials: tokens, clear: clear)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
