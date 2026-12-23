import Foundation

/// Decibel helpers. Silence is represented as `-Double.infinity` dB.
public enum Decibels {
    /// Floor used when a finite dB value is required.
    public static let floor: Double = -144

    @inline(__always) public static func toLinear(_ db: Double) -> Double {
        db <= -144 ? 0 : pow(10, db / 20)
    }

    @inline(__always) public static func toLinear(_ db: Float) -> Float {
        db <= -144 ? 0 : powf(10, db / 20)
    }

    @inline(__always) public static func fromLinear(_ amplitude: Double) -> Double {
        amplitude <= 0 ? -.infinity : 20 * log10(amplitude)
    }

    @inline(__always) public static func fromLinear(_ amplitude: Float) -> Float {
        amplitude <= 0 ? -.infinity : 20 * log10f(amplitude)
    }

    /// Power ratio (energy) to dB.
    @inline(__always) public static func fromPower(_ power: Double) -> Double {
        power <= 0 ? -.infinity : 10 * log10(power)
    }
}

/// Musical pitch helpers.
public enum Pitch {
    public static let noteNames = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]

    /// Semitone shift to frequency ratio.
    @inline(__always) public static func ratio(semitones: Double) -> Double { pow(2, semitones / 12) }

    public static func semitones(ratio: Double) -> Double { 12 * log2(ratio) }

    /// MIDI note number (A4 = 69 = 440 Hz) for a frequency.
    public static func midiNote(frequency: Double) -> Double { 69 + 12 * log2(frequency / 440) }

    public static func frequency(midiNote: Double) -> Double { 440 * pow(2, (midiNote - 69) / 12) }

    /// "A4 +3 ct" style name.
    public static func name(frequency: Double) -> String {
        guard frequency > 0, frequency.isFinite else { return "—" }
        let m = midiNote(frequency: frequency)
        let nearest = m.rounded()
        let cents = Int(((m - nearest) * 100).rounded())
        let idx = ((Int(nearest) % 12) + 12) % 12
        let octave = Int(nearest) / 12 - 1
        let sign = cents >= 0 ? "+" : "−"
        return "\(noteNames[idx])\(octave) \(sign)\(abs(cents)) ct"
    }
}
