import Foundation
import OrbitCueCore
import SwiftUI
#if ORBITCUE_SPARKLE
import Sparkle
#endif

/// Source builds read public metadata only. Signed builds let Sparkle own
/// discovery, verification, installation and relaunch.
@MainActor
final class AppUpdates: NSObject, ObservableObject {
    typealias Release = SourceUpdates.Release
    @Published private(set) var checking = false
    @Published private(set) var available: Release?
    @Published private(set) var message: String?
    @Published private(set) var automatic: Bool
    @Published private(set) var downloads: Bool
    let installed: Release?
    var changed: (() -> Void)?
    private let defaults: UserDefaults
    private let fetch: @MainActor () async throws -> Release
    private var request: Task<Void, Never>?
    private var started = false
    private var lastPrompt: String?
    private var postponed: Date?
    private var nextCheck = Date.distantPast
    #if ORBITCUE_SPARKLE
    private var controller: SPUStandardUpdaterController?
    #endif

    nonisolated static var packaged: Release? {
        let info = Bundle.main.infoDictionary
        return Release(version: info?["CFBundleShortVersionString"] as? String ?? "",
                       build: info?["CFBundleVersion"] as? String ?? "")
    }

    init(defaults: UserDefaults = .standard, installed: Release? = AppUpdates.packaged,
         fetch: @escaping @MainActor () async throws -> Release = { try await SourceUpdates.latestRelease() }) {
        self.defaults = defaults
        self.installed = installed
        self.fetch = fetch
        automatic = defaults.object(forKey: "autoCheck") as? Bool ?? true
        downloads = defaults.bool(forKey: "autoDownload")
        lastPrompt = defaults.string(forKey: "lastUpdatePrompt")
        postponed = defaults.object(forKey: "remindUpdateAfter") as? Date
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        guard let installed else {
            message = "Use the packaged app to check for updates."
            return
        }
        #if ORBITCUE_SPARKLE
        if controller == nil {
            controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        }
        configureSparkle()
        #else
        if let checked = defaults.object(forKey: "lastSourceCheck") as? Date,
           checked <= Date(), let id = defaults.string(forKey: "lastSourceRelease"),
           let cached = Release(id: id) {
            nextCheck = checked.addingTimeInterval(3600)
            if nextCheck > Date() && cached.newer(than: installed) { available = cached }
        }
        checkIfDue()
        #endif
        changed?()
    }

    func stop() {
        started = false
        request?.cancel()
        request = nil
        checking = false
        #if ORBITCUE_SPARKLE
        configureSparkle()
        #endif
    }

    func toggleChecks() {
        automatic.toggle()
        defaults.set(automatic, forKey: "autoCheck")
        #if ORBITCUE_SPARKLE
        configureSparkle()
        #else
        if automatic { check() }
        else {
            request?.cancel()
            request = nil
            checking = false
        }
        #endif
        changed?()
    }

    func toggleDownloads() {
        downloads.toggle()
        defaults.set(downloads, forKey: "autoDownload")
        #if ORBITCUE_SPARKLE
        configureSparkle()
        #endif
    }

    /// Called at launch and by the app's existing maintenance timer, including
    /// after wake. A failed request retains the last confirmed update.
    func checkIfDue(now: Date = Date()) {
        #if !ORBITCUE_SPARKLE
        guard automatic, now >= nextCheck else { return }
        check()
        #endif
    }

    func check() {
        guard started, !checking, let installed else { return }
        #if ORBITCUE_SPARKLE
        controller?.checkForUpdates(nil)
        #else
        checking = true
        request = Task { [weak self, fetch] in
            do {
                let version = try await fetch()
                guard let self, self.started, !Task.isCancelled else { return }
                let now = Date()
                self.available = version.newer(than: installed) ? version : nil
                self.message = self.available == nil ? "You’re up to date." : nil
                self.defaults.set(version.id, forKey: "lastSourceRelease")
                self.defaults.set(now, forKey: "lastSourceCheck")
                self.nextCheck = now.addingTimeInterval(3600)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.message = "Couldn’t check GitHub. Try again later."
                self.nextCheck = Date().addingTimeInterval(15 * 60)
            }
            guard let self, !Task.isCancelled else { return }
            self.checking = false
            self.request = nil
            self.changed?()
        }
        #endif
    }

    /// Merely discovering a version doesn't consume its reminder. The island
    /// may already be showing a question, a completion or an unfinished draft.
    func reminder(now: Date = Date()) -> Release? {
        guard started, automatic, let available else { return nil }
        if lastPrompt != available.id { return available }
        guard let postponed, now >= postponed else { return nil }
        return available
    }

    func didPresent(_ version: Release, remindAfter date: Date? = nil) {
        guard started, version == available else { return }
        lastPrompt = version.id
        postponed = date
        defaults.set(version.id, forKey: "lastUpdatePrompt")
        defaults.set(date, forKey: "remindUpdateAfter")
    }

    #if ORBITCUE_SPARKLE
    private func configureSparkle() {
        controller?.updater.automaticallyChecksForUpdates = started && automatic
        controller?.updater.automaticallyDownloadsUpdates = started && automatic && downloads
    }
    #endif
}

#if ORBITCUE_SPARKLE
extension AppUpdates: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // Leave critical updates and unfamiliar version formats with Sparkle.
        guard Thread.isMainThread, !update.isCriticalUpdate,
              let version = Release(version: update.displayVersionString, build: update.versionString) else { return true }
        return MainActor.assumeIsolated {
            guard started, automatic, let installed else { return true }
            return !version.newer(than: installed)
        }
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate, !state.userInitiated,
              let version = Release(version: update.displayVersionString, build: update.versionString) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.available = version
            self?.changed?()
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        DispatchQueue.main.async { [weak self] in
            self?.available = nil
            self?.changed?()
        }
    }
}
#endif

struct UpdateBanner: View {
    @ObservedObject var model: AppModel
    let cue: IslandCue

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 32)).foregroundStyle(Palette.mint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(cue.title).font(.system(size: 14, weight: .semibold))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(cue.line).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 4)
                IconAction(symbol: "xmark", label: "Dismiss update reminder", size: 10) { model.dismissCue() }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Remind tomorrow") { model.remindTomorrow(cue) }.buttonStyle(IslandButton())
                Button("Review update") { model.showCue(cue) }.buttonStyle(IslandButton(primary: true))
            }
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 14)
        .accessibilityElement(children: .contain)
    }
}

struct UpdateControls: View {
    @ObservedObject var updates: AppUpdates
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle("Updates", "arrow.triangle.2.circlepath")
                Spacer()
                if let installed = updates.installed {
                    Text("Installed " + installed.version + " · build \(installed.build)")
                        .font(.system(size: 11)).foregroundStyle(Palette.secondary)
                }
                Button(updates.checking ? "Checking…" : "Check now") { updates.check() }
                    .buttonStyle(IslandButton()).disabled(updates.checking || updates.installed == nil)
            }
            if let available = updates.available, let installed = updates.installed {
                HStack(spacing: 9) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Palette.mint).font(.system(size: 19))
                    Text("OrbitCue \(available.label(comparedTo: installed)) is available")
                        .font(.system(size: 12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    #if ORBITCUE_SPARKLE
                    Button("Review update") { updates.check() }.buttonStyle(IslandButton(primary: true))
                    #else
                    Link(destination: SourceUpdates.guide) {
                        Label("How to update", systemImage: "arrow.up.right")
                    }.buttonStyle(IslandButton(primary: true))
                    #endif
                }
                .padding(10).background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 11))
            }
            Toggle("Check automatically", isOn: Binding(get: { updates.automatic }, set: { _ in updates.toggleChecks() }))
                .toggleStyle(.switch).controlSize(.small)
            #if ORBITCUE_SPARKLE
            Toggle("Download verified updates automatically", isOn: Binding(get: { updates.downloads }, set: { _ in updates.toggleDownloads() }))
                .toggleStyle(.switch).controlSize(.small).disabled(!updates.automatic)
            #else
            Text(updates.automatic
                 ? "OrbitCue checks GitHub hourly and shows new versions in the island. You install updates from source."
                 : "Use Check now to look for new versions on GitHub.")
                .foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            #endif
            if let message = updates.message {
                Text(message).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.font(.system(size: 12, weight: .medium)).padding(13).surface()
    }
}
