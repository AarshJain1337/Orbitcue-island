import Foundation
import OrbitCueCore
import SwiftUI
#if ORBITCUE_SPARKLE
import Sparkle
#endif

/// Source builds fetch version metadata only. Distribution builds use a
/// signed Sparkle feed for verified installation and relaunch.
@MainActor
final class AppUpdates: ObservableObject {
    @Published private(set) var checking = false
    @Published private(set) var latest: String?
    @Published private(set) var message: String?
    @Published private(set) var automatic = UserDefaults.standard.bool(forKey: "autoCheck")
    @Published private(set) var downloads = UserDefaults.standard.bool(forKey: "autoDownload")
    private var schedule: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private var started = false
    let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    #if ORBITCUE_SPARKLE
    private var controller: SPUStandardUpdaterController?
    #endif

    func start() {
        guard !started else { return }
        started = true
        #if ORBITCUE_SPARKLE
        if controller == nil {
            controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        }
        #endif
        reschedule()
    }

    private func reschedule() {
        schedule?.cancel()
        #if ORBITCUE_SPARKLE
        controller?.updater.automaticallyChecksForUpdates = automatic
        controller?.updater.automaticallyDownloadsUpdates = automatic && downloads
        #else
        guard started, automatic else { return }
        schedule = Task { [weak self] in
            while !Task.isCancelled {
                let last = UserDefaults.standard.object(forKey: "lastSourceCheck") as? Date ?? .distantPast
                if Date().timeIntervalSince(last) >= 86400 { self?.check() }
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            }
        }
        #endif
    }

    func toggleChecks() {
        automatic.toggle()
        UserDefaults.standard.set(automatic, forKey: "autoCheck")
        reschedule()
    }

    func toggleDownloads() {
        downloads.toggle()
        UserDefaults.standard.set(downloads, forKey: "autoDownload")
        reschedule()
    }

    func stop() {
        started = false
        schedule?.cancel()
        request?.cancel()
        checking = false
    }

    func check() {
        guard started, !checking else { return }
        #if ORBITCUE_SPARKLE
        controller?.checkForUpdates(nil)
        #else
        checking = true
        request = Task { [weak self] in
            do {
                let version = try await SourceUpdates.latest()
                guard let self, !Task.isCancelled else { return }
                self.latest = version
                self.message = SourceUpdates.newer(version, than: self.current)
                    ? "OrbitCue \(version) is available on GitHub." : "You’re up to date."
                UserDefaults.standard.set(Date(), forKey: "lastSourceCheck")
            } catch {
                if !Task.isCancelled { self?.message = "Couldn’t reach GitHub. Try again later." }
            }
            if !Task.isCancelled { self?.checking = false }
        }
        #endif
    }
}

struct UpdateControls: View {
    @ObservedObject var updates: AppUpdates
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                CardTitle("Updates", "arrow.triangle.2.circlepath")
                Spacer()
                Button(updates.checking ? "Checking…" : "Check now") { updates.check() }
                    .buttonStyle(IslandButton()).disabled(updates.checking)
            }
            Toggle("Check automatically", isOn: Binding(get: { updates.automatic }, set: { _ in updates.toggleChecks() }))
                .toggleStyle(.switch).controlSize(.small)
            #if ORBITCUE_SPARKLE
            Toggle("Download verified updates automatically", isOn: Binding(get: { updates.downloads }, set: { _ in updates.toggleDownloads() }))
                .toggleStyle(.switch).controlSize(.small).disabled(!updates.automatic)
            #else
            Text(updates.message ?? "Source build. Optional daily checks read the public version from GitHub.")
                .foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            if let version = updates.latest, SourceUpdates.newer(version, than: updates.current) {
                Link("View source and install instructions", destination: SourceUpdates.home).foregroundStyle(Palette.codex)
            }
            #endif
        }.font(.system(size: 12, weight: .medium)).padding(13).surface()
    }
}
