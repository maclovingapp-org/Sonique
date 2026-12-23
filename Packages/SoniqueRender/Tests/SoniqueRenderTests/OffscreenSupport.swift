import CoreGraphics
import Foundation
@preconcurrency import Metal
@testable import SoniqueRender

/// Renders scenes into an offscreen texture and reads pixels back.
final class Offscreen {
    let renderer: SceneRenderer
    let texture: any MTLTexture
    let size: CGSize
    let scale: CGFloat
    private(set) var lastGPUTime: Double = 0
    private var bytes: [UInt8] = []

    /// Nil when the machine has no Metal device.
    static func make(size: CGSize, scale: CGFloat = 2, cache: SpectrogramTileCache? = nil) async throws -> Offscreen? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let pipelines = try await RenderPipelines.load(device: device)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width * scale), height: Int(size.height * scale), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        return Offscreen(renderer: try SceneRenderer(pipelines: pipelines, spectrogramCache: cache), texture: tex, size: size, scale: scale)
    }

    private init(renderer: SceneRenderer, texture: any MTLTexture, size: CGSize, scale: CGFloat) {
        self.renderer = renderer
        self.texture = texture
        self.size = size
        self.scale = scale
    }

    /// Renders and waits for the GPU. Returns false if the frame was skipped.
    @discardableResult
    func render(_ scene: TimelineScene, time: Double = 0, readBack: Bool = true) -> Bool {
        guard let cb = renderer.commandQueue.makeCommandBuffer() else { return false }
        guard renderer.encode(scene, size: size, scale: scale, into: texture, commandBuffer: cb, time: time) else { return false }
        if texture.storageMode == .managed, let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        lastGPUTime = cb.gpuEndTime - cb.gpuStartTime
        if readBack {
            let w = texture.width, h = texture.height
            bytes = [UInt8](repeating: 0, count: w * h * 4)
            bytes.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress {
                    texture.getBytes(base, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                }
            }
        }
        return true
    }

    /// RGBA (0…1) at a point in view coordinates.
    func pixel(_ x: CGFloat, _ y: CGFloat) -> SIMD4<Float> {
        let px = min(max(Int(x * scale), 0), texture.width - 1), py = min(max(Int(y * scale), 0), texture.height - 1)
        let o = (py * texture.width + px) * 4
        guard o + 3 < bytes.count else { return .zero }
        return SIMD4(Float(bytes[o + 2]), Float(bytes[o + 1]), Float(bytes[o]), Float(bytes[o + 3])) / 255
    }
}

func near(_ a: SIMD4<Float>, _ b: SIMD4<Float>, tol: Float = 2.5 / 255) -> Bool {
    let d = a - b
    return abs(d.x) <= tol && abs(d.y) <= tol && abs(d.z) <= tol
}
