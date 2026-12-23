import SoniqueCore
import SoniqueDSP
import SwiftUI

extension DocumentModel {
    /// Tracks ▸ Resample: converts the selected tracks' audio to `rate` (high-quality sinc).
    public func resampleSelectedTracks(to rate: Double) {
        let tracks = selectedAudioTracks.isEmpty ? project.audioTracks : selectedAudioTracks
        let jobs = tracks.flatMap { t in t.clips.map { (t.id, $0) } }.filter { $0.1.sampleRate != rate }
        guard !jobs.isEmpty else { toast("The selected tracks are already at \(Int(rate)) Hz.", style: .info); return }
        let store = store.blocks
        let total = Double(jobs.map { $0.1.sourceLength * Int64($0.1.channelCount) }.reduce(0, +))
        Task { @MainActor in
            do {
                let results = try await runWithProgress("Resampling to \(Int(rate)) Hz") { progress in
                    var done = 0.0
                    return try jobs.map { tid, clip -> (TrackID, ClipID, [SampleSequence]) in
                        let ratio = rate / clip.sampleRate
                        let seqs = try clip.channels.map { seq -> SampleSequence in
                            let reader = SequenceReader(store: store, sequence: seq)
                            let writer = SequenceWriter(store: store)
                            let r = SincResampler(ratio: ratio, quality: .high)
                            var out = [Float]()
                            var pos: Int64 = 0
                            let expected = Int64((Double(seq.length) * ratio).rounded())
                            var written: Int64 = 0
                            while pos < seq.length {
                                try Task.checkCancellation()
                                let n = Int(min(262_144, seq.length - pos))
                                let chunk = try reader.read(from: pos, count: n)
                                chunk.withUnsafeBufferPointer { r.process($0, output: &out) }
                                try writer.append(out)
                                written += Int64(out.count)
                                out.removeAll(keepingCapacity: true)
                                pos += Int64(n)
                                done += Double(n)
                                progress(done / max(total, 1))
                            }
                            r.flush(output: &out)
                            let keep = Int(max(0, min(Int64(out.count), expected - written)))
                            try writer.append(Array(out.prefix(keep)))
                            written += Int64(keep)
                            if written < expected { try writer.append([Float](repeating: 0, count: Int(expected - written))) }
                            return try writer.finish()
                        }
                        return (tid, clip.id, seqs)
                    }
                }
                edit("Resample") { p, _ in
                    for (_, cid, seqs) in results {
                        Edit.updateClip(&p, id: cid) { c in
                            let ratio = rate / c.sampleRate
                            let start = c.start
                            c.trimStart = Int64((Double(c.trimStart) * ratio).rounded())
                            c.trimEnd = Int64((Double(c.trimEnd) * ratio).rounded())
                            c.channels = seqs
                            c.sampleRate = rate
                            c.renderCache = nil
                            c.start = start
                        }
                    }
                }
            } catch is CancellationError {
                toast("Resample canceled.")
            } catch {
                present(error)
            }
        }
    }
}

struct ResampleSheet: View {
    @Bindable var model: DocumentModel
    @State private var rate: Double
    @Environment(\.dismiss) private var dismiss

    init(model: DocumentModel) {
        self.model = model
        _rate = State(initialValue: model.project.sampleRate)
    }

    private var tracks: [Track] { model.selectedAudioTracks.isEmpty ? model.project.audioTracks : model.selectedAudioTracks }

    /// A choice that would do nothing is refused up front (S-25).
    var disabledReason: String? {
        if tracks.isEmpty { return "Add an audio track first." }
        let clips = tracks.flatMap(\.clips)
        if !clips.isEmpty && clips.allSatisfy({ $0.sampleRate == rate }) {
            return "\(tracks.count == 1 ? tracks[0].name + " is" : "These tracks are") already at \(ProjectRates.label(rate))."
        }
        return nil
    }

    var body: some View {
        NoirSheet("Resample", systemImage: "waveform.path.badge.plus", width: .small, primaryTitle: "Resample",
                  primaryDisabledReason: disabledReason, primary: {
                      model.resampleSelectedTracks(to: rate)
                      dismiss()
                  }) {
            NoirSection(footer: "Converts the audio to the new rate. Length and timing stay the same.") {
                NoirPicker("New sample rate", selection: $rate) {
                    ForEach(ProjectRates.all, id: \.self) { Text(ProjectRates.label($0)).tag($0) }
                }
                NoirRow("Tracks") { Text(tracks.count == 1 ? tracks[0].name : "\(tracks.count) tracks").foregroundStyle(Noir.ink2).lineLimit(1) }
            }
        }
    }
}
