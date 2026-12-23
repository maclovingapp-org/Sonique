import Foundation
import SoniqueCore
import SoniqueDSP

/// Thrown when a long task is asked to start while another one runs.
public struct TaskBusyError: LocalizedError {
    public var errorDescription: String? { "Wait for the current task to finish, or cancel it." }
}

/// Result of an analyzer run, kept for the report sheet.
public struct AnalysisRun: Identifiable, Sendable {
    public let id = UUID()
    public var effectName: String
    public var reports: [(track: String, report: AnalysisReport)]
}

extension DocumentModel {
    /// Tracks an effect applies to: selected audio tracks, else all audio tracks if allowed.
    var effectTargetTracks: [Track] {
        let selected = selectedAudioTracks
        if !selected.isEmpty { return selected }
        return selection.trackIDs.isEmpty && behavior.selectAllIfNoneSelected ? project.audioTracks : []
    }

    /// Effective selection for effects: the selection, or everything when empty and allowed.
    var effectRange: TimeRange? {
        if !selection.isCursor { return selection.range }
        guard behavior.selectAllIfNoneSelected, project.duration > 0 else { return nil }
        return TimeRange(0, project.duration)
    }

    func effectContext(for track: Track, range: TimeRange) -> EffectContext {
        var ctx = EffectContext(selectionStart: range.start, spectralRange: selection.spectralRange, noiseProfile: noiseProfile, tempo: project.tempo)
        // Auto Duck: the control track is the next audio track below.
        if let i = project.trackIndex(id: track.id),
           let control = project.tracks.dropFirst(i + 1).first(where: { $0.kind == .audio }),
           let clips = try? control.clips.map({ try $0.flattened(projectRate: project.sampleRate) }) {
            let reader = TrackTimelineReader(clips: clips, store: store.blocks, sampleRate: project.sampleRate, channelCount: control.channelCount)
            ctx.sidechain = TrackSidechain(reader: reader, regionStartFrame: Int64((range.start * project.sampleRate).rounded()))
        }
        return ctx
    }

    /// Runs a long task off the main actor with a cancellable progress HUD.
    func runWithProgress<T: Sendable>(_ title: String, _ work: @escaping @Sendable (_ progress: @escaping @Sendable (Double) -> Void) throws -> T) async throws -> T {
        // Only one long task runs at a time (S-01).
        guard hud == nil else { throw TaskBusyError() }
        let hud = ProgressHUDState(title: title, fraction: 0)
        self.hud = hud
        defer { if self.hud?.id == hud.id { self.hud = nil } }
        let task = Task.detached(priority: .userInitiated) { () throws -> T in
            try work { f in Task { @MainActor in hud.fraction = f } }
        }
        hud.cancel = { task.cancel() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// The same capsule for async work with no percentage of its own (raw imports).
    func runWithProgressAsync<T: Sendable>(_ title: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        guard hud == nil else { throw TaskBusyError() }
        let hud = ProgressHUDState(title: title, fraction: nil)
        self.hud = hud
        defer { if self.hud?.id == hud.id { self.hud = nil } }
        let task = Task.detached(priority: .userInitiated) { try await work() }
        hud.cancel = { task.cancel() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    // MARK: Effects

    /// Applies a built-in effect destructively (with undo) to the selection.
    @discardableResult
    public func applyEffect(id: String, parameters: EffectParameters) -> Task<Void, Never>? {
        guard let d = EffectRegistry.descriptor(id: id) else { return nil }
        return applyDescriptorDirectly(d, parameters: parameters)
    }

    /// Applies any descriptor (built-in or Audio Unit) to the selection.
    @discardableResult
    public func applyDescriptorDirectly(_ d: EffectDescriptor, parameters: EffectParameters) -> Task<Void, Never>? {
        switch d.kind {
        case .generator: applyGenerator(d, parameters: parameters, duration: nil)
        case .analyzer: runAnalyzer(d, parameters: parameters)
        case .effect: applyTransform(d, parameters: parameters)
        }
    }

    struct EffectJob: Sendable {
        let trackID: TrackID
        let clip: Clip
        let range: TimeRange
        let sourceStart: Int64
        let frames: Int64
        let context: EffectContext
        let parameters: EffectParameters
        var analysisSource: ProcessingSource? = nil
        var analysisFrames: Int64? = nil
    }

    struct EffectOutput: Sendable {
        let job: EffectJob
        let sequences: [SampleSequence]
    }

    /// Shared by Apply and Preview. A clip selection never includes unselected clips between its ends.
    func effectJobs(_ d: EffectDescriptor, parameters: EffectParameters) throws -> [EffectJob] {
        guard let range = effectRange else { throw EditError.nothingSelected }
        if d.requiresSpectralSelection && selection.spectralRange == nil {
            throw EditError.invalidOperation("\(d.name) needs a spectral selection. Drag on a spectrogram to make one.")
        }
        if d.requiresNoiseProfile && noiseProfile == nil {
            throw EditError.invalidOperation("Select some noise and choose Get Noise Profile first.")
        }
        var jobs = [EffectJob]()
        let rate = project.sampleRate
        for t in effectTargetTracks where !t.isLocked {
            let clips = try t.clips.filter {
                !$0.isLocked && (selection.clipIDs.isEmpty || selection.clipIDs.contains($0.id))
            }.map { try $0.flattened(projectRate: rate) }
            let analysis = TrackTimelineReader(clips: clips, store: store.blocks, sampleRate: rate, channelCount: t.channelCount)
            for flat in clips where flat.range.overlaps(range) {
                let r = TimeRange(max(range.start, flat.start), min(range.end, flat.end))
                guard r.duration > 0 else { continue }
                let a = flat.sourceIndex(at: r.start), b = flat.sourceIndex(at: r.end)
                var ctx = effectContext(for: t, range: r)
                ctx.selectionFrameCount = Int64((range.duration * rate).rounded())
                ctx.selectionFrameOffset = Int64(((r.start - range.start) * rate).rounded())
                if d.id == "sonique.repair" {
                    let req = DynamicsKit.RepairRequest(damagedStart: a, damagedLength: Int(b - a), trackLength: flat.sourceLength)
                    guard req.isValid else {
                        throw EditError.invalidOperation("Repair works on selections of up to \(DynamicsKit.RepairRequest.maximumRepairFrames) samples. Zoom in and select the click.")
                    }
                    var merged = parameters
                    for (k, v) in req.parameters.values { merged.values[k] = v }
                    jobs.append(EffectJob(trackID: t.id, clip: flat, range: r, sourceStart: req.readStart, frames: Int64(req.readLength), context: ctx, parameters: merged))
                } else {
                    var job = EffectJob(trackID: t.id, clip: flat, range: r, sourceStart: a, frames: b - a, context: ctx, parameters: parameters)
                    if d.id == "sonique.normalize" {
                        job.analysisSource = .timeline(analysis, startFrame: Int64((range.start * rate).rounded()))
                        job.analysisFrames = Int64((range.duration * rate).rounded())
                    }
                    jobs.append(job)
                }
            }
        }
        guard !jobs.isEmpty else { throw EditError.noAudioInSelection }
        return jobs
    }

    nonisolated static func renderEffectJobs(_ d: EffectDescriptor, jobs: [EffectJob], rate: Double, store: BlockStore,
                                             progress: @Sendable (Double) -> Void) throws -> [EffectOutput] {
        let total = Double(jobs.map(\.frames).reduce(0, +))
        var done = 0.0
        var out = [EffectOutput]()
        for j in jobs {
            try Task.checkCancellation()
            let base = done
            let r = try OfflineRenderer.run(descriptor: d, parameters: j.parameters, source: .sequences(j.clip.channels, start: j.sourceStart),
                frames: j.frames, sampleRate: rate, context: j.context, store: store,
                analysisSource: j.analysisSource, analysisFrames: j.analysisFrames) { f in
                    progress((base + f * Double(j.frames)) / max(total, 1))
                }
            done += Double(j.frames)
            out.append(EffectOutput(job: j, sequences: r.sequences))
        }
        return out
    }

    @discardableResult
    func applyTransform(_ d: EffectDescriptor, parameters: EffectParameters, undoName: String? = nil, alsoInSameEdit: (@MainActor (inout Project) -> Void)? = nil) -> Task<Void, Never>? {
        let jobs: [EffectJob]
        do { jobs = try effectJobs(d, parameters: parameters) }
        catch { present(error); return nil }
        let blocks = store.blocks, rate = project.sampleRate
        return Task { @MainActor in
            do {
                let outputs = try await runWithProgress("Applying \(d.name)") { progress in
                    try Self.renderEffectJobs(d, jobs: jobs, rate: rate, store: blocks, progress: progress)
                }
                commitEffect(d, outputs: outputs, undoName: undoName, alsoInSameEdit: alsoInSameEdit)
                lastEffect = (d.id, parameters)
            } catch is CancellationError { toast("\(d.name) canceled.") }
            catch { present(error) }
        }
    }

    /// Validate the complete original snapshot before changing anything, then work backwards in time.
    /// A length adjustment from one output must never invalidate another output in the same operation.
    nonisolated static func applyEffectOutputs(_ outputs: [EffectOutput], to p: inout Project) throws -> [TrackID: Double] {
        for o in outputs {
            guard let ti = p.trackIndex(id: o.job.trackID), let ci = p.tracks[ti].clipIndex(id: o.job.clip.id),
                  !p.tracks[ti].isLocked, !p.tracks[ti].clips[ci].isLocked,
                  try p.tracks[ti].clips[ci].flattened(projectRate: p.sampleRate) == o.job.clip else {
                throw EditError.invalidOperation("The selected audio changed while the effect ran. Apply it again to the current selection.")
            }
        }
        var deltas = [TrackID: Double]()
        for o in outputs.sorted(by: { $0.job.range.start > $1.job.range.start }) {
            guard let ti = p.trackIndex(id: o.job.trackID), let ci = p.tracks[ti].clipIndex(id: o.job.clip.id) else { continue }
            var clip = o.job.clip
            let oldCount = o.job.frames, newCount = o.sequences.first?.length ?? 0
            clip.channels = clip.channels.indices.map { i in
                let rep = o.sequences.isEmpty ? SampleSequence.silence(length: oldCount) : o.sequences[min(i, o.sequences.count - 1)]
                return clip.channels[i].replacing(from: o.job.sourceStart, count: oldCount, with: rep)
            }
            clip.renderCache = nil
            let delta = Double(newCount - oldCount) / clip.sampleRate
            if delta != 0 {
                let endLocal = clip.localTime(at: o.job.range.end)
                clip.envelope.points = clip.envelope.points.map { pt in
                    pt.time >= endLocal ? EnvelopePoint(time: pt.time + delta, value: pt.value, curve: pt.curve) : pt
                }
                for k in p.tracks[ti].clips.indices where k != ci && !p.tracks[ti].clips[k].isLocked && p.tracks[ti].clips[k].start >= o.job.range.end - 1e-9 {
                    p.tracks[ti].clips[k].start += delta
                }
                deltas[o.job.trackID, default: 0] += delta
            }
            clip.clampFades()
            p.tracks[ti].clips[ci] = clip
        }
        return deltas
    }

    private func commitEffect(_ d: EffectDescriptor, outputs: [EffectOutput], undoName: String? = nil, alsoInSameEdit: (@MainActor (inout Project) -> Void)? = nil) {
        edit(undoName ?? d.name) { p, s in
            let deltas = try Self.applyEffectOutputs(outputs, to: &p)
            alsoInSameEdit?(&p)
            if d.changesLength, let delta = deltas.values.max(), !s.isCursor {
                s.setRange(s.start, max(s.start, s.end + delta))
            }
        }
    }

    // MARK: Generators

    /// Where a generator's audio will go, in plain words (S-06).
    func generatorPlacementDescription() -> String {
        let tracks = selectedAudioTracks
        let where_ = tracks.isEmpty ? "a new track" : (tracks.count == 1 ? tracks[0].name : "\(tracks.count) tracks")
        if selection.isCursor {
            let at = timeline.timeFormat.format(selection.start, context: timeContext)
            return tracks.isEmpty ? "On a new track at \(at)" : "Inserted at \(at) on \(where_). Later audio moves right"
        }
        return "Replaces the selected \(Self.durationLabel(selection.duration)) on \(where_)"
    }

    /// Generates audio into the selection (replacing it) or at the cursor (inserting).
    @discardableResult
    public func applyGenerator(_ d: EffectDescriptor, parameters: EffectParameters, duration explicit: Double?) -> Task<Void, Never>? {
        let rate = project.sampleRate
        // With a selection the generated audio exactly replaces it; it never reaches past its end (S-06).
        let duration = selection.isCursor ? (explicit ?? d.intrinsicDuration?(parameters, rate) ?? 30) : selection.duration
        guard duration > 0 else { return nil }
        let start = selection.start
        let replace = !selection.isCursor
        var tracks = selectedAudioTracks
        var createdTrack: Track?
        if tracks.isEmpty {
            let t = Track.audio(name: d.name, channels: 1, color: .automatic(index: project.tracks.count))
            createdTrack = t
            tracks = [t]
        }
        let frames = Int64((duration * rate).rounded())
        let store = store.blocks
        let ctx = EffectContext(selectionStart: start, tempo: project.tempo)
        let channelCounts = tracks.map(\.channelCount)
        return Task { @MainActor in
            do {
                let results = try await runWithProgress("Generating \(d.name)") { progress in
                    try channelCounts.map { ch in
                        try OfflineRenderer.run(descriptor: d, parameters: parameters, source: .silence(channels: ch), frames: frames, sampleRate: rate, context: ctx, store: store, progress: progress).sequences
                    }
                }
                edit(d.name) { p, s in
                    if let t = createdTrack { p.tracks.append(t) }
                    for (i, t) in tracks.enumerated() {
                        guard let ti = p.trackIndex(id: t.id) else { continue }
                        if replace {
                            var tmp = s
                            tmp.setRange(start, start + duration)
                            tmp.trackIDs = [t.id]
                            try? Edit.splitDelete(&p, &tmp, behavior: behavior)
                        } else {
                            Edit.insertTime(&p, at: start, duration: duration, trackIndices: [ti])
                        }
                        let clip = Clip(name: d.name, start: start, sampleRate: rate, channels: results[i])
                        p.tracks[ti].clips.append(clip)
                    }
                    s.setRange(start, start + duration)
                    s.trackIDs = Set(tracks.map(\.id))
                }
                lastGenerator = (d.id, parameters)
            } catch is CancellationError {
                toast("\(d.name) canceled.")
            } catch {
                present(error)
            }
        }
    }

    // MARK: Analyzers

    @discardableResult
    public func runAnalyzer(_ d: EffectDescriptor, parameters: EffectParameters) -> Task<Void, Never>? {
        guard let range = effectRange else { toast("Select some audio to analyze.", style: .warning); return nil }
        let rate = project.sampleRate
        var readers = [(String, TrackTimelineReader, EffectContext)]()
        do {
            for t in effectTargetTracks {
                let clips = try t.clips.map { try $0.flattened(projectRate: rate) }
                readers.append((t.name, TrackTimelineReader(clips: clips, store: store.blocks, sampleRate: rate, channelCount: t.channelCount), effectContext(for: t, range: range)))
            }
        } catch {
            present(error)
            return nil
        }
        guard !readers.isEmpty else { return nil }
        let startFrame = Int64((range.start * rate).rounded())
        let frames = Int64((range.duration * rate).rounded())
        let store = store.blocks
        let finalReaders = readers
        return Task { @MainActor in
            do {
                let reports = try await runWithProgress("Analyzing (\(d.name))") { progress in
                    try finalReaders.compactMap { name, reader, ctx -> (String, AnalysisReport)? in
                        let r = try OfflineRenderer.run(descriptor: d, parameters: parameters, source: .timeline(reader, startFrame: startFrame), frames: frames, sampleRate: rate, context: ctx, store: store, writeOutput: false, progress: progress)
                        return r.report.map { (name, $0) }
                    }
                }
                lastAnalyzer = (d.id, parameters)
                let labels = reports.flatMap { $0.1.labels }
                if !labels.isEmpty {
                    edit(d.name) { p, _ in
                        _ = Edit.addLabels(&p, labels.map { ($0.start, $0.end, $0.text) }, offset: range.start, trackName: d.name)
                    }
                }
                let run = AnalysisRun(effectName: d.name, reports: reports.map { (track: $0.0, report: $0.1) })
                analysisRuns[run.id] = run
                if reports.contains(where: { !$0.1.lines.isEmpty || $0.1.plot != nil || $0.1.exportText != nil }) || labels.isEmpty {
                    sheet = .analysisReport(id: run.id)
                } else {
                    toast("\(d.name) added \(labels.count) markers.", style: .success)
                }
            } catch is CancellationError {
                toast("Analysis canceled.")
            } catch {
                present(error)
            }
        }
    }

    /// Effect ▸ Repeat Last Effect (⌘R) and friends.
    public func repeatLast(_ kind: EffectKind) {
        let last: (id: String, parameters: EffectParameters)? = switch kind {
        case .effect: lastEffect
        case .generator: lastGenerator
        case .analyzer: lastAnalyzer
        }
        guard let last else { return }
        applyEffect(id: last.id, parameters: last.parameters)
    }
}

extension DocumentModel {
    /// Noise Reduction step 1: captures a noise profile from the selection.
    public func captureNoiseProfile() {
        guard !selection.isCursor else { toast("Select a stretch of noise only, then choose Get Noise Profile.", style: .warning); return }
        let rate = project.sampleRate
        guard let track = effectTargetTracks.first, let clips = try? track.clips.map({ try $0.flattened(projectRate: rate) }) else { return }
        let reader = TrackTimelineReader(clips: clips, store: store.blocks, sampleRate: rate, channelCount: track.channelCount)
        let start = Int64((selection.start * rate).rounded())
        let frames = Int((selection.duration * rate).rounded())
        let builder = NoiseProfileBuilder(sampleRate: rate)
        var buf = [Float](repeating: 0, count: 65_536)
        var pos = 0
        while pos < frames {
            let n = min(buf.count, frames - pos)
            for ch in 0..<track.channelCount {
                try? buf.withMutableBase { try reader.read(channel: ch, frame: start + Int64(pos), count: n, into: $0) }
                buf.withUnsafeBufferPointer { builder.add(UnsafeBufferPointer(rebasing: $0[0..<n]), channel: ch) }
            }
            pos += n
        }
        if let p = builder.makeProfile() {
            noiseProfile = p
            toast(String(format: "Noise profile captured from %.1f s of audio.", selection.duration), style: .success)
        } else {
            toast("The selection is too short for a noise profile.", style: .warning)
        }
    }
}
