import SoniqueCore
import SoniqueDSP
import SwiftUI

/// Where a rack effect lives.
public enum RackTarget: Hashable, Sendable {
    case track(TrackID)
    case master

    public var trackID: TrackID? {
        if case let .track(id) = self { return id }
        return nil
    }
}

/// An effect's sheet on the Noir scaffold (§1.10, S-10 to S-15): the plain summary, for effects that can run
/// live a two-way choice ("Change the audio" or "Keep adjustable on <track>"), what it applies to, the
/// controls, and a looping Preview that follows them. With nothing selected the primary reads "Apply to All
/// Audio" and a warning row says so. In the rack's edit mode changes are live: one key, Done, and Esc is Done;
/// Revert restores the values the sheet opened with.
struct EffectSheetView: View {
    @Bindable var model: DocumentModel
    let descriptor: EffectDescriptor
    let mode: EffectSheetMode
    private let initial: EffectParameters
    private let openedWithLastUsed: Bool
    @State private var params: EffectParameters
    @State private var duration: Double
    @State private var bypass = false
    @State private var showAdvanced = false
    @State private var presetName = ""
    @State private var askPresetName = false
    @State private var previewTask: Task<Void, Never>?
    @State private var previewPlaying = false
    @State private var keepAdjustable: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: DocumentModel, descriptor: EffectDescriptor, mode: EffectSheetMode, initial: EffectParameters? = nil) {
        self.model = model
        self.descriptor = descriptor
        self.mode = mode
        let last = EffectPresetStore.shared.lastUsed[descriptor.id]
        openedWithLastUsed = initial == nil && last != nil
        let start = (initial ?? last ?? descriptor.defaultParameters).normalized(for: descriptor.params)
        self.initial = start
        _params = State(initialValue: start)
        _keepAdjustable = State(initialValue: mode == .addToRack)
        let sel = model.selection
        _duration = State(initialValue: sel.isCursor ? (descriptor.intrinsicDuration?(start, model.project.sampleRate) ?? 30) : sel.duration)
    }

    /// Effects that can run live offer the two-way choice (P-19, C-06).
    var offersChoice: Bool { mode != .editRack && descriptor.kind == .effect && descriptor.isRealtimeCapable }
    private var keeping: Bool { offersChoice && keepAdjustable }
    private var keepTarget: RackTarget { model.defaultRackTarget }

    var primaryTitle: String {
        if mode == .editRack { return "Done" }
        if keeping { return "Add" }
        switch descriptor.kind {
        case .generator: return "Generate"
        case .analyzer: return "Analyze"
        default: return model.selection.isCursor ? "Apply to All Audio" : "Apply"
        }
    }

    /// Why the primary key cannot run, shown as the first row.
    var disabledReason: String? {
        guard mode == .apply, descriptor.kind != .generator, !keeping else { return nil }
        if descriptor.kind == .analyzer {
            // Analysis changes nothing, so locks don't matter (S-14).
            guard let range = model.effectRange, model.effectTargetTracks.contains(where: { $0.clips.contains { $0.range.overlaps(range) } }) else {
                return "Drag across a waveform, or choose Select All, to choose what to analyze."
            }
            return nil
        }
        if let reason = model.effectAudioUnavailableReason { return reason }
        if descriptor.requiresNoiseProfile && model.noiseProfile == nil { return "Capture a noise profile first." }
        if descriptor.requiresSpectralSelection && model.selection.spectralRange == nil { return "Make a spectral selection first." }
        return nil
    }

    /// With nothing selected, Apply changes all audio: say so first (S-15).
    var allAudioWarning: String? {
        guard mode == .apply, descriptor.kind == .effect, !keeping, model.selection.isCursor, model.effectRange != nil else { return nil }
        let n = model.effectTargetTracks.count
        return "Nothing is selected, so this changes \(n == 1 ? "the whole track" : "all \(n) tracks") from start to end."
    }

    private var groups: [(String?, [ParamSpec])] {
        var order = [String?]()
        var map = [String?: [ParamSpec]]()
        for p in descriptor.params where !p.isAdvanced {
            if map[p.group] == nil { order.append(p.group) }
            map[p.group, default: []].append(p)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    private var caption: String? {
        guard descriptor.kind != .generator, !model.selection.isCursor else { return nil }
        return OverviewStrip.clock(model.selection.duration, step: model.selection.duration < 60 ? 0.5 : 1)
    }

    var body: some View {
        NoirSheet(descriptor.name, systemImage: icon, caption: caption, width: descriptor.kind == .effect || descriptor.params.contains { if case .curve = $0.kind { return true }; return false } ? .large : .medium,
                  primaryTitle: primaryTitle, primaryDisabledReason: disabledReason, warning: allAudioWarning,
                  cancelTitle: mode == .editRack ? nil : "Cancel",
                  cancel: { cancel() }, primary: { commit() }, secondary: { secondaryKeys }) {
            HStack(alignment: .top) {
                let summary = descriptor.plainSummary
                if !summary.isEmpty { NoirNote(verbatim: summary) }
                Spacer(minLength: 8)
                presetsMenu
            }
            if offersChoice {
                NoirSegmented("What to do", selection: $keepAdjustable) {
                    Text("Change the audio").tag(false)
                    Text("Keep adjustable on \(model.rackTargetName(keepTarget))").tag(true)
                }
            }
            if keeping {
                NoirSection("Where it goes") {
                    Text("Adds \(descriptor.name) to \(model.rackTargetName(keepTarget))'s Track Effects. It stays adjustable while you play, and the audio itself is not changed.")
                        .font(.body).foregroundStyle(Noir.ink).fixedSize(horizontal: false, vertical: true)
                }
            } else if mode == .apply && descriptor.kind == .analyzer {
                NoirSection("Analyzes") {
                    Text(model.effectTargetDescription).font(.body).foregroundStyle(Noir.ink)
                    rangeNote
                }
            } else if mode == .apply && descriptor.kind != .generator {
                NoirSection("Applies to", footer: "You can undo this after applying it.") {
                    Text(model.effectTargetDescription).font(.body).foregroundStyle(Noir.ink)
                    rangeNote
                    if model.effectTargetTracks.contains(where: { $0.isLocked || $0.clips.contains(where: \.isLocked) }) {
                        NoirNote("Locked tracks and clips are left as they are.")
                    }
                    NoirNote("Preview plays the selection in the project mix, with the same processing as Apply.")
                }
            } else if mode == .editRack {
                NoirNote("Changes are heard live. Revert restores the settings you opened with.")
            }
            if descriptor.kind == .generator && mode == .apply {
                NoirSection("Where it goes") {
                    Text(model.generatorPlacementDescription()).font(.body).foregroundStyle(Noir.ink)
                }
                if model.selection.isCursor {
                    NoirSection("Length") { durationRow }
                }
            }
            if let response = descriptor.response {
                ResponseGraphView(curve: response(params, model.project.sampleRate))
                    .frame(height: 160)
                    .accessibilityHidden(true)
            }
            if descriptor.requiresNoiseProfile && !keeping { noiseProfileRow }
            if descriptor.requiresSpectralSelection { spectralRow }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, g in
                NoirSection(g.0.map { LocalizedStringKey($0) } ?? "Settings") {
                    ForEach(g.1) { spec in ParameterControl(spec: spec, parameters: $params) }
                }
            }
            let advanced = descriptor.params.filter(\.isAdvanced)
            if !advanced.isEmpty {
                NoirDisclosure("Advanced", isExpanded: $showAdvanced) {
                    NoirSection {
                        ForEach(advanced) { spec in ParameterControl(spec: spec, parameters: $params) }
                    }
                }
            }
            if descriptor.params.isEmpty {
                NoirNote("This effect has no settings.")
            }
        }
        .onChange(of: params) { _, p in
            if mode == .editRack { model.updateRackEffectParameters(p) }
            // The preview follows the controls: it restarts 250 ms after a change (S-10).
            if previewTask != nil { schedulePreviewRestart() }
        }
        .onChange(of: bypass) { _, _ in if previewTask != nil { restartPreview() } }
        .onChange(of: keepAdjustable) { _, _ in if previewTask != nil { restartPreview() } }
        .onDisappear { stopPreview() }
        .alert("Save Preset", isPresented: $askPresetName) {
            TextField("Preset name", text: $presetName)
            Button("Save") {
                let n = presetName.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { EffectPresetStore.shared.save(EffectPreset(n, params, factory: false), for: descriptor.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var rangeNote: some View {
        if let range = model.effectRange {
            NoirNote(verbatim: "From \(model.timeline.timeFormat.format(range.start, context: model.timeContext)) to \(model.timeline.timeFormat.format(range.end, context: model.timeContext))")
        }
    }

    @ViewBuilder private var secondaryKeys: some View {
        if descriptor.kind == .effect {
            Button { togglePreview() } label: {
                Label(previewTask == nil ? "Preview" : (previewPlaying ? "Stop" : "Preparing…"), systemImage: previewTask == nil ? "play.fill" : "stop.fill")
            }
            .buttonStyle(NoirKeyStyle(size: .large, isOn: previewTask != nil))
            .disabled(model.effectAudioUnavailableReason != nil)
            .help(model.effectAudioUnavailableReason ?? (model.effectPreviewTrack.map { "Listen to a short preview of \($0.name)" } ?? "Listen to a short preview"))
            .accessibilityValue(previewTask == nil ? Text("Stopped") : (previewPlaying ? Text("Playing") : Text("Preparing")))
            Button(bypass ? "Hearing Original" : "Hear Original") { bypass.toggle() }
                .buttonStyle(NoirKeyStyle(size: .large, isOn: bypass))
                .disabled(previewTask == nil)
                .help(previewTask == nil ? "Start the preview first" : "Hear the audio without the effect")
                .accessibilityValue(bypass ? Text("On") : Text("Off"))
        }
        if mode == .editRack {
            Button("Revert") { params = initial }
                .buttonStyle(.noirLarge)
                .disabled(params == initial)
                .help("Go back to the settings this effect had when you opened it")
        }
        Button("Reset") { load(descriptor.defaultParameters) }
            .buttonStyle(.noirLarge)
            .disabled(params == descriptor.defaultParameters.normalized(for: descriptor.params))
            .help("Restore the effect's default settings")
    }

    private var icon: String {
        switch descriptor.category {
        case .volumeCompression: "dial.medium"
        case .fading: "chart.line.uptrend.xyaxis"
        case .pitchTempo: "metronome"
        case .eqFilters: "slider.vertical.3"
        case .noiseRepair: "bandage"
        case .delayReverb: "dot.radiowaves.left.and.right"
        case .distortionModulation: "waveform.path.ecg"
        case .special: "sparkles"
        case .spectral: "chart.bar.xaxis"
        case .vocal: "mouth"
        case .generator: "waveform.badge.plus"
        case .analyzer: "waveform.badge.magnifyingglass"
        case .audioUnit: "puzzlepiece.extension"
        }
    }

    private var presetsMenu: some View {
        Menu {
            if !descriptor.factoryPresets.isEmpty {
                Section("Factory Presets") {
                    ForEach(descriptor.factoryPresets) { p in Button(p.name) { load(p.parameters) } }
                }
            }
            let user = EffectPresetStore.shared.userPresets(for: descriptor.id)
            if !user.isEmpty {
                Section("My Presets") {
                    ForEach(user) { p in Button(p.name) { load(p.parameters) } }
                }
                Menu("Delete Preset") {
                    ForEach(user) { p in Button(p.name, role: .destructive) { EffectPresetStore.shared.delete(named: p.name, for: descriptor.id) } }
                }
            }
            NoirMenuSeparator()
            Button("Save Preset…") { presetName = ""; askPresetName = true }
            // The sheet opens with the last settings used, so Reset makes sense (S-37).
            Toggle("Last Used", isOn: Binding(get: { openedWithLastUsed && params == initial }, set: { _ in if let l = EffectPresetStore.shared.lastUsed[descriptor.id] { load(l) } }))
                .disabled(EffectPresetStore.shared.lastUsed[descriptor.id] == nil)
            NoirMenuSeparator()
            Button("Import Presets…") { importPresets() }
            Button("Export Presets…") { exportPresets() }.disabled(user.isEmpty)
        } label: {
            Label("Presets", systemImage: "square.stack").labelStyle(.titleAndIcon)
        }
        .menuStyle(.button)
        .buttonStyle(.noirCompact)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func load(_ p: EffectParameters) { params = p.normalized(for: descriptor.params) }

    private var durationRow: some View {
        NoirRow("Duration") {
            HStack(spacing: 8) {
                TimeField(label: "Duration", value: duration, format: model.timeline.timeFormat, context: model.timeContext) { duration = max($0, 0.001) }
                    .frame(width: 150)
                if let intrinsic = descriptor.intrinsicDuration?(params, model.project.sampleRate) {
                    Button("Use \(String(format: "%.2f s", intrinsic))") { duration = intrinsic }.buttonStyle(.noirCompact)
                }
            }
        }
    }

    private var noiseProfileRow: some View {
        HStack(spacing: 10) {
            Image(systemName: model.noiseProfile == nil ? "exclamationmark.triangle" : "checkmark.circle.fill")
                .foregroundStyle(model.noiseProfile == nil ? Noir.warn : Noir.ok)
            Text(model.noiseProfile == nil ? "Step 1: capture a noise profile from a few seconds of noise only." : "Noise profile ready. Select the audio to clean, then apply.")
                .font(.body).foregroundStyle(Noir.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Select Noise…") { dismiss(); model.panels.show(.noiseProfile) }
                .buttonStyle(.noirCompact)
                .help("Open the Noise Profile panel; you can change the selection while it is open")
        }
        .padding(12)
        .noirCard()
        .accessibilityElement(children: .combine)
    }

    private var spectralRow: some View {
        HStack(spacing: 8) {
            Image(systemName: model.selection.hasSpectral ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .foregroundStyle(model.selection.hasSpectral ? Noir.ok : Noir.warn)
            if let r = model.selection.spectralRange {
                Text(String(format: "Spectral selection: %.0f to %.0f Hz", r.lowerBound, r.upperBound)).font(.body)
            } else {
                Text("Drag on a spectrogram to make a time and frequency selection first.").font(.body)
            }
        }
        .padding(12)
        .noirCard()
        .accessibilityElement(children: .combine)
    }

    // MARK: Preview

    private func togglePreview() {
        if previewTask != nil { stopPreview() } else { startPreview() }
    }

    /// Loops: render the selection through the effect, play it, and start again when it ends.
    private func startPreview() {
        previewTask = Task { @MainActor in
            while !Task.isCancelled, model.effectRange != nil {
                previewPlaying = false
                let rackTarget = mode == .editRack ? model.editingRackEffect?.0 : (keeping ? keepTarget : nil)
                let rackEffectID = mode == .editRack ? model.editingRackEffect?.1 : nil
                guard model.previewEffect(descriptor, parameters: params, bypass: bypass,
                                          rackTarget: rackTarget, rackEffectID: rackEffectID) else { break }
                // A long selection may take time to analyze. Preparing remains cancellable and
                // follows the actual render task rather than an arbitrary timeout.
                while !model.engine.isPreviewing && !Task.isCancelled && model.effectPreviewTask != nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard model.engine.isPreviewing else { break }
                previewPlaying = true
                while model.engine.isPreviewing && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(80)) }
            }
            // A preview that could not start returns to "Preview" at once (S-10).
            if !Task.isCancelled { previewTask = nil; previewPlaying = false }
        }
    }

    @State private var restartTask: Task<Void, Never>?

    private func schedulePreviewRestart() {
        restartTask?.cancel()
        restartTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, previewTask != nil else { return }
            restartPreview()
        }
    }

    private func stopPreview() {
        restartTask?.cancel()
        previewTask?.cancel()
        previewTask = nil
        previewPlaying = false
        model.stopPreview()
    }

    private func restartPreview() {
        stopPreview()
        startPreview()
    }

    // MARK: Commit

    private func cancel() {
        stopPreview()
        dismiss()
    }

    private func commit() {
        stopPreview()
        EffectPresetStore.shared.remember(params, for: descriptor.id)
        if keeping {
            model.addRackEffect(descriptor.id, parameters: params, target: keepTarget)
            dismiss()
            return
        }
        switch mode {
        case .apply:
            dismiss()
            model.noteRecentEffect(descriptor.id)
            if descriptor.kind == .generator {
                model.applyGenerator(descriptor, parameters: params, duration: duration)
            } else {
                model.applyEffect(id: descriptor.id, parameters: params)
            }
        case .addToRack:
            model.addRackEffect(descriptor.id, parameters: params)
            dismiss()
        case .editRack:
            dismiss()
        }
    }

    private func importPresets() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let n = try EffectPresetStore.shared.importPresets(from: url, effectID: descriptor.id)
            model.toast("Imported \(n) presets.", style: .success)
        } catch { model.present(error) }
    }

    private func exportPresets() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(descriptor.name) Presets.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try EffectPresetStore.shared.export(EffectPresetStore.shared.userPresets(for: descriptor.id), effectID: descriptor.id, to: url) } catch { model.present(error) }
    }
}
