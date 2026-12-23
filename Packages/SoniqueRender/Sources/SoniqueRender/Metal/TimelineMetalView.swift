import AppKit
@preconcurrency import Metal
import QuartzCore

/// The timeline's high-performance content layer: lane backgrounds, grid, clip bodies and
/// headers, waveforms, spectrograms, selection tints, selected-clip rings and the rendering
/// shimmer, drawn with Metal into a `CAMetalLayer`.
///
/// Drawing is on demand: setting `scene` (or a spectrogram tile arriving) un-pauses a display
/// link that draws once at the next display refresh and pauses again, so an idle timeline costs
/// no CPU and multiple changes within a frame coalesce. The link keeps running only while a clip
/// shows the rendering shimmer. The UI layers interaction, text and the playhead on top.
@MainActor
public final class TimelineMetalView: NSView {
    /// What to draw. Setting it schedules a redraw at the next display refresh.
    public var scene: TimelineScene {
        didSet { setNeedsRedraw() }
    }

    /// Called with the GPU time of each frame, in seconds (from the command buffer's GPU timestamps).
    public var onFrameTime: ((Double) -> Void)?

    /// CPU seconds spent building and encoding the last frame.
    public private(set) var lastCPUFrameTime: Double = 0

    /// Tile cache feeding spectrogram lanes (shared across views by default).
    public let spectrogramCache: SpectrogramTileCache

    private let device: (any MTLDevice)?
    private var renderer: SceneRenderer?
    private var link: CADisplayLink?
    private var needsRedraw = true
    private var tileHandlerID: UUID?
    private let startTime = CACurrentMediaTime()

    override public convenience init(frame: NSRect) {
        self.init(frame: frame, spectrogramCache: .shared)
    }

    /// - Parameter spectrogramCache: pass a dedicated cache to isolate memory budgets.
    public init(frame: NSRect, spectrogramCache: SpectrogramTileCache) {
        scene = .empty()
        self.spectrogramCache = spectrogramCache
        device = spectrogramCache.device ?? MTLCreateSystemDefaultDevice()
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        RenderMemory.startMonitoring()
        loadPipelines()
        registerTileHandler()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("TimelineMetalView is created in code") }

    override public var isFlipped: Bool { true }
    override public var isOpaque: Bool { true }
    override public var wantsUpdateLayer: Bool { true }

    override public func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.isOpaque = true
        layer.needsDisplayOnBoundsChange = false
        layer.allowsNextDrawableTimeout = true
        return layer
    }

    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    // MARK: Lifecycle

    private func loadPipelines() {
        guard let device else {
            RenderLog.logger.error("No Metal device; timeline content will not render")
            return
        }
        let cache = spectrogramCache
        Task { [weak self] in
            do {
                let p = try await RenderPipelines.load(device: device)
                guard let self else { return }
                let r = try SceneRenderer(pipelines: p, spectrogramCache: cache)
                r.onAsyncContent = { [weak self] in
                    Task { @MainActor in self?.setNeedsRedraw() }
                }
                self.renderer = r
                self.setNeedsRedraw()
            } catch {
                RenderLog.logger.error("Timeline pipelines unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func registerTileHandler() {
        let cache = spectrogramCache
        Task { [weak self] in
            let id = await cache.addTileReadyHandler { [weak self] _ in
                Task { @MainActor in self?.setNeedsRedraw() }
            }
            if let self { self.tileHandlerID = id } else { await cache.removeTileReadyHandler(id) }
        }
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else {
            if let id = tileHandlerID {
                let cache = spectrogramCache
                tileHandlerID = nil
                Task { await cache.removeTileReadyHandler(id) }
            }
            return
        }
        if tileHandlerID == nil { registerTileHandler() }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.add(to: .main, forMode: .common)
        l.isPaused = true
        link = l
        updateDrawableSize()
        setNeedsRedraw()
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
        setNeedsRedraw()
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
        setNeedsRedraw()
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func updateDrawableSize() {
        guard let ml = metalLayer else { return }
        let s = backingScale
        ml.contentsScale = s
        ml.drawableSize = CGSize(width: max(1, bounds.width * s), height: max(1, bounds.height * s))
    }

    // MARK: Drawing

    /// Schedules a redraw at the next display refresh (coalesced).
    public func setNeedsRedraw() {
        needsRedraw = true
        link?.isPaused = false
    }

    @objc private func step(_ link: CADisplayLink) {
        let animating = renderer?.isAnimating ?? false
        if needsRedraw || animating {
            needsRedraw = false
            drawFrame()
        }
        if !needsRedraw && !(renderer?.isAnimating ?? false) { link.isPaused = true }
    }

    private func drawFrame() {
        guard let ml = metalLayer, bounds.width > 0, bounds.height > 0 else { return }
        guard let renderer else {
            clearOnly(ml)
            return
        }
        guard let drawable = ml.nextDrawable(), let cb = renderer.commandQueue.makeCommandBuffer() else {
            needsRedraw = true
            return
        }
        let ok = renderer.encode(scene, size: bounds.size, scale: backingScale, into: drawable.texture, commandBuffer: cb, time: CACurrentMediaTime() - startTime)
        guard ok else {
            needsRedraw = true
            return
        }
        lastCPUFrameTime = renderer.lastCPUTime
        if onFrameTime != nil {
            cb.addCompletedHandler { [weak self] buffer in
                let gpu = buffer.gpuEndTime - buffer.gpuStartTime
                Task { @MainActor in self?.onFrameTime?(gpu) }
            }
        }
        cb.present(drawable)
        cb.commit()
    }

    /// Renders the current scene into an offscreen texture and returns it as an image (`nil` until the
    /// pipelines have loaded). For screenshots and tests: a `CAMetalLayer` can't be captured by
    /// `cacheDisplay`, so callers draw this image in its place. Waits for the GPU.
    public func offscreenImage(scale: CGFloat = 2) -> CGImage? {
        guard let renderer, bounds.width > 0, bounds.height > 0 else { return nil }
        let device = renderer.pipelines.device
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: d), let cb = renderer.commandQueue.makeCommandBuffer() else { return nil }
        let progressive = renderer.progressiveWaveforms
        renderer.progressiveWaveforms = false
        defer { renderer.progressiveWaveforms = progressive }
        guard renderer.encode(scene, size: bounds.size, scale: scale, into: texture, commandBuffer: cb) else { return nil }
        if texture.storageMode == .managed, let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress { texture.getBytes(base, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Whether the renderer is ready (pipelines compiled).
    public var isReady: Bool { renderer != nil }

    /// Clears to the palette background while shaders compile.
    private func clearOnly(_ ml: CAMetalLayer) {
        guard let device, let queue = device.makeCommandQueue(), let drawable = ml.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        let bg = scene.palette.background
        pass.colorAttachments[0]?.texture = drawable.texture
        pass.colorAttachments[0]?.loadAction = .clear
        pass.colorAttachments[0]?.storeAction = .store
        pass.colorAttachments[0]?.clearColor = MTLClearColor(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z), alpha: 1)
        cb.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}
