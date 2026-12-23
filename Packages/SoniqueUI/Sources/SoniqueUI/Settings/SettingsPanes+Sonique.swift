import AppKit
import SoniqueAudio
import SoniqueIO
import SoniquePlugins
import SwiftUI

// MARK: General

/// Updates, privacy, launch, warnings and Reset All Settings.
struct GeneralPane: View {
    @Bindable var settings: AppSettings
    @State private var automatic = false
    @State private var interval: TimeInterval = 86_400
    @State private var beta = false
    @State private var status: UpdaterStatus?
    @State private var confirmReset = false

    private var host: (any AppHost)? { AppController.shared.host }
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    var body: some View {
        NoirSection("Updates", footer: "Updates come from macloving.app and are checked with Sonique's signature before they install. Betas get new features first and may have rough edges.") {
            NoirRow("Sonique", detailText: lastChecked) {
                HStack(spacing: 8) {
                    if !version.isEmpty { Text("Version \(version)").font(Noir.label(11)).foregroundStyle(Noir.ink2) }
                    Button("Check Now") {
                        host?.checkForUpdates()
                        status = host?.updaterStatus
                        // "Last checked" follows the check when it returns (A-39).
                        Task { @MainActor in
                            for _ in 0..<20 {
                                try? await Task.sleep(for: .seconds(1))
                                status = host?.updaterStatus
                                if status?.canCheck ?? true { break }
                            }
                        }
                    }
                    .buttonStyle(.noirCompact)
                    .disabled(!(status?.canCheck ?? false))
                }
            }
            Toggle("Check for updates automatically", isOn: Binding(get: { automatic }, set: { v in
                automatic = v
                host?.automaticallyChecksForUpdates = v
            }))
            NoirPicker("How often", selection: Binding(get: { interval }, set: { v in
                interval = v
                host?.updateCheckInterval = v
            })) {
                Text("Daily").tag(86_400.0)
                Text("Weekly").tag(604_800.0)
                Text("Monthly").tag(2_592_000.0)
            }
            .disabled(!automatic)
            Toggle("Get beta versions", isOn: Binding(get: { beta }, set: { v in
                beta = v
                host?.receivesBetaUpdates = v
            }))
        }
        NoirSection("Launch") {
            Toggle("Show Home when Sonique opens", isOn: $settings.prefs.interface.showHomeOnLaunch)
        }
        NoirSection("Warnings", footer: "Removing a track can always be undone.") {
            Toggle("Ask before removing a track with audio", isOn: $settings.prefs.behaviors.confirmTrackRemoval)
        }
        NoirSection("Privacy") {
            Label("Recordings, projects and exports stay on this Mac. Sonique never uploads them.", systemImage: "lock.shield")
                .font(.body).foregroundStyle(Noir.ink).padding(.vertical, 4)
            Label("No account, no analytics and no tracking.", systemImage: "eye.slash")
                .font(.body).foregroundStyle(Noir.ink).padding(.vertical, 4)
            Label("The only connection Sonique makes is the check for updates at macloving.app.", systemImage: "network")
                .font(.body).foregroundStyle(Noir.ink).padding(.vertical, 4)
            NoirRow("Diagnostics report", detail: "Versions, audio devices, settings and recent log lines. Never audio. Nothing is sent.") {
                Button("Save a Diagnostics Report…") { Diagnostics.createBundle() }.buttonStyle(.noirCompact)
            }
        }
        NoirSection("Reset", footer: "Restores every setting, shortcut and scripting option to its default. Projects, presets and macros are not touched.") {
            NoirRow("Reset All Settings") {
                Button("Reset All Settings…") { confirmReset = true }.buttonStyle(.noirCompact)
            }
        }
        .onAppear {
            automatic = host?.automaticallyChecksForUpdates ?? false
            interval = [86_400.0, 604_800, 2_592_000].min { abs($0 - (host?.updateCheckInterval ?? 86_400)) < abs($1 - (host?.updateCheckInterval ?? 86_400)) } ?? 86_400
            beta = host?.receivesBetaUpdates ?? false
            status = host?.updaterStatus
        }
        .confirmationDialog("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) {
                settings.resetAll()
                ScriptingService.shared.preferences.resetToDefaults()
                AppController.shared.commandsRevision += 1
            }
        } message: {
            Text("Shortcuts, audio devices, favorite effects and every other setting go back to their defaults. Projects are not changed. This cannot be undone.")
        }
    }

    private var lastChecked: String {
        guard let date = status?.lastCheck else { return "Not checked yet" }
        return "Last checked " + date.formatted(.relative(presentation: .named))
    }
}
