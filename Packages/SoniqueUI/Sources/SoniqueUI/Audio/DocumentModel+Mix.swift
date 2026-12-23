import Foundation
import SoniqueAudio
import SoniqueCore
import SoniqueDSP

extension DocumentModel {
    /// Tracks ▸ Mix ▸ Mix and Render (replace) / to New Track: renders the selected tracks with
    /// their gain, pan and effects into one clip.
    public func mixAndRender(toNewTrack: Bool) {
        let tracks = selectedAudioTracks
        guard !tracks.isEmpty else { return }
        guard toNewTrack || !tracks.contains(where: { $0.isLocked || $0.clips.contains(where: \.isLocked) }) else {
            toast("Unlock the selected tracks and clips, or choose Mix into a New Track.", style: .warning)
            return
        }
        let start = tracks.map(\.startTime).min() ?? 0
        let end = tracks.map(\.endTime).max() ?? 0
        guard end > start else { return }
        // A track mix is the stereo bus result, including placement from mono sources.
        let channels = 2
        var options = MixdownOptions(range: TimeRange(start, end), trackIDs: Set(tracks.map(\.id)), includeMasterEffects: false, channelCount: channels)
        options.includeMasterGain = false
        options.includeEffectTails = true
        options.applyTimeTrack = false
        options.respectMuteSolo = false
        let source = project
        let renderOptions = options
        let store = store.blocks
        let rate = project.sampleRate
        let ids = Set(tracks.map(\.id))
        Task { @MainActor in
            do {
                let seqs = try await runWithProgress("Mixing and rendering") { _ in
                    let effects = try OfflineRenderEffects(project: source, options: renderOptions)
                    let renderer = MixdownRenderer(project: source, store: store, options: renderOptions, effectFactory: effects.factory)
                    let result = try renderer.renderToSequences(in: store)
                    try effects.validate()
                    return result
                }
                edit(toNewTrack ? "Mix and Render to New Track" : "Mix and Render") { p, s in
                    guard tracks.allSatisfy({ p.track(id: $0.id) == $0 }) else {
                        throw EditError.invalidOperation("The tracks changed while the mix ran. Mix the current tracks again.")
                    }
                    var t = Track.audio(name: toNewTrack ? "Mix" : (tracks.count == 1 ? tracks[0].name : "Mix"), channels: channels, color: tracks[0].color)
                    t.clips = [Clip(name: t.name, start: start, sampleRate: rate, channels: seqs)]
                    let index = (p.tracks.firstIndex { ids.contains($0.id) } ?? p.tracks.count)
                    if !toNewTrack { p.tracks.removeAll { ids.contains($0.id) } }
                    p.tracks.insert(t, at: toNewTrack ? p.tracks.count : min(index, p.tracks.count))
                    s.trackIDs = [t.id]
                }
            } catch is CancellationError {
                toast("Mix canceled.")
            } catch { present(error) }
        }
    }

    /// Tracks ▸ Mix ▸ Mix Stereo Down to Mono: averages each stereo clip's channels.
    public func mixStereoToMono() {
        let tracks = selectedAudioTracks.filter { $0.channelCount == 2 && !$0.isLocked && !$0.clips.contains(where: \.isLocked) }
        guard !tracks.isEmpty else { return }
        let store = store.blocks
        let rate = project.sampleRate
        let flat: [(TrackID, [Clip])]
        do {
            flat = try tracks.map { t in (t.id, try t.clips.map { try $0.flattened(projectRate: rate) }) }
        } catch { present(error); return }
        Task { @MainActor in
            do {
                let result = try await runWithProgress("Mixing stereo to mono") { _ -> [(TrackID, [Clip])] in
                    try flat.map { tid, clips in
                        (tid, try clips.map { c -> Clip in
                            guard c.channelCount > 1 else { return c }
                            let l = SequenceReader(store: store, sequence: c.channels[0]), r = SequenceReader(store: store, sequence: c.channels[1])
                            let w = SequenceWriter(store: store)
                            var pos: Int64 = 0
                            while pos < c.sourceLength {
                                try Task.checkCancellation()
                                let n = Int(min(262_144, c.sourceLength - pos))
                                var a = try l.read(from: pos, count: n)
                                let b = try r.read(from: pos, count: n)
                                b.withBase { bp in a.withMutableBase { ap in VectorOps.mixAdd(bp, into: ap, n); VectorOps.scale(ap, n, by: 0.5) } }
                                try w.append(a)
                                pos += Int64(n)
                            }
                            var m = c
                            m.channels = [try w.finish()]
                            m.renderCache = nil
                            return m
                        })
                    }
                }
                edit("Mix Stereo Down to Mono") { p, _ in
                    guard tracks.allSatisfy({ p.track(id: $0.id) == $0 }) else {
                        throw EditError.invalidOperation("The tracks changed while the conversion ran. Convert the current tracks again.")
                    }
                    for (tid, clips) in result {
                        guard let i = p.trackIndex(id: tid) else { continue }
                        p.tracks[i].channelCount = 1
                        p.tracks[i].inputChannels = [p.tracks[i].inputChannels.first ?? 0]
                        p.tracks[i].clips = clips
                    }
                }
            } catch is CancellationError {
                toast("Cancelled.")
            } catch { present(error) }
        }
    }
}
