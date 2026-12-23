import SoniqueCore
import SoniqueDSP
import SwiftUI

/// The Quick Start demo project and its coach marks.
@MainActor
public enum QuickStart {
    /// Help › Open the Demo Project: a new project with a synthesized 90 s stereo music bed
    /// and a mono "voice" track with labels (deterministic, generated on open).
    public static func openDemo(host: (any AppHost)?) {
        // A demo that is already open comes forward and starts again at step 1 (A-11).
        if let open = host?.allDocumentModels().first(where: { $0.displayName == "Demo Project" && $0.project.duration > 0 }) {
            open.trackArea?.laneView.window?.makeKeyAndOrderFront(nil)
            open.quickStartStep = 0
            return
        }
        guard let doc = host?.makeNewDocument() else { return }
        doc.displayName = "Demo Project"
        Task { @MainActor in
            do {
                let store = doc.store.blocks
                let rate = doc.project.sampleRate
                let (bed, voice) = try await doc.runWithProgress("Preparing the demo") { _ in
                    (try DemoAudio.musicBed(rate: rate).map { try store.writeSequence($0) }, try store.writeSequence(DemoAudio.voice(rate: rate)))
                }
                doc.edit("Demo Project") { p, s in
                    var music = Track.audio(name: "Music", channels: 2, color: .orange)
                    music.gainDB = -6
                    music.clips = [Clip(name: "Music", start: 0, sampleRate: rate, channels: bed)]
                    var v = Track.audio(name: "Voice", channels: 1, color: .indigo)
                    v.clips = [Clip(name: "Voice", start: 4, sampleRate: rate, channels: [voice])]
                    var labels = Track.labels(name: "Chapters")
                    labels.labels = DemoAudio.chapters.map { Label(start: $0.0 + 4, end: $0.1 + 4, text: $0.2) }
                    p.tracks = [v, music, labels]
                    p.metadata.title = "Demo Project"
                    p.metadata.artist = "Sonique"
                    s.setCursor(0)
                    s.trackIDs = [v.id]
                }
                // The demo is where the project starts: Undo must not take it back to an empty project.
                doc.store.replaceHistory(UndoHistory(initial: doc.store.project, selection: doc.store.selection, name: "Opened Demo Project"))
                doc.fitToWidth()
                doc.quickStartStep = 0
            } catch { doc.present(error) }
        }
    }
}

/// Procedural demo audio.
enum DemoAudio {
    static let chapters: [(Double, Double, String)] = [(0, 20, "Welcome"), (20, 44, "The story"), (44, 70, "Behind the scenes"), (70, 84, "Wrap-up")]

    /// A gentle chord progression with a soft pulse, 90 s stereo.
    static func musicBed(rate: Double) -> [[Float]] {
        let n = Int(90 * rate)
        var l = [Float](repeating: 0, count: n), r = l
        let chords: [[Double]] = [[220, 277.18, 329.63], [196, 246.94, 293.66], [174.61, 220, 261.63], [196, 246.94, 329.63]]
        let bar = 4.0
        var rng = FastRandom(seed: 42)
        for i in 0..<n {
            let t = Double(i) / rate
            let chord = chords[Int(t / bar) % chords.count]
            let inBar = t.truncatingRemainder(dividingBy: bar)
            let pad = chord.enumerated().reduce(0.0) { acc, e in acc + sin(2 * .pi * e.element * t + Double(e.offset)) * (0.18 - Double(e.offset) * 0.03) }
            let swell = 0.6 + 0.4 * sin(.pi * inBar / bar)
            let beat = t.truncatingRemainder(dividingBy: 0.5)
            let kick = exp(-beat * 22) * sin(2 * .pi * (55 + 90 * exp(-beat * 30)) * t) * 0.5
            let hat = (beat > 0.25 && beat < 0.27) ? Double(rng.bipolar()) * 0.05 : 0
            let fade = min(1, t / 3) * min(1, (90 - t) / 4)
            let s = (pad * swell + kick) * fade
            l[i] = Float((s + hat) * 0.8)
            r[i] = Float((s * 0.95 - hat) * 0.8)
        }
        return [l, r]
    }

    /// A voice-like buzz shaped by vowel formants, in phrases with pauses (84 s mono).
    static func voice(rate: Double) -> [Float] {
        let n = Int(84 * rate)
        var out = [Float](repeating: 0, count: n)
        let formants: [[Double]] = [[730, 1090], [270, 2290], [300, 870], [660, 1720], [530, 1840]]
        var phase = 0.0
        var states = [BiquadState](repeating: BiquadState(), count: 2)
        var coeffs = [BiquadCoefficients](repeating: .identity, count: 2)
        var vowel = -1
        for i in 0..<n {
            let t = Double(i) / rate
            let phrase = t.truncatingRemainder(dividingBy: 4)
            guard phrase < 3 else { continue }
            let syllable = Int(t * 4)
            let v = syllable % formants.count
            if v != vowel {
                vowel = v
                coeffs = formants[v].map { BiquadCoefficients.design(.bandPass, frequency: $0, sampleRate: rate, q: 6) }
            }
            let f0 = 120 + 25 * sin(2 * .pi * 0.7 * t) + 10 * sin(2 * .pi * 3 * t)
            phase += f0 / rate
            if phase >= 1 { phase -= 1 }
            let saw = 2 * phase - 1
            let env = sin(.pi * (t * 4).truncatingRemainder(dividingBy: 1)) * min(1, phrase * 8) * min(1, (3 - phrase) * 8)
            var s = 0.0
            for k in 0..<2 { s += states[k].tick(saw, coeffs[k]) }
            out[i] = Float(s * env * 0.9)
        }
        return out
    }
}

extension DocumentModel {
    /// Help › Quick Start: always the demo project, never your own audio (A-11).
    public func startQuickStart() { QuickStart.openDemo(host: AppController.shared.host) }
}

/// The Quick Start coach: one card per step, placed beside the control the step is about, with Back,
/// Next and End. Steps also advance by themselves when the user does what they say, counting only what
/// happens after the step is shown (A-23).
struct QuickStartCoach: View {
    @Bindable var model: DocumentModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The project's revision when the current step appeared.
    @State private var shownAt: Int?

    struct Step {
        let title: String
        let body: String
        let icon: String
    }

    /// The steps, with shortcuts read from the current keymap.
    @MainActor static var steps: [Step] {
        func key(_ id: CommandID) -> String { ConsoleShortcuts.display(id).map { " (\($0))" } ?? "" }
        return [
            Step(title: "Select", body: "Choose Range above the timeline, then drag across Voice to select a few seconds. Start and End show the exact selection.", icon: "cursorarrow"),
            Step(title: "Split", body: "Choose Edit, then Split\(key("edit.split")). The clip splits at both edges of your selection.", icon: "scissors"),
            Step(title: "Fade out", body: "Choose Edit, then Fade Out. Undo\(key("edit.undo")) takes it back.", icon: "sparkles"),
            Step(title: "Play", body: "Press Play\(key("transport.playStop")) at the top of the window. The playhead and the meters follow along; press it again to pause.", icon: "play.fill"),
            Step(title: "Export", body: "Press Export at the top right to save an MP3, WAV and more, with chapters from the markers.", icon: "square.and.arrow.up"),
        ]
    }

    var body: some View {
        if let step = model.quickStartStep, step < Self.steps.count {
            GeometryReader { geo in
                // The coach sits in an inset overlay; everything it points at is in window coordinates.
                let origin = geo.frame(in: .global).origin
                let window = CGSize(width: origin.x + geo.size.width + 24, height: origin.y + geo.size.height)
                let reported = step < Target.allCases.count ? model.coachFrames[Target.allCases[step]] : nil
                let target = (reported
                    ?? Self.target(step: step, window: window, headerWidth: CGFloat(model.timeline.headerColumnWidth))).offsetBy(dx: -origin.x, dy: -origin.y)
                let cardRect = Self.cardFrame(for: target, in: geo.size)
                ZStack(alignment: .topLeading) {
                    Color.clear
                    RoundedRectangle(cornerRadius: Noir.radiusCard + 2, style: .continuous)
                        .strokeBorder(Noir.ink.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        .frame(width: target.width + 8, height: target.height + 8)
                        .position(x: target.midX, y: target.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    card(step)
                        .frame(width: cardRect.width)
                        .position(x: cardRect.midX, y: cardRect.midY)
                }
            }
            .transition(.opacity)
            .animation(Motion.adaptive(reduceMotion, Motion.standard), value: step)
            .onAppear { shownAt = model.store.revision }
            .onChange(of: step) { _, _ in shownAt = model.store.revision }
            .onChange(of: model.store.revision) { _, _ in advanceIfDone(step) }
            .onChange(of: model.selection) { _, _ in advanceIfDone(step) }
            .onChange(of: model.isPlaying) { _, _ in advanceIfDone(step) }
            .onChange(of: model.sheet) { _, _ in advanceIfDone(step) }
        }
    }

    private func card(_ step: Int) -> some View {
        let s = Self.steps[step]
        let last = step == Self.steps.count - 1
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: s.icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Noir.ink)
                    .frame(width: 32, height: 32)
                    .background(Noir.trayShape.fill(Noir.key))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Step \(step + 1) of \(Self.steps.count)").noirCaption()
                    Text(s.title).font(Noir.sheetTitleFont).foregroundStyle(Noir.ink)
                }
            }
            Text(s.body).font(.body).foregroundStyle(Noir.ink).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                // Only End ends the tour: Esc keeps clearing the selection in the editor (A-23).
                Button("End") { model.quickStartStep = nil }
                    .buttonStyle(.noirCompact)
                    .help("End the Quick Start. Reopen it from Help.")
                Spacer(minLength: 4)
                Button("Back") { model.quickStartStep = max(step - 1, 0) }
                    .buttonStyle(.noirCompact)
                    .disabled(step == 0)
                Button(last ? "Done" : "Next") { model.quickStartStep = last ? nil : step + 1 }
                    .buttonStyle(NoirKeyStyle(.prominent, size: .small))
            }
        }
        .padding(16)
        .noirFloatingSurface(RoundedRectangle(cornerRadius: Noir.radiusSheet, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Quick Start, step \(step + 1) of \(Self.steps.count): \(s.title)"))
    }

    /// The controls the steps are about, one per step, in order.
    enum Target: CaseIterable, Hashable { case range, edit, fade, play, export }

    /// Where a step's control is, in window coordinates, until the control itself has reported its place.
    static func target(step: Int, window: CGSize, headerWidth: CGFloat) -> CGRect {
        let bar = ConsoleMetrics.titleBarHeight, edge = ConsoleMetrics.gutter
        switch step {
        case 0: return CGRect(x: edge, y: bar + 6, width: 96, height: 28)
        case 1, 2: return CGRect(x: edge + 160, y: bar + 6, width: 64, height: 28)
        case 3: return CGRect(x: window.width / 2 - 100, y: (bar - 28) / 2, width: 38, height: 28)
        default: return CGRect(x: window.width - edge - 88, y: (bar - 28) / 2, width: 88, height: 28)
        }
    }

    /// Where the card goes: above a target in the lower half, below one in the upper half, kept inside.
    static func cardFrame(for target: CGRect, in size: CGSize) -> CGRect {
        let w: CGFloat = 320, h: CGFloat = 190
        let below = target.midY < size.height / 2
        var y = below ? target.maxY + 18 : target.minY - 18 - h
        var x = target.midX - w / 2
        x = min(max(x, 12), max(size.width - w - 12, 12))
        y = min(max(y, 12), max(size.height - h - 12, 12))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func advanceIfDone(_ step: Int) {
        let history = model.store.history
        let newer = model.store.revision > (shownAt ?? .max)
        let done = Self.stepIsDone(step, selectionIsCursor: model.selection.isCursor, lastEdit: history.currentEntry.name,
                                   editedSinceShown: newer, isPlaying: model.isPlaying, exportOpen: { if case .export = model.sheet { return true }; return false }())
        if done { model.quickStartStep = step + 1 < Self.steps.count ? step + 1 : nil }
    }

    /// Whether the user did what a step asks. Edits count only when made after the step appeared, so Back
    /// doesn't jump forward again; the last step finishes when the Export sheet opens.
    static func stepIsDone(_ step: Int, selectionIsCursor: Bool, lastEdit: String, editedSinceShown: Bool, isPlaying: Bool, exportOpen: Bool) -> Bool {
        switch step {
        case 0: !selectionIsCursor
        case 1: editedSinceShown && lastEdit == CommandRegistry.title("edit.split")
        case 2: editedSinceShown && lastEdit.contains("Fade")
        case 3: isPlaying
        case 4: exportOpen
        default: false
        }
    }
}

extension View {
    /// Reports this control's place in the window to the Quick Start.
    func coachTarget(_ targets: QuickStartCoach.Target..., in model: DocumentModel) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            for t in targets { model.coachFrames[t] = frame }
        }
    }
}
