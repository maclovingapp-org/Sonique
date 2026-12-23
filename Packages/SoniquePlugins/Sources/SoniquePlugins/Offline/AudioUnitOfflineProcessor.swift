import Foundation
import SoniqueCore
import SoniqueDSP

/// Applies an Audio Unit destructively to a selection, or generates audio with an AU generator.
///
/// Effects run through `RealtimeOfflineAdapter` around an `AudioUnitProcessor`, so the result is
/// latency-compensated and exactly as long as the input — identical to what the rack plays.
/// Generators ignore their input and render `AudioFormatInfo.totalFrames` frames (whether or not
/// the host feeds silent chunks). Each offline run uses its own unit instance; to render a rack's
/// live settings, pass `liveHost.makeReference()`.
public final class AudioUnitOfflineProcessor: OfflineProcessor {
    public let reference: AudioUnitReference
    private let parameters: EffectParameters
    private let policy: AudioUnitLoadingPolicy
    private var host: AudioUnitHost?
    private var processor: AudioUnitProcessor?
    private var adapter: RealtimeOfflineAdapter?
    private let sliceSize = 4096
    private var scratch: [UnsafeMutablePointer<Float>] = []
    private var pointerTable: UnsafeMutablePointer<UnsafeMutablePointer<Float>>?
    private var channelCount = 0
    private var framesToGenerate: Int64 = 0
    private var framesGenerated: Int64 = 0

    /// Instantiates lazily in `prepare` (blocking; call `prepare` off the main thread).
    /// - Parameters:
    ///   - reference: the unit and its saved document state.
    ///   - parameters: optional values keyed by parameter address, applied after the state.
    public init(reference: AudioUnitReference, parameters: EffectParameters = EffectParameters(), policy: AudioUnitLoadingPolicy = .outOfProcess) {
        self.reference = reference
        self.parameters = parameters
        self.policy = policy
    }

    /// Uses an already instantiated unit (from `make`). It must not be rendering anywhere else.
    public init(host: AudioUnitHost, parameters: EffectParameters = EffectParameters()) {
        self.host = host
        self.reference = host.makeReference()
        self.parameters = parameters
        self.policy = .outOfProcess
    }

    /// Instantiates the unit asynchronously up front so `prepare` never blocks.
    public static func make(reference: AudioUnitReference, parameters: EffectParameters = EffectParameters(), policy: AudioUnitLoadingPolicy = .outOfProcess) async throws(AudioUnitHostError) -> AudioUnitOfflineProcessor {
        let host = try await AudioUnitHost.load(reference, policy: policy)
        return AudioUnitOfflineProcessor(host: host, parameters: parameters)
    }

    deinit { freeScratch() }

    /// True for AU generators (no input; output length comes from `totalFrames`).
    public var isGenerator: Bool { AudioUnitKind(componentType: reference.type) == .generator }

    /// The processor's latency after `prepare` (compensated automatically).
    public var latencyFrames: Int { processor?.latencyFrames ?? 0 }

    public func prepare(format: AudioFormatInfo, context: EffectContext) throws {
        let host = try self.host ?? AudioUnitHost.loadBlocking(reference, policy: policy)
        self.host = host
        host.apply(parameters)
        let processor = AudioUnitProcessor(host: host)
        self.processor = processor
        channelCount = max(format.channelCount, 1)
        if isGenerator {
            processor.prepare(sampleRate: format.sampleRate, maximumFrames: sliceSize, channelCount: channelCount)
            processor.reset()
            allocateScratch()
            framesToGenerate = max(format.totalFrames, 0)
            framesGenerated = 0
        } else {
            let adapter = RealtimeOfflineAdapter(processor)
            try adapter.prepare(format: format, context: context)
            self.adapter = adapter
        }
        if !processor.isPrepared { throw processor.lastError ?? AudioUnitHostError.renderResourcesFailed(host.componentID, status: -1) }
    }

    public func process(_ chunk: AudioChunk, into output: inout AudioOutput) throws {
        if let adapter {
            try adapter.process(chunk, into: &output)
        } else {
            let wanted = min(Int64(chunk.frameCount), max(framesToGenerate - framesGenerated, 0))
            generate(frames: Int(wanted), into: &output)
        }
        try checkHealth()
    }

    public func finish(into output: inout AudioOutput) throws {
        if let adapter {
            try adapter.finish(into: &output)
        } else if framesToGenerate > framesGenerated {
            generate(frames: Int(framesToGenerate - framesGenerated), into: &output)
        }
        try checkHealth()
    }

    // MARK: Generation

    private func generate(frames: Int, into output: inout AudioOutput) {
        guard let processor, let table = pointerTable else { return }
        var remaining = frames
        while remaining > 0 {
            let n = min(sliceSize, remaining)
            for c in 0..<channelCount { scratch[c].update(repeating: 0, count: n) }
            processor.process(UnsafePointer(table), channelCount: channelCount, frameCount: n)
            for c in 0..<channelCount { output.append(channel: c, UnsafeBufferPointer(start: scratch[c], count: n)) }
            remaining -= n
            framesGenerated += Int64(n)
        }
    }

    private func checkHealth() throws {
        guard let processor else { return }
        if processor.isInvalidated { throw AudioUnitHostError.invalidated(processor.host.componentID) }
    }

    private func allocateScratch() {
        freeScratch()
        scratch = (0..<channelCount).map { _ in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: sliceSize)
            p.initialize(repeating: 0, count: sliceSize)
            return p
        }
        let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: channelCount)
        for (i, p) in scratch.enumerated() { (table + i).initialize(to: p) }
        pointerTable = table
    }

    private func freeScratch() {
        for p in scratch { p.deallocate() }
        scratch = []
        pointerTable?.deallocate()
        pointerTable = nil
    }
}
