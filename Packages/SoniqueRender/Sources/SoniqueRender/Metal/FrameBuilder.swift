import CoreGraphics
import Foundation
@preconcurrency import Metal
import SoniqueCore

/// CPU half of a frame: turns a `TimelineScene` into instance arrays and draw lists that
/// `SceneRenderer` copies into its triple-buffered Metal buffers. Arrays keep their capacity
/// between frames, so steady-state frames do not allocate.
///
/// Draw order: lane backgrounds → clip shadows/bodies/headers/placeholders/grid → spectrogram
/// tiles → waveform columns → clipping ticks and sample stems → sample lines → sample dots → overlays (clipping,
/// selection, spectral selection, rings, shimmer).
final class FrameBuilder {
    struct WaveCall {
        var uniform: WaveDraw
        var start: Int
        var count: Int
    }

    struct SpectrogramCall {
        var uniform: SpectrogramDraw
        var texture: any MTLTexture
    }

    /// A clip channel whose columns are extracted in one batch after the scene walk.
    struct PendingWave {
        var request: WaveformRequest
        var uniform: WaveDraw
        var clip: Clip
        var body: SIMD4<Float>
        var area: CGRect
        var constantGain: Float?
        /// Group key ("w/lane/clip/channel") for progressive zoom.
        var group: String
        /// The same channel at the previously drawn column grid.
        var fallback: (WaveformRequest, WaveDraw)?
    }

    var backgrounds: [RectInstance] = []
    var under: [RectInstance] = []
    /// Clipping ticks and sample stems (drawn over waveforms, under sample lines).
    var marks: [RectInstance] = []
    var dots: [RectInstance] = []
    var over: [RectInstance] = []
    var segments: [SegmentInstance] = []
    var waveColumns: [SIMD4<Float>] = []
    var waveCalls: [WaveCall] = []
    var spectrogramCalls: [SpectrogramCall] = []
    var fallbackCalls: [SpectrogramCall] = []
    private(set) var isAnimating = false

    var pendingWaves: [PendingWave] = []
    var lastTileRequests: [String: [SpectrogramTileKey]] = [:]
    var touchedGroups = Set<String>()
    /// Column grid last drawn per clip channel (fallback while a new zoom bucket computes).
    var lastGrids: [String: ColumnGrid] = [:]
    /// Draw the previous zoom bucket while a new one computes in the background.
    var progressiveWaveforms = true
    /// Called (any thread) when background work finishes and a redraw would show more.
    var onAsyncContent: (@Sendable () -> Void)?
    let tileCache: SpectrogramTileCache?
    let columnCache: WaveformColumnCache

    private(set) var scene = TimelineScene()
    private(set) var size = CGSize.zero
    private(set) var scale: CGFloat = 1

    init(tileCache: SpectrogramTileCache?, columnCache: WaveformColumnCache = .shared) {
        self.tileCache = tileCache
        self.columnCache = columnCache
    }

    var pixel: CGFloat { 1 / scale }

    func reset() {
        backgrounds.removeAll(keepingCapacity: true)
        under.removeAll(keepingCapacity: true)
        marks.removeAll(keepingCapacity: true)
        dots.removeAll(keepingCapacity: true)
        over.removeAll(keepingCapacity: true)
        segments.removeAll(keepingCapacity: true)
        waveColumns.removeAll(keepingCapacity: true)
        waveCalls.removeAll(keepingCapacity: true)
        spectrogramCalls.removeAll(keepingCapacity: true)
        fallbackCalls.removeAll(keepingCapacity: true)
        pendingWaves.removeAll(keepingCapacity: true)
        isAnimating = false
    }

    /// Builds the frame for `scene` in a view of `size` points at backing `scale`.
    func build(scene: TimelineScene, size: CGSize, scale: CGFloat) {
        reset()
        self.scene = scene
        self.size = size
        self.scale = max(scale, 1)
        let p = scene.palette
        for lane in scene.lanes {
            let top = TimelineLayout.laneTop(lane, in: scene)
            guard top + lane.height > 0, top < size.height else { continue }
            let r = SIMD4.rect(0, top, size.width, lane.height)
            backgrounds.append(RectInstance(r, color: lane.isSelected ? p.laneBackgroundSelected : p.laneBackground))
            if lane.isRecording { backgrounds.append(RectInstance(r, color: p.recordingTint)) }
            backgrounds.append(RectInstance(.rect(0, top + lane.height - pixel, size.width, pixel), color: p.separator))
            if lane.kind == .audio {
                for clip in lane.clips { addClip(clip, lane: lane, top: top) }
            }
            addGrid(top: top, height: lane.height)
            addSelection(lane: lane, top: top)
        }
        flushWaves()
        pruneTileRequests()
    }

    private func addGrid(top: CGFloat, height: CGFloat) {
        let sep = scene.palette.separator
        for g in scene.gridLines {
            let x = CGFloat(scene.x(for: g.time))
            guard x >= -1, x <= size.width + 1 else { continue }
            let a = sep.w * (0.35 + 0.65 * min(max(g.emphasis, 0), 1))
            under.append(RectInstance(.rect(x - pixel / 2, top, pixel, height), color: sep.withAlpha(a)))
        }
    }

    private func addSelection(lane: TimelineLane, top: CGFloat) {
        guard let sel = scene.timeSelection, sel.laneIDs.contains(lane.id), sel.end > sel.start else { return }
        let x0 = scene.x(for: sel.start), x1 = scene.x(for: sel.end)
        guard x1 >= 0, x0 <= size.width else { return }
        over.append(RectInstance(.rect(x0, top, max(x1 - x0, pixel), lane.height), color: scene.palette.selectionTint))
        guard scene.palette.solidClips else { return }
        // Its edges, so it reads on bright clips too.
        for x in [x0, x1 - 1] {
            over.append(RectInstance(.rect(x, top, 1, lane.height), color: scene.palette.accent.withAlpha(0.9)))
        }
    }

    // MARK: Clips

    private func addClip(_ tc: TimelineClip, lane: TimelineLane, top: CGFloat) {
        let source = ClipSource(clip: tc, projectRate: scene.projectRate)
        let x0 = CGFloat(scene.x(for: source.timelineStart)), x1 = CGFloat(scene.x(for: source.timelineEnd))
        guard x1 >= 0, x0 <= size.width, x1 > x0 else { return }
        let areas = TimelineLayout.areas(x0: x0, x1: x1, laneTop: top, lane: lane, headerHeight: tc.headerHeight)
        let body = areas.body
        guard body.height > 0 else { return }
        let p = scene.palette
        let radius = Float(min(TimelineLayout.clipCornerRadius, body.width / 2, body.height / 2))
        let radii = SIMD4<Float>(repeating: radius)
        let bodyR = SIMD4.rect(body.minX, body.minY, body.width, body.height)
        let laneBG = lane.isSelected ? p.laneBackgroundSelected : p.laneBackground
        let colors = ClipColors(clip: tc.color, laneBackground: laneBG, style: lane.view.clipStyle, isDark: scene.isDark, palette: p, isSelected: tc.isSelected)

        if tc.isSelected && !p.solidClips {
            let shadow = SIMD4.rect(body.minX, body.minY + 2, body.width, body.height)
            under.append(RectInstance(shadow, color: SIMD4(0, 0, 0, scene.isDark ? 0.55 : 0.28), radii: radii, kind: .shadow, outset: 12, width: 10))
        }
        under.append(RectInstance(bodyR, color: colors.body, radii: radii))
        if areas.header.height > 0 {
            let h = SIMD4.rect(areas.header.minX, areas.header.minY, areas.header.width, areas.header.height)
            under.append(RectInstance(h, color: colors.header, radii: SIMD4(radius, radius, 0, 0), clip: bodyR, clipRadius: radius))
        }
        if let spec = areas.spectrogram {
            // Placeholder until tiles arrive: the lane background.
            under.append(RectInstance(.rect(spec.minX, spec.minY, spec.width, spec.height), color: laneBG, clip: bodyR, clipRadius: radius))
        }

        let channels = max(lane.channelCount, 1)
        for area in [areas.waveform, areas.spectrogram].compactMap(\.self) where channels > 1 {
            for c in 1..<channels {
                let y = TimelineLayout.channelRect(c, of: channels, in: area).minY
                over.append(RectInstance(.rect(area.minX, y - pixel / 2, area.width, pixel), color: p.separator, clip: bodyR, clipRadius: radius))
            }
        }
        if let w = areas.waveform, areas.spectrogram != nil {
            over.append(RectInstance(.rect(w.minX, w.maxY - pixel / 2, w.width, pixel), color: p.separator.withAlpha(min(1, p.separator.w * 2)), clip: bodyR, clipRadius: radius))
        }

        for c in 0..<channels {
            let seqChannel = min(c, max(source.sequences.count - 1, 0))
            if let w = areas.waveform {
                addWaveform(tc, source: source, channel: seqChannel, area: TimelineLayout.channelRect(c, of: channels, in: w),
                            view: lane.view, colors: colors, body: bodyR, radius: radius, group: "w/\(lane.id)/\(tc.clip.id)/\(c)")
            }
            if let s = areas.spectrogram {
                addSpectrogram(tc, source: source, channel: seqChannel, area: TimelineLayout.channelRect(c, of: channels, in: s),
                               lane: lane, body: bodyR, radius: radius, group: "\(lane.id)/\(tc.clip.id)/\(c)")
            }
        }
        addSpectralSelection(tc, source: source, lane: lane, areas: areas, channels: channels, body: bodyR, radius: radius)

        if tc.isSelected {
            over.append(RectInstance(bodyR, color: p.solidClips ? colors.header : p.accent, radii: radii, kind: .ring, outset: 3, width: p.solidClips ? 1.5 : 2))
        }
        if tc.isRendering {
            isAnimating = true
            over.append(RectInstance(bodyR, color: SIMD4(1, 1, 1, scene.isDark ? 0.14 : 0.40), radii: radii, kind: .shimmer))
        }
    }

    private func addSpectralSelection(_ tc: TimelineClip, source: ClipSource, lane: TimelineLane, areas: TimelineLayout.ClipAreas, channels: Int, body: SIMD4<Float>, radius: Float) {
        guard let spec = areas.spectrogram, let band = scene.spectralSelection, band.highHz > band.lowHz,
              let sel = scene.timeSelection, sel.laneIDs.contains(lane.id), sel.end > sel.start else { return }
        let x0 = max(CGFloat(scene.x(for: sel.start)), spec.minX), x1 = min(CGFloat(scene.x(for: sel.end)), spec.maxX)
        guard x1 > x0 else { return }
        let scale = FrequencyScale(lane.view.spectrogram, sampleRate: source.sampleRate)
        let accent = scene.palette.accent
        for c in 0..<channels {
            let area = TimelineLayout.channelRect(c, of: channels, in: spec)
            let yTop = area.minY + scale.y(forHz: min(band.highHz, scale.maxHz), height: area.height)
            let yBot = area.minY + scale.y(forHz: max(band.lowHz, scale.minHz), height: area.height)
            guard yBot > yTop else { continue }
            let r = SIMD4.rect(x0, yTop, x1 - x0, yBot - yTop)
            over.append(RectInstance(r, color: accent.withAlpha(0.22), clip: body, clipRadius: radius))
            over.append(RectInstance(r, color: accent.withAlpha(0.9), kind: .ring, outset: 1.5, width: 1, clip: body, clipRadius: radius))
            let centre = sqrt(max(band.lowHz, 1) * band.highHz)
            let yc = Float(area.minY + scale.y(forHz: centre, height: area.height))
            segments.append(SegmentInstance(ends: SIMD4(Float(x0), yc, Float(x1), yc), color: accent.withAlpha(0.9), params: SIMD4(1, radius, 0, 0), clip: body))
        }
    }
}

/// Colors of one clip derived from its swatch, the lane background and the clip style.
struct ClipColors {
    var body: SIMD4<Float>
    var header: SIMD4<Float>
    var wave: SIMD4<Float>
    var rms: SIMD4<Float>
    var clipping: SIMD4<Float>

    init(clip: SIMD4<Float>, laneBackground bg: SIMD4<Float>, style: ClipStyle, isDark: Bool, palette: RenderPalette, isSelected: Bool = false) {
        let white = SIMD4<Float>(1, 1, 1, 1), black = SIMD4<Float>(0, 0, 0, 1)
        if palette.solidClips {
            let solid = clip.withAlpha(1)
            body = solid
            header = isSelected ? RenderPalette.tint(solid, 0.80) : solid
            wave = RenderPalette.tint(solid)
            rms = wave.mixed(with: palette.rmsTint, palette.rmsTint.w)
            clipping = palette.clipping
            return
        }
        switch style {
        case .modern:
            body = clip.withAlpha(isDark ? 0.20 : 0.14).over(bg)
            header = clip.withAlpha(isDark ? 0.55 : 0.45).over(bg)
            wave = isDark ? clip.mixed(with: white, 0.35).withAlpha(1) : clip.mixed(with: black, 0.30).withAlpha(1)
        case .classic:
            body = isDark ? .rgb(0x2A2A30) : .rgb(0xFFFFFF)
            header = clip.withAlpha(0.35).over(body)
            wave = isDark ? .rgb(0x8C8CFF) : .rgb(0x3232C8)
        case .minimal:
            body = clip.withAlpha(0.05).over(bg)
            header = clip.withAlpha(0.25).over(bg)
            wave = isDark ? clip.mixed(with: white, 0.2).withAlpha(1) : clip.mixed(with: black, 0.15).withAlpha(1)
        }
        let tint = palette.rmsTint
        rms = wave.mixed(with: tint, tint.w)
        clipping = palette.clipping
    }
}
