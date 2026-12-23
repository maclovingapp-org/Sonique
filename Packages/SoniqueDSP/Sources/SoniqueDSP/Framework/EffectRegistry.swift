import Foundation

/// The catalog of every built-in effect, generator and analyzer.
///
/// Each family registers its descriptors in its own `Catalog+*.swift` file so families can
/// be developed independently.
public enum EffectRegistry {
    /// Every built-in descriptor, in menu order.
    public static let all: [EffectDescriptor] = dynamicsAndFilters + creative + generators + analyzers

    private static let byID: [String: EffectDescriptor] = {
        var d = [String: EffectDescriptor]()
        for e in all { d[e.id] = e }
        return d
    }()

    public static func descriptor(id: String) -> EffectDescriptor? { byID[id] }

    public static func descriptors(kind: EffectKind) -> [EffectDescriptor] { all.filter { $0.kind == kind } }

    public static func descriptors(in category: EffectCategory) -> [EffectDescriptor] { all.filter { $0.category == category } }

    /// Only effects that can run inside a track's real-time rack.
    public static var realtimeEffects: [EffectDescriptor] { all.filter { $0.kind == .effect && $0.isRealtimeCapable } }
}
