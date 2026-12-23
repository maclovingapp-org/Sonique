/// Sample rates offered for projects, exports and resampling.
public enum ProjectRates {
    public static let all: [Double] = [8000, 11025, 16000, 22050, 32000, 44100, 48000, 88200, 96000, 176_400, 192_000, 352_800, 384_000]

    /// "48 kHz", "44.1 kHz".
    public static func label(_ r: Double) -> String {
        r.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(r / 1000)) kHz" : String(format: "%.1f kHz", r / 1000)
    }
}
