import Foundation
import Synchronization

extension DynamicsKit {
    /// A magnitude target for the linear-phase FIR engine.
    public struct FIRTarget: Sendable {
        /// Odd number of taps (21…8191).
        public var length: Int
        public var magnitudeDB: @Sendable (Double) -> Double

        public init(length: Int, magnitudeDB: @escaping @Sendable (Double) -> Double) {
            self.length = length
            self.magnitudeDB = magnitudeDB
        }
    }

    /// Base class for the linear-phase EQs (Filter Curve EQ, Graphic EQ).
    ///
    /// The kernel is always centred in an 8191-tap frame so latency is constant
    /// (`partitionSize + 4095` frames) whatever the filter length; unused partitions cost
    /// nothing. Up to eight channels are filtered.
    public class FIRCurveProcessor: RealtimeProcessor, @unchecked Sendable {
        public static let maximumTaps = 8191
        public static let maximumChannels = 8
        static let partitionSize = 256

        public typealias TargetBuilder = @Sendable (EffectParameters) -> FIRTarget

        private let specs: [ParamSpec]
        private let target: TargetBuilder
        private let convolver = PartitionedConvolver(maximumTaps: FIRCurveProcessor.maximumTaps,
                                                     channelCount: FIRCurveProcessor.maximumChannels,
                                                     partitionSize: FIRCurveProcessor.partitionSize)
        private let config: Mutex<(parameters: EffectParameters, sampleRate: Double?)>

        init(parameters: EffectParameters, specs: [ParamSpec], target: @escaping TargetBuilder) {
            self.specs = specs
            self.target = target
            config = Mutex((parameters.normalized(for: specs), nil))
        }

        public var latencyFrames: Int { convolver.latency(kernelDelay: FIRCurveProcessor.maximumTaps / 2) }

        public func prepare(sampleRate: Double, maximumFrames: Int, channelCount: Int) {
            let p = config.withLock { cfg -> EffectParameters in
                cfg.sampleRate = sampleRate
                return cfg.parameters
            }
            convolver.setKernel(Self.kernel(for: target(p), sampleRate: sampleRate))
        }

        public func setParameters(_ parameters: EffectParameters) {
            let (p, sr) = config.withLock { cfg -> (EffectParameters, Double?) in
                cfg.parameters = parameters.normalized(for: specs)
                return (cfg.parameters, cfg.sampleRate)
            }
            guard let sr else { return }
            convolver.setKernel(Self.kernel(for: target(p), sampleRate: sr))
        }

        public func reset() { convolver.reset() }

        public func process(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int, frameCount: Int) {
            convolver.process(channels, channelCount: channelCount, frameCount: frameCount)
        }

        /// Designs the centred 8191-frame kernel for a target.
        static func kernel(for t: FIRTarget, sampleRate: Double) -> [Float] {
            let state = DynamicsKit.signposter.beginInterval("FIR kernel design")
            defer { DynamicsKit.signposter.endInterval("FIR kernel design", state) }
            let length = min(max(t.length | 1, 21), maximumTaps)
            let h = DynamicsKit.designLinearPhaseFIR(length: length, sampleRate: sampleRate, magnitudeDB: t.magnitudeDB)
            var k = [Float](repeating: 0, count: maximumTaps)
            let offset = maximumTaps / 2 - length / 2
            for i in 0..<length { k[offset + i] = h[i] }
            return k
        }

        /// dB range that fits a response curve's values.
        static func responseRange(_ values: [Double]) -> ClosedRange<Double> {
            let lo = min(-30, ((values.min() ?? 0) / 10).rounded(.down) * 10)
            let hi = max(12, ((values.max() ?? 0) / 6).rounded(.up) * 6)
            return lo...hi
        }
    }
}

/// Filter Curve EQ (Audacity's Equalization "Draw" mode): a drawn (Hz, dB) curve realised
/// as a linear-phase FIR filter.
public final class FilterCurveEQProcessor: DynamicsKit.FIRCurveProcessor, @unchecked Sendable {
    public init(parameters: EffectParameters) {
        super.init(parameters: parameters, specs: FilterCurveEQProcessor.specs, target: FilterCurveEQProcessor.target)
    }

    static let specs: [ParamSpec] = [
        ParamSpec("curve", "Curve", .curve(default: [CurvePoint(x: 20, y: 0), CurvePoint(x: 20_000, y: 0)]),
                  help: "Points of frequency (Hz) and gain (dB)."),
        ParamSpec("linearFrequency", "Linear frequency scale", .toggle(default: false),
                  help: "Interpolate between points on a linear rather than logarithmic frequency axis."),
        ParamSpec("filterLength", "Length of Filter", .integer(min: 21, max: 8191, default: 8191, unit: .samples),
                  help: "Longer filters follow the curve more precisely at low frequencies.", advanced: true),
    ]

    /// The curve these parameters describe.
    public static func curve(from p: EffectParameters, name: String = "Custom") -> DynamicsKit.FilterCurve {
        DynamicsKit.FilterCurve(name: name, points: p.curve("curve"))
    }

    /// Parameters that load `curve` (keeping the other settings at their defaults).
    public static func parameters(for curve: DynamicsKit.FilterCurve, linearFrequency: Bool = false, filterLength: Int = 8191) -> EffectParameters {
        var p = EffectParameters.defaults(for: specs)
        p.set("curve", curve.points)
        p.set("linearFrequency", linearFrequency ? 1 : 0)
        p.set("filterLength", Double(filterLength))
        return p
    }

    @Sendable static func target(_ p: EffectParameters) -> DynamicsKit.FIRTarget {
        let linear = p.bool("linearFrequency")
        let pts = DynamicsKit.FilterCurve(name: "", points: p.curve("curve")).sortedPoints(logFrequency: !linear)
        return DynamicsKit.FIRTarget(length: p.int("filterLength", 8191)) { f in
            DynamicsKit.FilterCurve.evaluate(pts, at: f, logFrequency: !linear, interpolation: .linear)
        }
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.filterCurveEQ",
        name: "Filter Curve EQ",
        category: .eqFilters,
        summary: "Draw any equalization curve; applied as a linear-phase filter.",
        params: specs,
        factoryPresets: DynamicsKit.FilterCurve.factoryCurves.map { EffectPreset($0.name, parameters(for: $0)) },
        realtime: { FilterCurveEQProcessor(parameters: $0) },
        response: { p, sr in
            let t = target(p.normalized(for: specs))
            let freqs = DynamicsKit.logFrequencies(sampleRate: sr)
            let range = responseRange(freqs.map(t.magnitudeDB))
            return DynamicsKit.frequencyResponse(sampleRate: sr, yRange: range, t.magnitudeDB)
        },
        offline: { DynamicsKit.RealtimeRenderer(FilterCurveEQProcessor(parameters: $0)) }
    )
}

/// Graphic EQ: 10, 15 or 31 ISO bands (±20 dB) interpolated into a smooth curve and applied
/// with the same linear-phase FIR engine as Filter Curve EQ.
public final class GraphicEQProcessor: DynamicsKit.FIRCurveProcessor, @unchecked Sendable {
    public init(parameters: EffectParameters) {
        super.init(parameters: parameters, specs: GraphicEQProcessor.specs, target: GraphicEQProcessor.target)
    }

    /// ISO 266 third-octave centre frequencies, 20 Hz – 20 kHz.
    public static let isoCenters: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
        1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10_000, 12_500, 16_000, 20_000,
    ]
    static let tenBand: [Double] = [31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000]
    static let fifteenBand: [Double] = [25, 40, 63, 100, 160, 250, 400, 630, 1000, 1600, 2500, 4000, 6300, 10_000, 16_000]

    /// Parameter ID of the band at `center` Hz.
    public static func bandID(_ center: Double) -> String { "band\(Int(center))" }

    /// Band centres shown for the `bandCount` choice (0 = 10, 1 = 15, 2 = 31 bands).
    public static func activeCenters(bandCount: Int) -> [Double] {
        switch bandCount {
        case 0: tenBand
        case 1: fifteenBand
        default: isoCenters
        }
    }

    static let specs: [ParamSpec] = {
        var s: [ParamSpec] = [
            ParamSpec("bandCount", "Bands", .choice(options: ["10 bands", "15 bands", "31 bands"], default: 2)),
            ParamSpec("interpolation", "Interpolation", .choice(options: ["Linear", "Cosine", "Cubic"], default: 2)),
            ParamSpec("filterLength", "Length of Filter", .integer(min: 21, max: 8191, default: 8191, unit: .samples), advanced: true),
        ]
        for f in isoCenters {
            let label = f >= 1000 ? String(format: "%g kHz", f / 1000) : String(format: "%g Hz", f)
            s.append(ParamSpec(bandID(f), label, .number(min: -20, max: 20, default: 0, unit: .decibels), group: "Bands"))
        }
        return s
    }()

    @Sendable static func target(_ p: EffectParameters) -> DynamicsKit.FIRTarget {
        let centers = activeCenters(bandCount: p.int("bandCount", 2))
        let pts = centers.map { CurvePoint(x: $0, y: p.number(bandID($0))) }
        let method = DynamicsKit.FilterCurve.Interpolation(rawValue: p.int("interpolation", 2)) ?? .cubic
        let flat = pts.allSatisfy { $0.y == 0 }
        return DynamicsKit.FIRTarget(length: p.int("filterLength", 8191)) { f in
            flat ? 0 : DynamicsKit.FilterCurve.evaluate(pts, at: f, logFrequency: true, interpolation: method)
        }
    }

    static func preset(_ name: String, _ gains: [Double: Double]) -> EffectPreset {
        var p = EffectParameters.defaults(for: specs)
        for (f, g) in gains { p.set(bandID(f), g) }
        return EffectPreset(name, p)
    }

    static let descriptor = EffectDescriptor(
        id: "sonique.graphicEQ",
        name: "Graphic EQ",
        category: .eqFilters,
        summary: "10, 15 or 31 band graphic equalizer with ±20 dB per band.",
        params: specs,
        factoryPresets: [
            preset("Flat", [:]),
            preset("Bass Boost", [20: 6, 25: 6, 31.5: 6, 40: 6, 50: 5, 63: 4, 80: 3, 100: 2, 125: 1]),
            preset("Treble Boost", [4000: 1, 5000: 2, 6300: 3, 8000: 4, 10_000: 5, 12_500: 6, 16_000: 6, 20_000: 6]),
            preset("Loudness", [20: 6, 31.5: 5, 63: 4, 125: 2, 250: 0, 4000: 0, 8000: 2, 16_000: 4, 20_000: 4]),
            preset("Vocal Presence", [200: -2, 250: -2, 2000: 2, 2500: 3, 3150: 3, 4000: 2]),
            preset("Smile", [31.5: 4, 63: 3, 125: 1, 500: -2, 1000: -2, 2000: -1, 8000: 2, 16_000: 4]),
        ],
        realtime: { GraphicEQProcessor(parameters: $0) },
        response: { p, sr in
            let t = target(p.normalized(for: specs))
            return DynamicsKit.frequencyResponse(sampleRate: sr, yRange: -24...24, t.magnitudeDB)
        },
        offline: { DynamicsKit.RealtimeRenderer(GraphicEQProcessor(parameters: $0)) }
    )
}
