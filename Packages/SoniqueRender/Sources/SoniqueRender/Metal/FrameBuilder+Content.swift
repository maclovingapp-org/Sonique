import CoreGraphics
import Foundation
import SoniqueCore

extension FrameBuilder {
    /// Visible source-sample range of a clip on screen.
    func visibleSamples(_ source: ClipSource) -> (Double, Double) {
        let a = max(source.visible.lowerBound, source.sample(at: scene.time(forX: 0)))
        let b = min(source.visible.upperBound, source.sample(at: scene.time(forX: Double(size.width))))
        return (a, b)
    }

    /// Constant clip gain when there is no automation or fade (the common case).
    func constantGain(_ clip: Clip) -> Float? {
        guard clip.envelope.isFlat, clip.fadeIn.length <= 0, clip.fadeOut.length <= 0 else { return nil }
        return Float(clip.gain(at: clip.start))
    }

    /// Sample-level zoom: a connected line through the samples, plus stems or dots once
    /// samples are ≥ 3 pt apart. Clipped samples are red.
    func addSamples(
        _ tc: TimelineClip, source: ClipSource, channel: Int, range: (Double, Double), area: CGRect,
        view: TrackViewSettings, amp: AmplitudeScale, colors: ClipColors, body: SIMD4<Float>, radius: Float
    ) {
        guard let store = scene.store else { return }
        let vLo = Int64(source.visible.lowerBound.rounded(.up)), vHi = Int64(source.visible.upperBound.rounded(.up))
        let lo = max(vLo, Int64(range.0.rounded(.down)) - 1)
        let hi = min(vHi, Int64(range.1.rounded(.up)) + 2, lo + 50_000)
        guard hi > lo else { return }
        let n = Int(hi - lo)
        var samples = [Float](repeating: 0, count: n)
        samples.withUnsafeMutableBufferPointer { source.read(channel: channel, store: store, from: lo, count: n, into: $0.base) }
        let gConst = constantGain(tc.clip)
        let pointsPerSample = scene.pointsPerSecond / source.samplesPerSecond
        let showMarks = pointsPerSample >= 3
        let top = area.minY, h = area.height
        let baseline = Float(amp.halfWave ? area.maxY : area.midY)
        let clipped = scene.palette.clipping
        var last: SIMD2<Float>?
        for i in 0..<n {
            let s = Double(lo + Int64(i))
            let t = source.time(ofSample: s)
            let g = gConst ?? Float(tc.clip.gain(at: t))
            let raw = samples[i]
            let x = Float(scene.x(for: t))
            let y = Float(min(max(amp.y(for: raw * g, top: top, height: h), top), area.maxY))
            let pt = SIMD2(x, y)
            if let l = last {
                segments.append(SegmentInstance(ends: SIMD4(l.x, l.y, x, y), color: colors.wave, params: SIMD4(1.5, radius, 0, 0), clip: body))
            }
            last = pt
            let isClipped = abs(raw) >= 1
            if isClipped {
                marks.append(RectInstance(SIMD4(x - 0.5, Float(top), 1, Float(h)), color: clipped.withAlpha(0.8), clip: body, clipRadius: radius))
            }
            guard showMarks else { continue }
            let color = isClipped ? clipped : colors.wave
            if view.sampleDisplay == .stemPlot {
                marks.append(RectInstance(SIMD4(x - 0.5, min(baseline, y), 1, abs(y - baseline)), color: color, clip: body, clipRadius: radius))
            }
            let r: Float = view.sampleDisplay == .stemPlot ? 2 : 2.5
            dots.append(RectInstance(SIMD4(x - r, y - r, 2 * r, 2 * r), color: color, radii: SIMD4(repeating: r), clip: body, clipRadius: radius))
        }
    }

    // MARK: Spectrogram

    /// Column spacing (power of two samples, ≥ 1/8) for a samples-per-pixel density: at least one
    /// column per pixel.
    static func spectrogramHop(samplesPerPixel spp: Double) -> Double {
        pow(2, min(24, max(-3, log2(max(spp, 1e-9)).rounded(.down))))
    }

    func addSpectrogram(_ tc: TimelineClip, source: ClipSource, channel: Int, area: CGRect, lane: TimelineLane, body: SIMD4<Float>, radius: Float, group: String) {
        touchedGroups.insert(group)
        guard let store = scene.store, let cache = tileCache, area.height >= 1, channel < source.sequences.count else { return }
        var (sA, sB) = visibleSamples(source)
        sB = min(sB, Double(source.sequences[channel].length))
        guard sB > sA else {
            requestTiles([], group: group, store: store, cache: cache)
            return
        }
        let settings = lane.view.spectrogram
        let analysis = SpectrogramAnalysis(settings)
        let hop = Self.spectrogramHop(samplesPerPixel: source.samplesPerSecond / scene.pointsPerSecond / Double(scale))
        let span = hop * Double(SpectrogramTileKey.columns)
        let t0 = Int((sA / span).rounded(.down)), t1 = min(Int(((sB - 1e-9) / span).rounded(.down)), t0 + 256)
        let fs = FrequencyScale(settings, sampleRate: source.sampleRate)
        let base = SpectrogramDraw(
            rect: .zero, clip: body,
            freq: SIMD4(Float(FrequencyScale.shaderIndex(fs.kind)), Float(fs.minHz), Float(fs.maxHz), Float(source.sampleRate / Double(analysis.fftSize))),
            tone: SIMD4(Float(settings.gainDB), Float(max(settings.rangeDB, 1)), Float(settings.highBoostDBPerDecade), RenderPipelines.colormapV(settings.colormap)),
            tex: SIMD4(Float(analysis.binsPerRow), Float(analysis.rows), radius, 1)
        )
        let seq = source.sequences[channel]
        func draw(_ key: SpectrogramTileKey, index: Int, hop h: Double, into calls: inout [SpectrogramCall]) -> Bool {
            guard let tex = cache.cachedTile(for: key)?.texture else { return false }
            let sp = h * Double(SpectrogramTileKey.columns)
            let xa = scene.x(for: source.time(ofSample: Double(index) * sp)), xb = scene.x(for: source.time(ofSample: Double(index + 1) * sp))
            var u = base
            u.rect = SIMD4(Float(xa), Float(area.minY), Float(xb - xa), Float(area.height))
            calls.append(SpectrogramCall(uniform: u, texture: tex))
            return true
        }
        var missing: [SpectrogramTileKey] = []
        var fallbacks = Set<SpectrogramTileKey>()
        for t in t0...max(t0, t1) {
            let key = SpectrogramTileKey(sequence: seq, index: t, hop: hop, analysis: analysis)
            if draw(key, index: t, hop: hop, into: &spectrogramCalls) { continue }
            missing.append(key)
            // Show a neighbouring zoom bucket's tiles underneath while this one computes.
            let coarse = SpectrogramTileKey(sequence: seq, index: t / 2, hop: hop * 2, analysis: analysis)
            if !fallbacks.contains(coarse), draw(coarse, index: t / 2, hop: hop * 2, into: &fallbackCalls) {
                fallbacks.insert(coarse)
                continue
            }
            if hop > 0.125 {
                for f in [2 * t, 2 * t + 1] {
                    let fine = SpectrogramTileKey(sequence: seq, index: f, hop: hop / 2, analysis: analysis)
                    _ = draw(fine, index: f, hop: hop / 2, into: &fallbackCalls)
                }
            }
        }
        requestTiles(missing, group: group, store: store, cache: cache)
    }

    private func requestTiles(_ keys: [SpectrogramTileKey], group: String, store: BlockStore, cache: SpectrogramTileCache) {
        if lastTileRequests[group] == keys { return }
        lastTileRequests[group] = keys
        cache.request(keys, group: group, store: store)
    }

    /// Cancels queued work for clip channels that are no longer drawn.
    func pruneTileRequests() {
        defer { touchedGroups.removeAll(keepingCapacity: true) }
        guard let cache = tileCache else { return }
        for (group, keys) in lastTileRequests where !touchedGroups.contains(group) {
            if let store = scene.store, !keys.isEmpty { cache.request([], group: group, store: store) }
            lastTileRequests[group] = nil
        }
    }
}
