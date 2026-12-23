import CoreGraphics
import Dispatch
import Foundation
@preconcurrency import Metal
import QuartzCore

/// Encodes `TimelineScene` frames with Metal into any render target (a drawable or an offscreen
/// texture). Owns three frame arenas of shared `MTLBuffer`s (triple buffering: the CPU fills
/// arena n+1 while the GPU reads arena n) that grow geometrically and are otherwise reused.
///
/// Not thread-safe: use from one thread (the timeline view uses it on the main thread).
public final class SceneRenderer {
    public let pipelines: RenderPipelines
    public let commandQueue: any MTLCommandQueue
    let builder: FrameBuilder
    private var arenas: [FrameArena]
    private var arenaIndex = 0
    private let inflight = DispatchSemaphore(value: 3)

    /// CPU seconds spent building and encoding the last frame.
    public private(set) var lastCPUTime: Double = 0
    /// Called on an arbitrary thread when background work (waveform columns for a new zoom
    /// level) finishes, so the owner can schedule a redraw.
    public var onAsyncContent: (@Sendable () -> Void)? {
        get { builder.onAsyncContent }
        set { builder.onAsyncContent = newValue }
    }

    /// When true (default), a zoom step whose columns are not cached draws the previous zoom
    /// level for a frame while the new one computes in the background.
    public var progressiveWaveforms: Bool {
        get { builder.progressiveWaveforms }
        set { builder.progressiveWaveforms = newValue }
    }

    /// Whether the last frame contained animated content (rendering shimmer).
    public var isAnimating: Bool { builder.isAnimating }

    /// - Parameters:
    ///   - pipelines: from `RenderPipelines.load(device:)`.
    ///   - spectrogramCache: tile source (nil: spectrogram areas show their placeholder).
    public init(pipelines: RenderPipelines, spectrogramCache: SpectrogramTileCache?) throws {
        self.pipelines = pipelines
        guard let q = pipelines.device.makeCommandQueue() else { throw RenderError.resourceCreation("command queue") }
        q.label = "Sonique.Timeline"
        commandQueue = q
        builder = FrameBuilder(tileCache: spectrogramCache)
        arenas = try (0..<3).map { _ in try FrameArena(device: pipelines.device) }
    }

    /// Builds and encodes one frame into `target`, clearing it to the palette background.
    /// Returns false (encoding nothing) if all three arenas are still in use by the GPU. When it
    /// returns true the caller must commit `commandBuffer`.
    @discardableResult
    public func encode(_ scene: TimelineScene, size: CGSize, scale: CGFloat, into target: any MTLTexture, commandBuffer: any MTLCommandBuffer, time: Double = 0) -> Bool {
        guard inflight.wait(timeout: .now() + .milliseconds(50)) == .success else { return false }
        let t0 = CACurrentMediaTime()
        let interval = RenderLog.signposter.beginInterval("EncodeFrame")
        defer { RenderLog.signposter.endInterval("EncodeFrame", interval) }
        let sem = inflight
        commandBuffer.addCompletedHandler { _ in sem.signal() }

        builder.build(scene: scene, size: size, scale: scale)
        let arena = arenas[arenaIndex]
        arenaIndex = (arenaIndex + 1) % arenas.count
        let b = builder
        let ranges = arena.upload(b)

        let pass = MTLRenderPassDescriptor()
        let ca = pass.colorAttachments[0]
        ca?.texture = target
        ca?.loadAction = .clear
        ca?.storeAction = .store
        let bg = scene.palette.background
        ca?.clearColor = MTLClearColor(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z), alpha: 1)
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            lastCPUTime = CACurrentMediaTime() - t0
            return true
        }
        enc.label = "Timeline"
        var vp = Viewport(data: SIMD4(Float(size.width), Float(size.height), Float(max(scale, 1)), Float(time.truncatingRemainder(dividingBy: 10_000))))

        func drawRects(_ r: Range<Int>) {
            guard !r.isEmpty else { return }
            enc.setRenderPipelineState(pipelines.rect)
            enc.setVertexBuffer(arena.rects, offset: r.lowerBound * MemoryLayout<RectInstance>.stride, index: 0)
            enc.setVertexBytes(&vp, length: MemoryLayout<Viewport>.stride, index: 1)
            enc.setFragmentBytes(&vp, length: MemoryLayout<Viewport>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: r.count)
        }

        drawRects(ranges.under)

        let spectro = b.fallbackCalls + b.spectrogramCalls
        if !spectro.isEmpty {
            enc.setRenderPipelineState(pipelines.spectrogram)
            enc.setFragmentTexture(pipelines.colormaps, index: 1)
            enc.setVertexBytes(&vp, length: MemoryLayout<Viewport>.stride, index: 1)
            enc.setFragmentBytes(&vp, length: MemoryLayout<Viewport>.stride, index: 1)
            for call in spectro {
                var u = call.uniform
                enc.setVertexBytes(&u, length: MemoryLayout<SpectrogramDraw>.stride, index: 0)
                enc.setFragmentBytes(&u, length: MemoryLayout<SpectrogramDraw>.stride, index: 0)
                enc.setFragmentTexture(call.texture, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        if !b.waveCalls.isEmpty {
            enc.setRenderPipelineState(pipelines.wave)
            enc.setVertexBuffer(arena.waves, offset: 0, index: 0)
            enc.setVertexBytes(&vp, length: MemoryLayout<Viewport>.stride, index: 2)
            enc.setFragmentBytes(&vp, length: MemoryLayout<Viewport>.stride, index: 1)
            for call in b.waveCalls where call.count > 0 {
                var u = call.uniform
                enc.setVertexBufferOffset(call.start * MemoryLayout<SIMD4<Float>>.stride, index: 0)
                enc.setVertexBytes(&u, length: MemoryLayout<WaveDraw>.stride, index: 1)
                enc.setFragmentBytes(&u, length: MemoryLayout<WaveDraw>.stride, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: call.count)
            }
        }

        drawRects(ranges.marks)
        if !b.segments.isEmpty {
            enc.setRenderPipelineState(pipelines.segment)
            enc.setVertexBuffer(arena.segments, offset: 0, index: 0)
            enc.setVertexBytes(&vp, length: MemoryLayout<Viewport>.stride, index: 1)
            enc.setFragmentBytes(&vp, length: MemoryLayout<Viewport>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: b.segments.count)
        }
        drawRects(ranges.dots)
        drawRects(ranges.over)
        enc.endEncoding()
        lastCPUTime = CACurrentMediaTime() - t0
        return true
    }

    /// Number of draw calls in the last frame (diagnostics).
    public var lastDrawCallCount: Int {
        let b = builder
        let rectGroups = [b.backgrounds.count + b.under.count, b.marks.count, b.dots.count, b.over.count].filter { $0 > 0 }.count
        return rectGroups + b.fallbackCalls.count + b.spectrogramCalls.count + b.waveCalls.count + (b.segments.isEmpty ? 0 : 1)
    }
}

/// One set of per-frame GPU buffers.
final class FrameArena {
    private let device: any MTLDevice
    private(set) var rects: any MTLBuffer
    private(set) var segments: any MTLBuffer
    private(set) var waves: any MTLBuffer

    struct Ranges {
        var under: Range<Int>
        var marks: Range<Int>
        var dots: Range<Int>
        var over: Range<Int>
    }

    init(device: any MTLDevice) throws {
        self.device = device
        rects = try Self.make(device, 64 * 1024)
        segments = try Self.make(device, 64 * 1024)
        waves = try Self.make(device, 256 * 1024)
    }

    private static func make(_ device: any MTLDevice, _ bytes: Int) throws -> any MTLBuffer {
        guard let b = device.makeBuffer(length: max(bytes, 256), options: .storageModeShared) else {
            throw RenderError.resourceCreation("buffer")
        }
        return b
    }

    private func ensure(_ buffer: inout any MTLBuffer, _ bytes: Int) {
        guard bytes > buffer.length else { return }
        var n = buffer.length
        while n < bytes { n *= 2 }
        if let b = try? Self.make(device, n) { buffer = b }
    }

    /// Copies the builder's arrays into the buffers; returns the rect group ranges.
    func upload(_ b: FrameBuilder) -> Ranges {
        let rs = MemoryLayout<RectInstance>.stride
        let groups = [b.backgrounds, b.under, b.marks, b.dots, b.over]
        let total = groups.reduce(0) { $0 + $1.count }
        ensure(&rects, total * rs)
        var offset = 0
        var bounds: [Int] = [0]
        let capacity = rects.length / rs
        for g in groups {
            let n = min(g.count, capacity - offset)
            if n > 0 {
                g.withUnsafeBytes { raw in (rects.contents() + offset * rs).copyMemory(from: raw.base, byteCount: n * rs) }
            }
            offset += n
            bounds.append(offset)
        }
        copy(b.segments, into: &segments)
        copy(b.waveColumns, into: &waves)
        return Ranges(under: bounds[0]..<bounds[2], marks: bounds[2]..<bounds[3], dots: bounds[3]..<bounds[4], over: bounds[4]..<bounds[5])
    }

    private func copy<T>(_ a: [T], into buffer: inout any MTLBuffer) {
        let bytes = a.count * MemoryLayout<T>.stride
        ensure(&buffer, bytes)
        guard bytes > 0, bytes <= buffer.length else { return }
        a.withUnsafeBytes { raw in buffer.contents().copyMemory(from: raw.base, byteCount: bytes) }
    }
}
