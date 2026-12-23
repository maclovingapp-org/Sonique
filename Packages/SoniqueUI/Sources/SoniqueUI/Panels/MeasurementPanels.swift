import SoniqueAudio
import SoniqueCore
import SoniqueDSP
import SwiftUI

extension DocumentModel {
    /// Loudness ▸ Measure Whole Project (P-39): renders the mix as it exports (volume, pan, effects, mute and
    /// solo) without playing it, and measures it. Cancel from the progress capsule.
    public func measureWholeProjectLoudness() {
        guard project.duration > 0 else {
            toast("There is no audio to measure yet.", style: .warning)
            return
        }
        let renderer = MixdownRenderer(project: project, store: store.blocks, options: MixdownOptions(range: TimeRange(0, project.duration)), effectFactory: SoniqueEffects.factory)
        let rate = project.sampleRate
        let hours = project.duration / 3600 + 0.01
        let total = Double(max(renderer.outputFrameCount, 1))
        let hash = project.hashValue
        panelState.isMeasuringLoudness = true
        Task { @MainActor in
            defer { panelState.isMeasuringLoudness = false }
            do {
                let r = try await runWithProgress("Measuring loudness") { progress -> ProjectLoudness in
                    let meter = LoudnessMeter(sampleRate: rate, channelCount: 2, historyHours: hours)
                    var done = 0.0
                    try renderer.render { chunk in
                        try Task.checkCancellation()
                        let n = chunk[0].count
                        withExtendedLifetime(chunk) {
                            let ptrs = chunk.map { ch in ch.withUnsafeBufferPointer { $0.base } }
                            meter.process(ptrs, frameCount: n)
                        }
                        done += Double(n)
                        progress(done / total)
                    }
                    return ProjectLoudness(integrated: meter.integrated, range: meter.loudnessRange, truePeak: meter.truePeakDB, projectHash: hash)
                }
                panelState.projectLoudness = r
                hints.show(LoudnessPanel.verdict(r.integrated, target: project.viewState.loudnessTarget).sentence)
            } catch is CancellationError {
                hints.show("Loudness measurement canceled.")
            } catch is TaskBusyError {
                toast("Wait for the current task to finish, then measure again.", style: .warning)
            } catch { present(error) }
        }
    }

    /// The last whole-project measurement, if the project has not changed since.
    public var currentProjectLoudness: ProjectLoudness? {
        guard let r = panelState.projectLoudness, r.projectHash == project.hashValue else { return nil }
        return r
    }

    /// Match to Target: moves the master volume by the difference, as one undo step.
    public func matchLoudnessToTarget() {
        guard let r = currentProjectLoudness, LoudnessReadoutView.measured(r.integrated) else { return }
        let delta = project.viewState.loudnessTarget - r.integrated
        guard abs(delta) >= 0.1 else { return }
        edit("Match Loudness") { p, _ in p.masterGainDB = min(max(p.masterGainDB + delta, VerticalFader.range.lowerBound), VerticalFader.range.upperBound) }
        hints.show(String(format: "Master volume changed by %+.1f dB. Measure again to check.", delta).replacingOccurrences(of: "-", with: "−"))
    }
}

/// Loudness (P-39, P-40): the target, one big result with a verdict, and Measure Whole Project, which
/// measures without playing and then offers Match to Target. While playing, the live reading shows below.
struct LoudnessPanel: View {
    @Bindable var model: DocumentModel

    static let targets: [(Double, String)] = [(-14, "−14 LUFS, streaming"), (-16, "−16 LUFS, podcasts"), (-19, "−19 LUFS, mono podcasts"), (-23, "−23 LUFS, broadcast (EBU R128)")]

    struct Verdict: Equatable {
        let words: String
        let onTarget: Bool
        let sentence: String
    }

    /// "On target", "2.1 LU too loud" or "3.0 LU too quiet" (within 1 LU is on target).
    static func verdict(_ integrated: Double, target: Double) -> Verdict {
        guard LoudnessReadoutView.measured(integrated) else { return Verdict(words: "Too quiet to measure", onTarget: false, sentence: "The project is too quiet to measure.") }
        let d = integrated - target
        if abs(d) <= 1 { return Verdict(words: "On target", onTarget: true, sentence: String(format: "The project is %@ LUFS: on target.", LoudnessReadoutView.num(integrated))) }
        let words = String(format: "%.1f LU too %@", abs(d), d > 0 ? "loud" : "quiet")
        return Verdict(words: words, onTarget: false, sentence: String(format: "The project is %@ LUFS: %@.", LoudnessReadoutView.num(integrated), words))
    }

    var body: some View {
        let target = model.project.viewState.loudnessTarget
        let active = model.meterSource?.isActive ?? false
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                NoirPicker("Target", selection: Binding(get: { target }, set: { v in model.store.updateWithoutUndo { $0.viewState.loudnessTarget = v } })) {
                    ForEach(Self.targets, id: \.0) { Text($0.1).tag($0.0) }
                }
                result(target: target)
                TimelineView(.animation(minimumInterval: 1 / 15, paused: !active)) { _ in
                    live(model.engine.loudness, target: target, active: active)
                }
            }
            .padding(PanelHeader.padding)
        }
    }

    @ViewBuilder private func result(target: Double) -> some View {
        let r = model.currentProjectLoudness
        let stale = r == nil && model.panelState.projectLoudness != nil
        VStack(alignment: .leading, spacing: 10) {
            Text("Whole project").noirCaption()
            if let r {
                let v = Self.verdict(r.integrated, target: target)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(LoudnessReadoutView.num(r.integrated)).font(.system(size: 30).monospacedDigit()).foregroundStyle(Noir.ink)
                    Text("LUFS").noirCaption()
                }
                Label(v.words, systemImage: v.onTarget ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(v.onTarget ? Noir.ok : Noir.warn)
                if r.truePeak > -1 {
                    Label(String(format: "Peaks reach %@ dBTP, above −1: the loudest moments may distort when encoded.", LoudnessReadoutView.num(r.truePeak)), systemImage: "exclamationmark.triangle.fill")
                        .font(Noir.detailFont).foregroundStyle(Noir.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(stale ? "The project changed since it was measured." : "Measure the whole mix as it will export, without playing it.")
                    .font(Noir.detailFont).foregroundStyle(Noir.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(r, target: target) }
                VStack(alignment: .leading, spacing: 8) { buttons(r, target: target) }
            }
            if let r {
                NoirRow("Loudness range") { Text(String(format: "%.1f LU", r.range)).font(Noir.label(11)).foregroundStyle(Noir.ink2) }
                NoirRow("True peak") { Text("\(LoudnessReadoutView.num(r.truePeak)) dBTP").font(Noir.label(11)).foregroundStyle(Noir.ink2) }
            }
        }
        .padding(12)
        .noirCard()
        .accessibilityElement(children: .contain)
    }

    /// Match to Target comes first when the project is off target: it is the next step.
    @ViewBuilder private func buttons(_ r: ProjectLoudness?, target: Double) -> some View {
        if let r, !Self.verdict(r.integrated, target: target).onTarget, LoudnessReadoutView.measured(r.integrated) {
            Button("Match to Target") { model.matchLoudnessToTarget() }
                .buttonStyle(.noirProminent)
                .help(String(format: "Change the master volume by %+.1f dB", target - r.integrated))
        }
        if r == nil {
            Button("Measure Whole Project") { model.measureWholeProjectLoudness() }
                .buttonStyle(.noirProminent)
                .disabled(model.panelState.isMeasuringLoudness || model.project.duration <= 0)
        } else {
            Button("Measure Again") { model.measureWholeProjectLoudness() }
                .buttonStyle(.noir)
                .disabled(model.panelState.isMeasuringLoudness)
        }
    }

    @ViewBuilder private func live(_ l: LoudnessReadout, target: Double, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("While playing").noirCaption()
            if LoudnessReadoutView.measured(l.integrated) || active {
                NoirLCD(radius: Noir.radiusCard, padding: EdgeInsets(top: 10, leading: 12, bottom: 8, trailing: 12)) {
                    LoudnessReadoutView(readout: l, target: target, s: 0.85)
                }
                .frame(height: 96)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loudness while playing")
                .accessibilityValue(Text(LoudnessReadoutView.spoken(l, target: target)))
            } else {
                Text("Play to see the loudness of what you hear.").font(Noir.detailFont).foregroundStyle(Noir.ink2)
            }
        }
    }
}

/// Live spectrum and stereo scope (P-41). While playing both read what is heard (the engine's output);
/// stopped, they read the audio at the playhead. One read per frame, and the analysis runs off the main
/// thread. Side by side when wide, stacked when narrow.
struct AnalysisPanel: View {
    @Bindable var model: DocumentModel
    @State private var frame = AnalysisFrame()

    struct AnalysisFrame: Sendable {
        var spectrum: MeasureKit.SpectrumResult?
        var points: [SIMD2<Float>] = []
        var correlation: Double?
    }

    /// The analysis of one window of audio; runs on any thread.
    nonisolated static func analyse(_ w: [[Float]], sampleRate: Double) -> AnalysisFrame {
        guard let first = w.first, first.count >= 1024 else { return AnalysisFrame() }
        var f = AnalysisFrame()
        f.spectrum = MeasureKit.SpectrumAnalyzer.compute(channels: w, sampleRate: sampleRate, size: first.count >= 4096 ? 4096 : 1024, window: .hann, algorithm: .spectrum, logFrequency: true)
        if w.count > 1 {
            f.points = MeasureKit.StereoAnalysis.vectorscope(left: w[0], right: w[1], maxPoints: 1024).map { SIMD2(Float($0.side), Float($0.mid)) }
            f.correlation = MeasureKit.StereoAnalysis.measure(left: w[0], right: w[1]).correlation
        }
        return f
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                spectrum.frame(minWidth: 260)
                vectorscope.frame(width: 180)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    spectrum.frame(height: 160)
                    vectorscope.frame(maxWidth: 220)
                }
            }
        }
        .padding(PanelHeader.padding)
        .task(id: "\(model.isPlaying)\(model.playheadPosition)") { await refresh() }
    }

    private func refresh() async {
        let rate = model.project.sampleRate
        if model.isPlaying {
            while !Task.isCancelled {
                let w = model.engine.outputWindow()
                frame = await Task.detached(priority: .userInitiated) { Self.analyse(w, sampleRate: rate) }.value
                try? await Task.sleep(for: .milliseconds(50))
            }
        } else {
            let t = model.playheadPosition
            let w = model.selectionSamples(range: TimeRange(t, t + 4096 / rate), maxSeconds: 1) ?? []
            frame = await Task.detached(priority: .userInitiated) { Self.analyse(w, sampleRate: rate) }.value
        }
    }

    private var spectrum: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Spectrum").noirCaption(10.5, color: Noir.ink)
                Spacer()
                if let r = frame.spectrum { Text(String(format: "PEAK %.0f HZ %@", r.peakFrequency, r.peakNote)).noirCaption(10) }
            }
            if let r = frame.spectrum {
                ResponseGraphView(curve: r.curve)
            } else {
                NoirEmptyState("Play, or put the playhead over audio, to see its spectrum.", systemImage: "chart.bar.xaxis")
            }
        }
    }

    private var vectorscope: some View {
        let pts = frame.points
        let corr = frame.correlation
        return VStack(alignment: .leading, spacing: 6) {
            Text("Stereo").noirCaption(10.5, color: Noir.ink)
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = min(size.width, size.height) / 2 - 4
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Noir.hairline))
                ctx.stroke(Path { p in p.move(to: CGPoint(x: c.x, y: c.y - r)); p.addLine(to: CGPoint(x: c.x, y: c.y + r)) }, with: .color(Noir.hairline))
                ctx.stroke(Path { p in p.move(to: CGPoint(x: c.x - r, y: c.y)); p.addLine(to: CGPoint(x: c.x + r, y: c.y)) }, with: .color(Noir.hairline))
                for pt in pts {
                    let x = c.x + CGFloat(pt.x) * r, y = c.y - CGFloat(pt.y) * r
                    ctx.fill(Path(CGRect(x: x, y: y, width: 1.5, height: 1.5)), with: .color(Noir.ink.opacity(0.6)))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(Noir.card))
            .accessibilityHidden(true)
            HStack {
                Text("Correlation").noirCaption(10)
                Spacer()
                if let c = corr, c < 0 { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(Noir.warn) }
                Text(corr.map { String(format: "%+.2f", $0) } ?? "–").font(Noir.label(11)).foregroundStyle((corr ?? 1) < 0 ? Noir.warn : Noir.ink)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Phase correlation")
        }
    }
}

/// Large meters (floating by default): playback and recording, with a dB scale under them.
struct MetersPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Playback").noirCaption()
            LevelMeterView(isActive: model.meterSource?.isActive ?? false, vertical: false, style: model.settings.prefs.interface.meterStyle,
                           label: "Playback level",
                           read: { [weak model] in model?.meterSource?.playbackLevels ?? .silent }, onResetClip: { [weak model] in model?.meterSource?.resetClip(track: nil) })
                .frame(height: 24)
            Text("Recording").noirCaption()
            LevelMeterView(isActive: model.meterSource?.isActive ?? false, vertical: false, style: model.settings.prefs.interface.meterStyle,
                           label: "Recording level",
                           read: { [weak model] in model?.meterSource?.recordingLevels ?? .silent })
                .frame(height: 24)
            GeometryReader { geo in
                ForEach([-60, -48, -36, -24, -12, -6, 0], id: \.self) { db in
                    Text(db == 0 ? "0" : "−\(-db)").font(Noir.label(10)).foregroundStyle(Noir.ink2).fixedSize()
                        .position(x: geo.size.width * MeterCanvas.position(Float(pow(10, Double(db) / 20))), y: 8)
                }
            }
            .frame(height: 16)
            .padding(.horizontal, 6)
            .accessibilityHidden(true)
        }
        .padding(12)
    }
}

/// Play at Speed: speed, pitch and the three ways to play. Wraps when narrow.
struct PlayAtSpeedPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    NoirSlider("Playback speed", value: Binding(get: { model.playSpeedSetting }, set: { model.playSpeedSetting = $0 }), in: 0.25...3, step: 0.05,
                               defaultValue: 1, valueText: { String(format: "%.2f×", $0) })
                    Button("1×") { model.playSpeedSetting = 1 }.buttonStyle(.noirCompact).help("Normal speed")
                }
                Toggle("Keep the pitch", isOn: Bindable(model.settings).prefs.playback.playAtSpeedPreservesPitch)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { buttons }
                    VStack(alignment: .leading, spacing: 8) { buttons }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder private var buttons: some View {
        let pitch = model.settings.prefs.playback.playAtSpeedPreservesPitch
        Button { model.playAtSpeed(model.playSpeedSetting, preservePitch: pitch) } label: { Label("Play at Speed", systemImage: "play.fill") }
            .buttonStyle(.noirProminent)
        Button { model.playAtSpeed(model.playSpeedSetting, preservePitch: pitch, looping: true) } label: { Label("Loop", systemImage: "repeat") }
            .buttonStyle(.noir)
        Button { model.playAtSpeed(model.playSpeedSetting, preservePitch: pitch, cutPreview: true) } label: { Label("Cut Preview", systemImage: "scissors") }
            .buttonStyle(.noir)
    }
}

/// Lyrics: label text at the playhead, large, with the lines before and after.
struct KaraokePanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !model.isPlaying)) { _ in lyrics }
            .padding(16)
    }

    private var labels: [MarkerLabel] { model.project.tracks.filter { $0.kind == .label }.flatMap(\.labels).sorted { $0.start < $1.start } }

    private var lyrics: some View {
        let t = model.playheadTime
        let all = labels
        let idx = all.lastIndex { $0.start <= t } ?? -1
        return VStack(spacing: 10) {
            if all.isEmpty {
                NoirEmptyState("Add markers with the words; they scroll here in time with playback.", systemImage: "music.mic") {
                    Button("Add Marker") { model.addLabelAtSelection() }.buttonStyle(.noir)
                }
            } else {
                if idx > 0 { Text(all[idx - 1].text).font(.title3).foregroundStyle(Noir.ink2) }
                if idx >= 0 {
                    let l = all[idx]
                    let next = idx + 1 < all.count ? all[idx + 1].start : l.end
                    let span = max((l.isPoint ? next : l.end) - l.start, 0.01)
                    let progress = min(max((t - l.start) / span, 0), 1)
                    Text(l.text).font(.system(size: 26, weight: .semibold)).foregroundStyle(Noir.ink).multilineTextAlignment(.center)
                        .overlay(alignment: .bottomLeading) {
                            GeometryReader { g in Capsule().fill(Noir.ink).frame(width: g.size.width * progress, height: 3).offset(y: g.size.height + 4) }
                        }
                } else {
                    Text("♪").font(.system(size: 26)).foregroundStyle(Noir.ink2)
                }
                if idx + 1 < all.count { Text(all[idx + 1].text).font(.title3).foregroundStyle(Noir.ink2) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.2), value: idx)
    }
}
