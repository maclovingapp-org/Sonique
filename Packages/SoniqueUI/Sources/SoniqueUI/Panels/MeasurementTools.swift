import SoniqueCore
import SoniqueDSP
import SwiftUI

extension DocumentModel {
    /// Reads the selection of the first target track as planar samples (analysis panels).
    func selectionSamples(range: TimeRange? = nil, maxSeconds: Double = 600) -> [[Float]]? {
        let r = range ?? effectRange
        guard let r, let track = effectTargetTracks.first else { return nil }
        let rate = project.sampleRate
        guard let clips = try? track.clips.map({ try $0.flattened(projectRate: rate) }) else { return nil }
        let reader = TrackTimelineReader(clips: clips, store: store.blocks, sampleRate: rate, channelCount: track.channelCount)
        let frames = Int(min(r.duration, maxSeconds) * rate)
        guard frames > 0 else { return nil }
        return (0..<track.channelCount).map { ch in
            var buf = [Float](repeating: 0, count: frames)
            try? buf.withMutableBase { try reader.read(channel: ch, frame: Int64(r.start * rate), count: frames, into: $0) }
            return buf
        }
    }
}

/// Contrast, as a panel so the selection can change while it is open: mark the speech and the background,
/// and read the difference (20 dB or more is easy to follow). The marks stay when the panel is behind
/// another tab (P-43); times use the project's time format (P-45). Measuring runs off the main thread.
struct ContrastPanel: View {
    @Bindable var model: DocumentModel
    @State private var result: (foregroundRMSdB: Double, backgroundRMSdB: Double, differenceDB: Double, passesWCAG: Bool)?

    var body: some View {
        let st = model.panelState
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                NoirNote("Select some speech and mark it as the foreground, then select background noise and mark that. A difference of 20 dB or more is easy to follow (the WCAG 1.4.7 guideline).")
                NoirSection("Regions") {
                    regionRow("Foreground", range: Bindable(st).contrastForeground, db: result?.foregroundRMSdB)
                    regionRow("Background", range: Bindable(st).contrastBackground, db: result?.backgroundRMSdB)
                }
                if let r = result {
                    HStack(alignment: .firstTextBaseline) {
                        Text(String(format: "%.1f dB", r.differenceDB)).font(Noir.label(22)).foregroundStyle(Noir.ink)
                        Text("Difference").noirCaption()
                        Spacer()
                        Label(r.passesWCAG ? "Easy to follow" : "Hard to follow", systemImage: r.passesWCAG ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(r.passesWCAG ? Noir.ok : Noir.warn)
                            .font(.body.weight(.semibold))
                    }
                    .padding(12)
                    .noirCard()
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(PanelHeader.padding)
        }
        .task(id: "\(String(describing: st.contrastForeground))\(String(describing: st.contrastBackground))") { await measure() }
    }

    private func regionRow(_ title: String, range: Binding<TimeRange?>, db: Double?) -> some View {
        let fmt = model.timeline.timeFormat, ctx = model.timeContext
        return NoirRow(verbatim: title, detail: range.wrappedValue.map { "\(fmt.format($0.start, context: ctx)) to \(fmt.format($0.end, context: ctx))" } ?? "Not marked") {
            HStack(spacing: 8) {
                if let db { Text(String(format: "%.1f dB", db)).font(Noir.label(11)).foregroundStyle(Noir.ink) }
                Button("Use Selection") { range.wrappedValue = model.selection.isCursor ? nil : model.selection.range }
                    .buttonStyle(.noirCompact)
                    .disabled(model.selection.isCursor)
                    .help(model.selection.isCursor ? "Select some audio first" : "Mark the selection as the \(title.lowercased())")
            }
        }
    }

    private func measure() async {
        guard let f = model.panelState.contrastForeground, let b = model.panelState.contrastBackground,
              let fs = model.selectionSamples(range: f, maxSeconds: 120), let bs = model.selectionSamples(range: b, maxSeconds: 120) else { result = nil; return }
        let rate = model.project.sampleRate
        let r = await Task.detached(priority: .userInitiated) { MeasureKit.Contrast.measure(foreground: fs, background: bs, sampleRate: rate) }.value
        result = r
    }
}

/// Plot Spectrum, as a panel that follows the selection (P-42): it waits 150 ms after the selection stops
/// changing, reads at most `maxSeconds` (and says so), and computes off the main thread. Its settings stay
/// when it is behind another tab (P-43).
struct PlotSpectrumPanel: View {
    @Bindable var model: DocumentModel
    @State private var result: MeasureKit.SpectrumResult?
    @State private var truncated = false

    static let maxSeconds = 60.0

    var body: some View {
        let st = model.panelState
        VStack(alignment: .leading, spacing: 10) {
            if let r = result {
                ResponseGraphView(curve: r.curve)
                    .frame(minHeight: 100, maxHeight: .infinity)
                HStack {
                    Text(String(format: "PEAK %.1f HZ (%@)  %.1f DB", r.peakFrequency, r.peakNote, r.peakValue)).noirCaption(10.5, color: Noir.ink)
                    Spacer()
                    Button("Export…") { export(r.exportText) }.buttonStyle(.noirCompact)
                }
                if truncated {
                    Text("Showing the first \(Int(Self.maxSeconds)) seconds of the selection.").font(Noir.detailFont).foregroundStyle(Noir.ink2)
                }
            } else {
                NoirEmptyState("Select some audio to see its spectrum.", systemImage: "chart.bar.xaxis")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { controls }
                VStack(alignment: .leading, spacing: 8) { controls }
            }
        }
        .padding(PanelHeader.padding)
        .task(id: "\(st.spectrumSize)\(st.spectrumWindow)\(st.spectrumAlgorithm)\(st.spectrumLogFrequency)\(model.selection.start)\(model.selection.end)") {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await compute()
        }
    }

    @ViewBuilder private var controls: some View {
        let st = Bindable(model.panelState)
        NoirPopup("Algorithm", selection: st.spectrumAlgorithm, maxWidth: 160) { ForEach(MeasureKit.SpectrumAlgorithm.allCases, id: \.self) { Text(MeasureKit.SpectrumAlgorithm.names[$0.rawValue]).tag($0) } }
        NoirPopup("Window", selection: st.spectrumWindow, maxWidth: 140) { ForEach(WindowFunction.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
        NoirPopup("Size", selection: st.spectrumSize, maxWidth: 100) { ForEach(MeasureKit.SpectrumAnalyzer.sizes, id: \.self) { Text("\($0)").tag($0) } }
        Toggle("Log frequency", isOn: st.spectrumLogFrequency).fixedSize()
    }

    private func compute() async {
        guard let range = model.effectRange else { result = nil; return }
        truncated = range.duration > Self.maxSeconds
        guard let samples = model.selectionSamples(range: range, maxSeconds: Self.maxSeconds) else { result = nil; return }
        let st = model.panelState
        let rate = model.project.sampleRate, size = st.spectrumSize, window = st.spectrumWindow, algorithm = st.spectrumAlgorithm, log = st.spectrumLogFrequency
        let r = await Task.detached(priority: .userInitiated) {
            MeasureKit.SpectrumAnalyzer.compute(channels: samples, sampleRate: rate, size: size, window: window, algorithm: algorithm, logFrequency: log)
        }.value
        guard !Task.isCancelled else { return }
        result = r
    }

    private func export(_ text: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "spectrum.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { model.present(error) }
    }
}

/// Noise Reduction's first step as a panel: select a stretch of noise only and capture it; the Noise
/// Reduction sheet then uses it.
struct NoiseProfilePanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: model.noiseProfile == nil ? "exclamationmark.triangle" : "checkmark.circle.fill")
                        .foregroundStyle(model.noiseProfile == nil ? Noir.warn : Noir.ok)
                    Text(model.noiseProfile == nil ? "No noise profile yet" : "Noise profile ready").font(.body.weight(.semibold)).foregroundStyle(Noir.ink)
                }
                .accessibilityElement(children: .combine)
                NoirNote("1. Select a few seconds of noise only (no speech or music).\n2. Capture it here.\n3. Select the audio to clean and open Noise Reduction.")
                if let p = model.noiseProfile {
                    NoirSection("Profile") {
                        NoirRow("Length") { Text(String(format: "%.1f s", Double(p.frameCount * p.fftSize / 2) / max(p.sampleRate, 1))).font(Noir.label(11)).foregroundStyle(Noir.ink2) }
                        NoirRow("Sample rate") { Text(ProjectRates.label(p.sampleRate)).font(Noir.label(11)).foregroundStyle(Noir.ink2) }
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { profileButtons }
                    VStack(alignment: .leading, spacing: 8) { profileButtons }
                }
                if model.selection.isCursor {
                    Text("Select some noise first.").font(Noir.detailFont).foregroundStyle(Noir.ink2)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder private var profileButtons: some View {
                    Button(model.noiseProfile == nil ? "Capture from Selection" : "Capture Again") { model.captureNoiseProfile() }
                        .buttonStyle(.noirProminent)
                        .disabled(model.selection.isCursor)
                        .help(model.selection.isCursor ? "Select some noise first" : "Use the selection as the noise profile")
                    Button("Open Noise Reduction") { model.openEffect(id: "sonique.noiseReduction") }
                        .buttonStyle(.noir)
                        .disabled(model.noiseProfile == nil)
    }
}
