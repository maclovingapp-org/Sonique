import Foundation

/// User-configurable editing behaviour (Settings ▸ Tracks Behaviors).
public struct EditBehavior: Hashable, Codable, Sendable {
    /// How deleting audio closes the gap.
    public enum Ripple: String, Codable, Sendable, CaseIterable {
        /// Only the edited clip closes up; other clips stay put (Audacity 4 default).
        case clip
        /// Later clips and labels on the same track move left too ("editing a clip can move other clips").
        case track
    }

    /// New installs: later audio on the track moves earlier (UX rebuild §1.6).
    public var ripple: Ripple = .track
    /// "Keep All Tracks in Sync": length-changing edits also apply to the other tracks. With no groups made,
    /// every track is one group; with groups, a track moves with its group. On for new installs (§1.6).
    public var syncLock: Bool = true
    /// Paste pushes later audio right (insert) instead of overlapping it.
    public var pasteInserts: Bool = true
    /// With nothing selected, edit commands act on all tracks.
    public var selectAllIfNoneSelected: Bool = true

    public init() {}
}

public enum EditError: Error, LocalizedError, Equatable {
    case nothingSelected
    case noAudioInSelection
    case incompatibleClips(String)
    case renderPending
    case trackKindMismatch
    case invalidOperation(String)

    public var errorDescription: String? {
        switch self {
        case .nothingSelected: "Select some audio first."
        case .noAudioInSelection: "There's no audio in the selection."
        case let .incompatibleClips(why): why
        case .renderPending: "Sonique is still rendering a stretched or pitch-shifted clip. Try again in a moment."
        case .trackKindMismatch: "That can't be pasted into this kind of track."
        case let .invalidOperation(why): why
        }
    }
}

/// Content copied with Copy/Cut, relative to the copied range start.
public struct Clipboard: Sendable, Hashable {
    public struct Item: Sendable, Hashable {
        public var kind: TrackKind
        public var name: String
        public var channelCount: Int
        /// Clips with `start` relative to the copy range start.
        public var clips: [Clip]
        /// Labels with times relative to the copy range start.
        public var labels: [Label]
    }

    public var items: [Item]
    public var duration: Double
    /// Identifies the document store the blocks live in (for cross-document paste).
    public var sourceStoreDirectory: URL?

    public init(items: [Item], duration: Double, sourceStoreDirectory: URL? = nil) {
        self.items = items
        self.duration = duration
        self.sourceStoreDirectory = sourceStoreDirectory
    }

    public var isEmpty: Bool { items.allSatisfy { $0.clips.isEmpty && $0.labels.isEmpty } }
    public var blockIDs: Set<BlockID> { items.reduce(into: Set()) { s, i in i.clips.forEach { s.formUnion($0.blockIDs) } } }
}

extension Comparable {
    @inline(__always) func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}

/// Tolerance for comparing timeline times (≈ 1 sample at 1 MHz).
let timeEpsilon = 1e-6
