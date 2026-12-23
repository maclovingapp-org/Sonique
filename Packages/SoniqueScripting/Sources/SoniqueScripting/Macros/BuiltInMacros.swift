import Foundation

/// The macros Sonique ships with (Audacity's built-ins, expressed in core command ids).
///
/// Built-ins have fixed ids. Editing one in the Macro Manager stores an override file with the
/// same id; deleting the override ("Restore") brings back the factory version.
public enum BuiltInMacros {
    /// Selects the first second → Fade In; selects the last second → Fade Out.
    public static let fadeEnds = Macro(
        id: stableID("5E0A1F00-0000-4000-8000-00000000F4DE"),
        name: "Fade Ends",
        steps: [
            MacroStep(id: stableID("5E0A1F00-0001-4000-8000-00000000F4DE"), commandID: CoreCommandID.selectRange,
                      parameters: ["start": 0, "end": 1, "relativeTo": "projectStart"]),
            MacroStep(id: stableID("5E0A1F00-0002-4000-8000-00000000F4DE"), commandID: CoreCommandID.fadeIn),
            MacroStep(id: stableID("5E0A1F00-0003-4000-8000-00000000F4DE"), commandID: CoreCommandID.selectRange,
                      parameters: ["start": -1, "end": 0, "relativeTo": "projectEnd"]),
            MacroStep(id: stableID("5E0A1F00-0004-4000-8000-00000000F4DE"), commandID: CoreCommandID.fadeOut),
        ],
        comment: "Fades in the first second and fades out the last second of the project."
    )

    /// Normalize to −1 dBFS, then export MP3.
    public static let mp3Conversion = Macro(
        id: stableID("5E0A1F00-0000-4000-8000-000000000393"),
        name: "MP3 Conversion",
        steps: [
            MacroStep(id: stableID("5E0A1F00-0011-4000-8000-000000000393"), commandID: CoreCommandID.selectAll),
            MacroStep(id: stableID("5E0A1F00-0012-4000-8000-000000000393"), commandID: CoreCommandID.normalize,
                      parameters: ["peakLevel": -1, "applyGain": true, "removeDCOffset": true, "stereoIndependent": false]),
            MacroStep(id: stableID("5E0A1F00-0013-4000-8000-000000000393"), commandID: CoreCommandID.exportAudio,
                      parameters: ["format": "mp3"]),
        ],
        comment: "Normalizes to −1 dB and exports as MP3. Applied to files, each file is exported to the output folder."
    )

    /// Every built-in macro, in display order.
    public static let all: [Macro] = [fadeEnds, mp3Conversion]

    /// Ids of the built-in macros.
    public static let ids: Set<UUID> = Set(all.map(\.id))

    /// The factory version of a built-in macro.
    public static func factory(id: UUID) -> Macro? { all.first { $0.id == id } }

    private static func stableID(_ s: String) -> UUID {
        // The literals above are valid UUIDs; the fallback only guards against editing mistakes.
        UUID(uuidString: s) ?? UUID()
    }
}
