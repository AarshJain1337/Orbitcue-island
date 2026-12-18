import OrbitCueCore
import SwiftUI

struct LineDelta: View {
    let added: Int
    let removed: Int
    var body: some View {
        HStack(spacing: 7) {
            Text("+\(added)").foregroundStyle(Palette.mint)
            Text("−\(removed)").foregroundStyle(Palette.red)
        }.font(.system(size: 12, weight: .semibold)).monospacedDigit().fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(added) insertions, \(removed) deletions")
    }
}

struct GitTile: View {
    @ObservedObject var hub: DeveloperHub
    var body: some View {
        Button { hub.page = .changes } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    CardTitle("Changes", "arrow.triangle.branch")
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.quiet)
                }
                if let changes = hub.changes {
                    Text(changes.branch).font(.system(size: 15, weight: .semibold)).truncationMode(.middle)
                    HStack {
                        let n = changes.files.count
                        Text(n == 0 ? (changes.hasHiddenChanges ? "No visible changes" : "Working tree clean") :
                                (n == 1 ? "1 file" : "\(n) files"))
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
                        Spacer(minLength: 1)
                        if n > 0 { LineDelta(added: changes.added, removed: changes.removed) }
                    }
                } else {
                    Text(hub.gitError ?? "Checking Git…")
                        .font(.system(size: 12)).foregroundStyle(Palette.secondary).lineLimit(2)
                }
            }.lineLimit(1).frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .topLeading)
                .padding(13).surface(tint: Palette.codex).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).accessibilityHint("Inspect changed files")
    }
}

struct ChangesView: View {
    @ObservedObject var hub: DeveloperHub
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if let changes = hub.changes {
                    HStack {
                        CardTitle(changes.branch, "arrow.triangle.branch")
                        Spacer(minLength: 3)
                        LineDelta(added: changes.added, removed: changes.removed)
                    }.padding(12).surface(tint: Palette.codex, radius: 13)
                    if changes.hasHiddenChanges {
                        Label("Some changes are hidden for privacy.", systemImage: "lock")
                            .font(.system(size: 11.5)).foregroundStyle(Palette.secondary).padding(6)
                    } else if changes.files.isEmpty {
                        Label("Working tree clean", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Palette.mint).padding(10)
                    }
                    ForEach(changes.files) { item in
                        let locked = ProjectPath.sensitive(item.path)
                        Button { hub.inspect(item) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: locked ? "lock" : item.binary ? "doc" : "doc.text")
                                    .font(.system(size: 14)).foregroundStyle(Palette.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.path).font(.system(size: 12, weight: .medium))
                                        .lineLimit(1).truncationMode(.middle)
                                    Text([item.status, item.staged ? "Staged" : nil, item.binary ? "Binary" : nil,
                                          locked ? "Preview hidden" : nil].compactMap { $0 }.joined(separator: " · "))
                                        .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                                }
                                Spacer(minLength: 2)
                                if !item.binary && !item.untracked {
                                    LineDelta(added: item.added, removed: item.removed)
                                }
                                if !locked && !item.binary {
                                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Palette.quiet)
                                }
                            }.padding(11).surface(radius: 11).contentShape(Rectangle())
                        }.buttonStyle(SessionRowStyle()).disabled(locked || item.binary).help(item.path)
                    }
                    Text("Line counts compare tracked files to HEAD. Select a text file to inspect the patch.")
                        .font(.system(size: 11.5)).foregroundStyle(Palette.secondary).padding(.horizontal, 5)
                } else {
                    Text(hub.gitError ?? "Checking Git…").foregroundStyle(Palette.secondary).padding(10)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).dashboardPadding()
        }.scrollBounceBehavior(.basedOnSize)
    }
}

struct PatchView: View {
    @ObservedObject var hub: DeveloperHub
    let item: ChangeFile

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if item.untracked { Text("Untracked").foregroundStyle(Palette.secondary) }
                else { LineDelta(added: item.added, removed: item.removed) }
                Spacer(minLength: 5)
                if item.status != "Deleted", let root = hub.changes?.root {
                    Button("Open file") { hub.openFile(item.path, root: root) }
                        .buttonStyle(IslandButton()).disabled(hub.demo)
                }
                Button("Copy patch") {
                    if let patch = hub.patch { hub.copy(patch, note: "Patch copied.") }
                }.buttonStyle(IslandButton()).disabled(hub.demo || hub.patch == nil || hub.patchError != nil)
            }
            if let patch = hub.patch {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        let rows = patch.components(separatedBy: "\n")
                        ForEach(rows.indices, id: \.self) { index in
                            Text(verbatim: rows[index].isEmpty ? " " : rows[index])
                                .foregroundStyle(color(rows[index])).fixedSize()
                        }
                    }.font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).padding(11)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).surface(radius: 13)
            } else {
                Text(hub.patchError ?? "Loading patch…").foregroundStyle(Palette.secondary).padding(10)
            }
        }.dashboardPadding()
    }

    private func color(_ line: String) -> Color {
        if line.hasPrefix("@@") { return Palette.codex }
        if line.hasPrefix("+") { return Palette.mint }
        if line.hasPrefix("-") { return Palette.red }
        if line.hasPrefix("index ") || line.hasPrefix("diff ") { return Palette.quiet }
        return Palette.primary
    }
}
