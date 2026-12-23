import CoreGraphics
import Foundation
import ImageIO
import SoniqueCore
import UniformTypeIdentifiers

/// Project waveform previews drawn with CoreGraphics (no GPU needed), for Home recents,
/// Quick Look and document icons. Audio tracks are stacked as lanes spanning the project
/// duration; each clip is a rounded body in its color with the min/max envelope of its channels.
public enum WaveformThumbnail {
    /// PNG data of a `size`-pixel preview, or nil if drawing failed.
    public static func png(project: Project, store: BlockStore, size: CGSize, isDark: Bool) -> Data? {
        guard let image = image(project: project, store: store, size: size, isDark: isDark) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// The preview as a CGImage (`size` in pixels).
    public static func image(project: Project, store: BlockStore, size: CGSize, isDark: Bool) -> CGImage? {
        let w = max(1, Int(size.width.rounded())), h = max(1, Int(size.height.rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let interval = RenderLog.signposter.beginInterval("Thumbnail")
        defer { RenderLog.signposter.endInterval("Thumbnail", interval) }
        // Top-left origin like the timeline.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let palette: RenderPalette = isDark ? .noir : .light
        ctx.setFillColor(cg(palette.laneBackground))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let tracks = Array(project.audioTracks.filter { !$0.clips.isEmpty }.prefix(8))
        let duration = max(project.duration, 1e-3)
        guard !tracks.isEmpty else {
            ctx.setFillColor(cg(palette.separator))
            ctx.fill(CGRect(x: 0, y: CGFloat(h) / 2 - 0.5, width: CGFloat(w), height: 1))
            return ctx.makeImage()
        }
        let gap: CGFloat = tracks.count > 1 ? max(1, CGFloat(h) * 0.02) : 0
        let laneH = (CGFloat(h) - gap * CGFloat(tracks.count - 1)) / CGFloat(tracks.count)
        let pps = Double(w) / duration
        for (i, track) in tracks.enumerated() {
            let top = CGFloat(i) * (laneH + gap)
            for clip in track.clips {
                let color = RenderPalette.color(for: clip.color, track: track.color)
                drawClip(clip, color: color, top: top, height: laneH, pps: pps, width: w, project: project, store: store, palette: palette, isDark: isDark, in: ctx)
            }
        }
        return ctx.makeImage()
    }

    /// Whole-project overview for the console's overview strip: every audio clip of every track drawn
    /// into one lane as thin bars in `color` on a transparent background (`size` in pixels).
    public static func overview(project: Project, store: BlockStore, size: CGSize, color: SIMD4<Float>, barStep: CGFloat = 3, barWidth: CGFloat = 1.2) -> CGImage? {
        let w = max(1, Int(size.width.rounded())), h = max(1, Int(size.height.rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let duration = max(project.duration, 1e-3)
        let pps = Double(w) / duration
        for track in project.audioTracks where !track.isMuted {
            for clip in track.clips {
                drawClip(clip, color: color, top: 0, height: CGFloat(h), pps: pps, width: w, project: project, store: store,
                         palette: .noir, isDark: true, in: ctx, mono: color, barStep: barStep, barWidth: barWidth)
            }
        }
        return ctx.makeImage()
    }

    private static func drawClip(
        _ clip: Clip, color: SIMD4<Float>, top: CGFloat, height: CGFloat, pps: Double, width: Int,
        project: Project, store: BlockStore, palette: RenderPalette, isDark: Bool, in ctx: CGContext,
        mono: SIMD4<Float>? = nil, barStep: CGFloat = 0, barWidth: CGFloat = 1
    ) {
        let tc = TimelineClip(clip: clip, headerHeight: 0, color: color)
        let source = ClipSource(clip: tc, projectRate: project.sampleRate)
        let x0 = source.timelineStart * pps, x1 = source.timelineEnd * pps
        guard x1 > x0 else { return }
        let body = CGRect(x: x0, y: top, width: x1 - x0, height: height)
        let radius = mono == nil ? min(height * 0.1, body.width / 2, 5) : 0
        if mono == nil {
            ctx.setFillColor(cg(palette.solidClips ? color : color.withAlpha(0.16).over(palette.laneBackground)))
            ctx.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }

        let spc = source.samplesPerSecond / pps
        let grid = ColumnGrid(spc: max(spc, 1e-6))
        let cols = grid.columns(overlapping: source.visible.lowerBound, source.visible.upperBound)
        guard !cols.isEmpty, spc > 0 else { return }
        let requests = (0..<source.sequences.count).map {
            WaveformRequest(source: source, channel: $0, store: store, grid: grid, columns: cols)
        }
        let results = WaveformExtractor.columns(requests)
        let black = SIMD4<Float>(0, 0, 0, 1)
        let wave = mono ?? (palette.solidClips ? RenderPalette.tint(color) : color.mixed(with: black, 0.3).withAlpha(1))
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        ctx.setFillColor(cg(wave))
        let mid = top + height / 2, half = height / 2 * 0.92
        let colW = grid.spc / source.samplesPerSecond * pps
        var lastBar = -CGFloat.infinity
        for (i, k) in cols.enumerated() {
            var lo: Float = .infinity, hi: Float = -.infinity
            for r in results where r[i].count > 0 {
                lo = min(lo, r[i].min)
                hi = max(hi, r[i].max)
            }
            guard lo <= hi else { continue }
            let g = Float(clip.gain(at: source.time(ofSample: (Double(k) + 0.5) * grid.spc)))
            let yTop = mid - CGFloat(min(max(hi * g, -1), 1)) * half
            let yBot = mid - CGFloat(min(max(lo * g, -1), 1)) * half
            let x = source.time(ofSample: Double(k) * grid.spc) * pps
            if barStep > 0 {
                guard x - lastBar >= barStep else { continue }
                lastBar = x
                ctx.fill(CGRect(x: x, y: yTop, width: barWidth, height: max(yBot - yTop, 1)))
            } else {
                ctx.fill(CGRect(x: x, y: yTop, width: max(colW, 1), height: max(yBot - yTop, 1)))
            }
        }
        ctx.restoreGState()
    }

    private static func cg(_ c: SIMD4<Float>) -> CGColor {
        CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(c.w))
    }
}
