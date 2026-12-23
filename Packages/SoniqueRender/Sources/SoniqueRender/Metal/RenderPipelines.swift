import Foundation
import SoniqueDSP
@preconcurrency import Metal
import Synchronization

public enum RenderError: Error, LocalizedError {
    case noDevice
    case resourceCreation(String)

    public var errorDescription: String? {
        switch self {
        case .noDevice: "No Metal device is available."
        case let .resourceCreation(what): "Could not create the Metal \(what)."
        }
    }
}

/// Compiled shaders, pipeline states and shared textures for one device and pixel format.
///
/// The shader library is compiled from `ShaderSource.metal` at runtime (SwiftPM CLI builds do
/// not compile `.metal` files). Compilation happens once per device, asynchronously; call
/// `RenderPipelines.warmUp()` at launch so the first timeline frame never waits for it.
public final class RenderPipelines: Sendable {
    public let device: any MTLDevice
    public let pixelFormat: MTLPixelFormat
    let rect: any MTLRenderPipelineState
    let segment: any MTLRenderPipelineState
    let wave: any MTLRenderPipelineState
    let spectrogram: any MTLRenderPipelineState
    /// 256 × N colormap lookup (one row per `Colormap.order` entry).
    let colormaps: any MTLTexture

    private struct CacheKey: Hashable {
        let registryID: UInt64
        let format: UInt
    }

    private static let cache = Mutex([CacheKey: Task<RenderPipelines, any Error>]())

    private init(device: any MTLDevice, pixelFormat: MTLPixelFormat, library: any MTLLibrary) async throws {
        self.device = device
        self.pixelFormat = pixelFormat
        func make(_ v: String, _ f: String) async throws -> any MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = "Sonique.\(v)"
            d.vertexFunction = library.makeFunction(name: v)
            d.fragmentFunction = library.makeFunction(name: f)
            let c = d.colorAttachments[0]
            c?.pixelFormat = pixelFormat
            c?.isBlendingEnabled = true
            c?.rgbBlendOperation = .add
            c?.alphaBlendOperation = .add
            c?.sourceRGBBlendFactor = .one
            c?.sourceAlphaBlendFactor = .one
            c?.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try await device.makeRenderPipelineState(descriptor: d)
        }
        async let r = make("rectVertex", "rectFragment")
        async let s = make("segmentVertex", "segmentFragment")
        async let w = make("waveVertex", "waveFragment")
        async let g = make("spectrogramVertex", "spectrogramFragment")
        rect = try await r
        segment = try await s
        wave = try await w
        spectrogram = try await g
        colormaps = try Self.makeColormapTexture(device)
    }

    /// Pipelines for `device`, compiling on first use (subsequent calls return the cached set).
    public static func load(device: any MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) async throws -> RenderPipelines {
        let key = CacheKey(registryID: device.registryID, format: pixelFormat.rawValue)
        let task = cache.withLock { tasks -> Task<RenderPipelines, any Error> in
            if let t = tasks[key] { return t }
            let t = Task<RenderPipelines, any Error>(priority: .userInitiated) {
                let interval = RenderLog.signposter.beginInterval("CompileShaders")
                defer { RenderLog.signposter.endInterval("CompileShaders", interval) }
                let options = MTLCompileOptions()
                options.mathMode = .fast
                let library = try await device.makeLibrary(source: ShaderSource.metal, options: options)
                return try await RenderPipelines(device: device, pixelFormat: pixelFormat, library: library)
            }
            tasks[key] = t
            return t
        }
        do {
            return try await task.value
        } catch {
            // Allow a later retry instead of caching the failure.
            _ = cache.withLock { $0.removeValue(forKey: key) }
            RenderLog.logger.error("Shader compilation failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// Starts compiling for the system default device in the background (call at app launch).
    public static func warmUp() {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        Task.detached(priority: .utility) { _ = try? await load(device: device) }
    }

    private static func makeColormapTexture(_ device: any MTLDevice) throws -> any MTLTexture {
        let maps = Colormap.order
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 256, height: maps.count, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: d) else { throw RenderError.resourceCreation("colormap texture") }
        for (row, map) in maps.enumerated() {
            let lut = Colormap.lut(map)
            lut.withUnsafeBytes { raw in
                tex.replace(region: MTLRegionMake2D(0, row, 256, 1), mipmapLevel: 0, withBytes: raw.base, bytesPerRow: 256 * 4)
            }
        }
        return tex
    }

    /// v texture coordinate of a colormap's row.
    static func colormapV(_ map: Colormap.Map) -> Float {
        (Float(Colormap.row(of: map)) + 0.5) / Float(Colormap.order.count)
    }
}
