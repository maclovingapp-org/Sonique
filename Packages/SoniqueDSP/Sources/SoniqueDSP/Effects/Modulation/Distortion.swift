import Foundation

/// Distortion (Audacity semantics): a 2049-point transfer table per type, linear-interpolated,
/// followed by the type's output stage (make-up gain, output level, or the Hard Limiter 1413
/// wet/residual mix) and an optional rolling-average DC blocker on the output.
///
/// The table is rebuilt on the audio thread when parameters change (pure arithmetic into
/// preallocated storage — no allocation or locking).
public final class Distortion: RealtimeProcessor, @unchecked Sendable {
    enum P: Int { case type, dcBlock, threshold, noiseFloor, param1, param2, repeats }

    static let params: [ParamSpec] = [
        ParamSpec("type", "Distortion type", .choice(options: Kind.names, default: 0)),
        ParamSpec("dcBlock", "DC blocking filter", .toggle(default: false)),
        ParamSpec("threshold", "Clipping level", .number(min: -100, max: 0, default: -6, unit: .decibels),
                  help: "Used by Hard/Soft Clipping and Hard Limiter."),
        ParamSpec("noiseFloor", "Noise floor", .number(min: -80, max: -20, default: -70, unit: .decibels), help: "Used by Leveller."),
        ParamSpec("param1", "Parameter 1", .number(min: 0, max: 100, default: 50),
                  help: "Drive / amount (distortion amount, Leveller degree, Rectifier shape, Limiter wet level)."),
        ParamSpec("param2", "Parameter 2", .number(min: 0, max: 100, default: 50),
                  help: "Make-up gain (clipping), output level, harmonic brightness (Even Harmonics) or residual level (Limiter)."),
        ParamSpec("repeats", "Repeat processing", .integer(min: 0, max: 5, default: 1), help: "Used by Cubic Curve and Leveller."),
    ]

    private let parameters = CreativeKit.RealtimeParameters(specs: Distortion.params)
    private let table: UnsafeMutablePointer<Double> = .allocate(capacity: Table.size)
    private var settings = Settings(kind: .hardClip, thresholdDB: 0, noiseFloorDB: -70, param1: 0, param2: 0, repeats: 0)
    private var makeupGain = 1.0
    private var dcBlock = false
    private var seenGeneration = -1
    private var sampleRate = 48_000.0
    // Rolling-average DC filter state per channel.
    private var dcQueues: UnsafeMutablePointer<Float>?
    private var dcLength = 1
    private var dcHeads: UnsafeMutablePointer<Int>?
    private var dcCounts: UnsafeMutablePointer<Int>?
    private var dcTotals: UnsafeMutablePointer<Double>?
    private var channels = 0

    public init(_ parameters: EffectParameters) {
        self.parameters.store(parameters)
        table.initialize(repeating: 0, count: Table.size)
    }

    deinit {
        table.deallocate()
        releaseDC()
    }

    private func releaseDC() {
        dcQueues?.deallocate()
        dcHeads?.deallocate()
        dcCounts?.deallocate()
        dcTotals?.deallocate()
        dcQueues = nil
    }

    public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
        releaseDC()
        self.sampleRate = sampleRate
        channels = max(channelCount, 1)
        dcLength = max(Int(floor(sampleRate / 20)), 1)
        let q = UnsafeMutablePointer<Float>.allocate(capacity: dcLength * channels)
        q.initialize(repeating: 0, count: dcLength * channels)
        dcQueues = q
        dcHeads = .allocate(capacity: channels)
        dcCounts = .allocate(capacity: channels)
        dcTotals = .allocate(capacity: channels)
        dcHeads?.initialize(repeating: 0, count: channels)
        dcCounts?.initialize(repeating: 0, count: channels)
        dcTotals?.initialize(repeating: 0, count: channels)
        seenGeneration = -1
    }

    public func setParameters(_ parameters: EffectParameters) { self.parameters.store(parameters) }

    public func reset() {
        dcHeads?.update(repeating: 0, count: channels)
        dcCounts?.update(repeating: 0, count: channels)
        dcTotals?.update(repeating: 0, count: channels)
    }

    private func refresh() {
        let g = parameters.generation
        guard g != seenGeneration else { return }
        seenGeneration = g
        func v(_ p: P) -> Double { parameters.value(p.rawValue) }
        settings = Settings(kind: Kind(rawValue: Int(v(.type))) ?? .hardClip, thresholdDB: v(.threshold), noiseFloorDB: v(.noiseFloor),
                            param1: v(.param1), param2: v(.param2), repeats: Int(v(.repeats)))
        dcBlock = v(.dcBlock) >= 0.5
        makeupGain = Table.build(settings, into: table)
    }

    public func process(_ io: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
        refresh()
        let s = settings
        let p1 = s.param1 / 100, p2 = s.param2 / 100
        let outGain: Double
        switch s.kind {
        case .hardClip, .softClip: outGain = (1 - p2) + makeupGain * p2
        case .softOverdrive, .mediumOverdrive, .hardOverdrive, .cubic, .expandCompress: outGain = p2
        case .evenHarmonics, .leveller, .rectifier, .hardLimiter: outGain = 1
        }
        for c in 0..<min(channelCount, channels) {
            let buf = io[c]
            for i in 0..<frameCount {
                let x = buf[i]
                let shaped = Table.shape(x, kind: s.kind, param1: s.param1, table)
                var y = s.kind == .hardLimiter ? shaped * (p1 - p2) + Double(x) * p2 : shaped * outGain
                if dcBlock { y = dcFilter(Float(y), channel: c) }
                buf[i] = Float(y)
            }
        }
    }

    /// Rolling average over 50 ms subtracted from the output (Audacity's DCFilter).
    @inline(__always)
    private func dcFilter(_ x: Float, channel c: Int) -> Double {
        guard let q = dcQueues, let heads = dcHeads, let counts = dcCounts, let totals = dcTotals else { return Double(x) }
        let ring = q + c * dcLength
        totals[c] += Double(x)
        if counts[c] == dcLength {
            totals[c] -= Double(ring[heads[c]])
        } else {
            counts[c] += 1
        }
        ring[heads[c]] = x
        heads[c] = heads[c] + 1 == dcLength ? 0 : heads[c] + 1
        return Double(x) - totals[c] / Double(counts[c])
    }

    /// Transfer curve (input → output, including the output stage) for the effect sheet.
    static func transferCurve(_ p: EffectParameters) -> ResponseCurve {
        let s = Settings(kind: Kind(rawValue: p.int("type")) ?? .hardClip, thresholdDB: p.number("threshold", -6), noiseFloorDB: p.number("noiseFloor", -70),
                         param1: p.number("param1", 50), param2: p.number("param2", 50), repeats: p.int("repeats", 1))
        var t = [Double](repeating: 0, count: Table.size)
        let makeup = t.withUnsafeMutableBufferPointer { Table.build(s, into: $0.base) }
        let p1 = s.param1 / 100, p2 = s.param2 / 100
        let points = stride(from: -1.0, through: 1.0, by: 1.0 / 64).map { x -> CurvePoint in
            let shaped = t.withUnsafeBufferPointer { Table.shape(Float(x), kind: s.kind, param1: s.param1, $0.base) }
            let y: Double
            switch s.kind {
            case .hardClip, .softClip: y = shaped * ((1 - p2) + makeup * p2)
            case .softOverdrive, .mediumOverdrive, .hardOverdrive, .cubic, .expandCompress: y = shaped * p2
            case .evenHarmonics, .leveller, .rectifier: y = shaped
            case .hardLimiter: y = shaped * (p1 - p2) + x * p2
            }
            return CurvePoint(x: x, y: y)
        }
        let peak = max(points.map { abs($0.y) }.max() ?? 1, 1)
        return ResponseCurve(kind: .transfer, points: points, xRange: -1...1, yRange: -peak...peak, xLabel: "Input", yLabel: "Output")
    }
}
