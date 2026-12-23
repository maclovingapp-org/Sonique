import CoreGraphics
import Foundation
import SoniqueCore

extension FrameBuilder {
    /// Chunks computed synchronously per frame before switching to progressive mode.
    static var syncChunkBudget: Int { max(4, ProcessInfo.processInfo.activeProcessorCount) }

    /// Request + draw constants for one clip channel at a given column grid.
    private func waveRequest(source: ClipSource, channel: Int, store: BlockStore, grid: ColumnGrid, range: (Double, Double), base: WaveDraw) -> (WaveformRequest, WaveDraw)? {
        let cols = grid.columns(overlapping: range.0, range.1)
        guard !cols.isEmpty else { return nil }
        var u = base
        u.geom.x = Float(scene.x(for: source.time(ofSample: Double(cols.lowerBound) * grid.spc)))
        u.geom.y = Float(grid.spc / source.samplesPerSecond * scene.pointsPerSecond)
        return (WaveformRequest(source: source, channel: channel, store: store, grid: grid, columns: cols), u)
    }

    func addWaveform(
        _ tc: TimelineClip, source: ClipSource, channel: Int, area: CGRect, view: TrackViewSettings,
        colors: ClipColors, body: SIMD4<Float>, radius: Float, group: String
    ) {
        touchedGroups.insert(group)
        guard let store = scene.store, area.height >= 1, channel < source.sequences.count else { return }
        let (sA, sB) = visibleSamples(source)
        guard sB > sA else { return }
        let amp = AmplitudeScale(view)
        let samplesPerPoint = source.samplesPerSecond / max(scene.pointsPerSecond, 1e-9)
        if samplesPerPoint <= 1 {
            addSamples(tc, source: source, channel: channel, range: (sA, sB), area: area, view: view, amp: amp, colors: colors, body: body, radius: radius)
            return
        }
        let grid = ColumnGrid(spc: ColumnGrid.bucket(samplesPerPixel: samplesPerPoint / Double(scale)))
        let base = WaveDraw(
            geom: SIMD4(0, 0, Float(area.minY), Float(area.height)),
            scale: amp.shaderParams, color: colors.wave, rmsColor: colors.rms, clip: body,
            extra: SIMD4(radius, view.showRMS ? 1 : 0, 0, 0)
        )
        guard let (request, uniform) = waveRequest(source: source, channel: channel, store: store, grid: grid, range: (sA, sB), base: base) else { return }
        var fallback: (WaveformRequest, WaveDraw)?
        if let last = lastGrids[group], last != grid, last.spc > 1 {
            fallback = waveRequest(source: source, channel: channel, store: store, grid: last, range: (sA, sB), base: base)
        }
        pendingWaves.append(PendingWave(request: request, uniform: uniform, clip: tc.clip, body: body, area: area,
                                        constantGain: constantGain(tc.clip), group: group, fallback: fallback))
    }

    /// Resolves column data for every pending clip channel. Normally all missing cache chunks are
    /// computed in one parallel batch. When a zoom step leaves more chunks missing than the frame
    /// budget allows, channels whose previous zoom bucket is cached draw that (rescaled) this
    /// frame while the new bucket is computed in the background; the view redraws when it lands.
    private func resolveWaveColumns() -> [[WaveColumn]] {
        let jobs = WaveformExtractor.jobs(for: pendingWaves.map(\.request), cache: columnCache)
        let uncached = columnCache.uncached(jobs)
        if !progressiveWaveforms || uncached.count <= Self.syncChunkBudget {
            columnCache.ensure(uncached)
            for pw in pendingWaves { lastGrids[pw.group] = pw.request.grid }
        } else {
            var syncJobs: [WaveformColumnCache.Job] = []
            for i in pendingWaves.indices {
                let pw = pendingWaves[i]
                let own = WaveformExtractor.jobs(for: [pw.request], cache: columnCache)
                if columnCache.allCached(own) {
                    lastGrids[pw.group] = pw.request.grid
                } else if let (req, u) = pw.fallback, columnCache.allCached(WaveformExtractor.jobs(for: [req], cache: columnCache)) {
                    pendingWaves[i].request = req
                    pendingWaves[i].uniform = u
                } else {
                    syncJobs += own
                    lastGrids[pw.group] = pw.request.grid
                }
            }
            columnCache.ensure(syncJobs)
            let notify = onAsyncContent
            columnCache.ensureInBackground(uncached) { notify?() }
        }
        return pendingWaves.map { WaveformExtractor.assemble($0.request, cache: columnCache) }
    }

    /// Emits instances and draw calls for all pending clip channels.
    func flushWaves() {
        defer { lastGrids = lastGrids.filter { touchedGroups.contains($0.key) } }
        guard !pendingWaves.isEmpty else { return }
        let results = resolveWaveColumns()
        let clipColor = scene.palette.clipping.withAlpha(0.9)
        for (pw, cols) in zip(pendingWaves, results) {
            let start = waveColumns.count
            let grid = pw.request.grid, src = pw.request.source
            let colW = pw.uniform.geom.y, x0 = pw.uniform.geom.x
            var prev: WaveColumn?
            var runStart = -1
            func closeRun(_ end: Int) {
                guard runStart >= 0 else { return }
                let x = x0 + Float(runStart) * colW
                let w = max(Float(end - runStart) * colW, Float(pixel))
                marks.append(RectInstance(SIMD4(x, Float(pw.area.minY), w, Float(pw.area.height)), color: clipColor, clip: pw.body, clipRadius: pw.uniform.extra.x))
                runStart = -1
            }
            for (i, c) in cols.enumerated() {
                guard c.count > 0 else {
                    waveColumns.append(SIMD4(0, 0, 0, 1))
                    prev = nil
                    closeRun(i)
                    continue
                }
                let k = pw.request.columns.lowerBound + i
                let g = pw.constantGain ?? Float(pw.clip.gain(at: src.time(ofSample: (Double(k) + 0.5) * grid.spc)))
                var lo = c.min, hi = c.max
                if let p = prev {
                    // Connect to the neighbour so steep slopes have no vertical gaps.
                    if lo > p.max { lo = p.max }
                    if hi < p.min { hi = p.min }
                }
                waveColumns.append(SIMD4(lo * g, hi * g, c.rms * g, 0))
                prev = c
                if c.max >= 1 || c.min <= -1 {
                    if runStart < 0 { runStart = i }
                } else {
                    closeRun(i)
                }
            }
            closeRun(cols.count)
            waveCalls.append(WaveCall(uniform: pw.uniform, start: start, count: cols.count))
        }
    }
}
