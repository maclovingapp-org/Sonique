import AppKit
import SoniqueCore
import SoniqueRender

/// State of a Draw-tool gesture: an editable copy of the visible samples of one channel.
struct DrawState {
    var trackID: TrackID
    var clipID: ClipID
    var channel: Int
    var regionStart: Int64
    var buffer: [Float]
    var lastIndex: Int64?
    var smoothing: Bool
    var singleSample: Bool
}

extension LaneInteractionView {
    func beginDrawing(_ tid: TrackID, _ cid: ClipID, channel: Int, at p: CGPoint) {
        guard timeline.samplesPerPoint(sampleRate: model.project.sampleRate) < 0.34 else {
            model.toast("Zoom in until you can see individual samples, then use Draw.", style: .warning)
            return
        }
        guard let (ti, ci) = model.project.locate(clip: cid) else { return }
        let clip = model.project.tracks[ti].clips[ci]
        if clip.needsRender(projectRate: model.project.sampleRate) {
            model.toast("Reset the clip's speed and pitch before drawing samples.", style: .warning)
            return
        }
        let vis = timeline.visibleRange
        let a = max(clip.trimStart, clip.sourceIndex(at: max(vis.start, clip.start)))
        let b = min(clip.sourceLength - clip.trimEnd, clip.sourceIndex(at: min(vis.end, clip.end)) + 1)
        // Say why drawing can't start instead of doing nothing (T-60).
        guard b > a, b - a < 200_000 else { model.toast("Zoom in further to draw on single samples", style: .warning); return }
        guard let data = try? SequenceReader(store: model.store.blocks, sequence: clip.channels[channel]).read(from: a, count: Int(b - a)) else {
            model.toast("This part of the clip can't be read for drawing. Try again after it finishes rendering.", style: .warning)
            return
        }
        let flags = NSEvent.modifierFlags
        var state = DrawState(trackID: tid, clipID: cid, channel: channel, regionStart: a, buffer: data, lastIndex: nil,
                              smoothing: flags.contains(.option), singleSample: flags.contains(.command))
        applyDraw(&state, at: p)
        drag = .drawing(state)
    }

    func continueDrawing(_ state: DrawState, at p: CGPoint, event: NSEvent) {
        guard !state.singleSample else { return }
        var s = state
        applyDraw(&s, at: p)
        drag = .drawing(s)
    }

    func endDrawing(_ state: DrawState) {
        model.store.commitPreview("Draw")
    }

    /// Sets (or smooths) samples under the pointer and previews the result.
    private func applyDraw(_ s: inout DrawState, at p: CGPoint) {
        guard let base = baseProject, let (ti, ci) = base.locate(clip: s.clipID), let lane = layout.lane(for: s.trackID) else { return }
        let track = base.tracks[ti]
        let clip = base.tracks[ti].clips[ci]
        guard let wave = geometry.contentRects(track, body: geometry.clipRect(clip, lane: lane)).waveform else { return }
        let chRect = TimelineLayout.channelRect(s.channel, of: track.channelCount, in: wave)
        let scale = AmplitudeScale(track.view)
        let idx = Int64(clip.sourcePosition(at: geometry.t(p.x)).rounded())
        let local = Int(idx - s.regionStart)
        guard local >= 0, local < s.buffer.count else { return }
        if s.smoothing {
            let r = 3
            for i in max(0, local - r)...min(s.buffer.count - 1, local + r) {
                let lo = max(0, i - 2), hi = min(s.buffer.count - 1, i + 2)
                var sum: Float = 0
                for j in lo...hi { sum += s.buffer[j] }
                s.buffer[i] = sum / Float(hi - lo + 1)
            }
        } else {
            let v = Float(scale.amplitude(forY: p.y, top: chRect.minY, height: chRect.height))
            let clamped = min(max(v, -1), 1)
            if let last = s.lastIndex, !s.singleSample {
                let l = Int(last - s.regionStart)
                let from = min(l, local), to = max(l, local)
                let v0 = s.buffer[max(0, min(l, s.buffer.count - 1))]
                for i in max(from, 0)...min(to, s.buffer.count - 1) {
                    let f = to == from ? 1 : Float(i - l) / Float(local - l)
                    s.buffer[i] = v0 + (clamped - v0) * f
                }
            }
            s.buffer[local] = clamped
        }
        s.lastIndex = idx
        let buffer = s.buffer
        let start = s.regionStart
        let channel = s.channel
        guard let ref = try? buffer.withUnsafeBufferPointer({ try model.store.blocks.writeSequence($0) }) else { return }
        model.store.preview { proj, _ in
            proj = base
            Edit.updateClip(&proj, id: s.clipID) { c in
                c.channels[channel] = c.channels[channel].replacing(from: start, count: Int64(buffer.count), with: ref)
            }
        }
    }
}
