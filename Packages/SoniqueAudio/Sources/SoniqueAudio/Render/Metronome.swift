import Foundation

/// Metronome click synthesis and scheduling on the timeline. Real-time safe after `init`.
///
/// Beat `k` of a grid anchored at sample `anchor` starts at `anchor + round(k·beatLength)`.
/// The regular grid is anchored at timeline zero with an accent on every bar's downbeat;
/// the record count-in grid is anchored at the record start with an accent on its first click.
final class Metronome: @unchecked Sendable {
    let sampleRate: Double
    let clickLength: Int
    private let normal: UnsafeMutablePointer<Float>
    private let accent: UnsafeMutablePointer<Float>

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        clickLength = max(Int(sampleRate * 0.03), 16)
        normal = .allocate(capacity: clickLength)
        accent = .allocate(capacity: clickLength)
        for i in RTRange(0, clickLength) {
            let t = Double(i) / sampleRate
            let env = exp(-t / 0.006)
            // Cosine phase so a click's first sample is non-zero (onsets are sample-exact).
            normal[i] = Float(0.5 * env * cos(2 * Double.pi * 1_000 * t))
            accent[i] = Float(0.8 * env * cos(2 * Double.pi * 1_600 * t))
        }
    }

    deinit {
        normal.deallocate()
        accent.deallocate()
        table.deallocate()
    }

    /// Start sample of beat `k`.
    @inline(__always) static func beatSample(_ k: Int64, anchor: Int64, beatLength: Double) -> Int64 {
        anchor + Int64((Double(k) * beatLength).rounded())
    }

    /// Mixes clicks overlapping `[start, start + frames)` into `out[0]`/`out[1]`.
    /// Only beats with `minBeat ≤ k ≤ maxBeat` sound; beat `k` is accented when
    /// `(k − accentOffset) mod accentEvery == 0`.
    func add(from start: Int64, frames n: Int, anchor: Int64, beatLength: Double, accentEvery: Int64, accentOffset: Int64, minBeat: Int64 = .min, maxBeat: Int64 = .max, gain: Float, into out: UnsafePointer<UnsafeMutablePointer<Float>>) {
        guard beatLength >= 1, n > 0, gain > 0 else { return }
        let end = start + Int64(n)
        var k = Int64((Double(start - anchor - Int64(clickLength)) / beatLength).rounded(.down))
        let last = Int64((Double(end - anchor) / beatLength).rounded(.up))
        k = max(k, minBeat)
        while k <= min(last, maxBeat) {
            let b = Metronome.beatSample(k, anchor: anchor, beatLength: beatLength)
            let a = max(b, start), e = min(b + Int64(clickLength), end)
            if a < e {
                let rel = k - accentOffset
                let isAccent = accentEvery > 0 && ((rel % accentEvery) + accentEvery) % accentEvery == 0
                let src = (isAccent ? accent : normal) + Int(a - b)
                let count = Int(e - a)
                MixKernels.multiplyAdd(src, gain, out[0] + Int(a - start), count)
                MixKernels.multiplyAdd(src, gain, out[1] + Int(a - start), count)
            }
            k += 1
        }
    }

    /// Clicks of the regular grid (anchored at zero) and an optional count-in before
    /// `recordStart`, mixed into `[start, start + frames)`.
    func addClicks(from start: Int64, frames n: Int, secondsPerBeat: Double, beatsPerBar: Int, recordStart: Int64, countInBeats: Int, gain: Float, into out: UnsafePointer<UnsafeMutablePointer<Float>>) {
        let beatLength = secondsPerBeat * sampleRate
        if countInBeats > 0, recordStart != .max {
            let ci = Int64(countInBeats)
            add(from: start, frames: n, anchor: recordStart, beatLength: beatLength, accentEvery: ci, accentOffset: -ci, minBeat: -ci, maxBeat: -1, gain: gain, into: out)
            // The regular grid resumes with the first beat at or after the record start
            // (a grid click that began during the count-in is not heard).
            let gridFrom = max(start, recordStart)
            if gridFrom < start + Int64(n) {
                let base = Int(gridFrom - start)
                var firstBeat = Int64((Double(recordStart) / beatLength).rounded(.up))
                while firstBeat > Int64.min / 2, Metronome.beatSample(firstBeat - 1, anchor: 0, beatLength: beatLength) >= recordStart { firstBeat -= 1 }
                add(from: gridFrom, frames: n - base, anchor: 0, beatLength: beatLength, accentEvery: Int64(beatsPerBar), accentOffset: 0, minBeat: firstBeat, gain: gain, into: offsetTable(out, base))
            }
            return
        }
        add(from: start, frames: n, anchor: 0, beatLength: beatLength, accentEvery: Int64(beatsPerBar), accentOffset: 0, gain: gain, into: out)
    }

    private let table = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: 2)

    @inline(__always) private func offsetTable(_ out: UnsafePointer<UnsafeMutablePointer<Float>>, _ offset: Int) -> UnsafePointer<UnsafeMutablePointer<Float>> {
        table[0] = out[0] + offset
        table[1] = out[1] + offset
        return UnsafePointer(table)
    }

    /// Beat onsets in `[start, end)` for the regular grid (tests and UI).
    static func onsets(from start: Int64, to end: Int64, sampleRate: Double, secondsPerBeat: Double, beatsPerBar: Int) -> [(sample: Int64, accent: Bool)] {
        let beatLength = secondsPerBeat * sampleRate
        var k = Int64((Double(start) / beatLength).rounded(.down))
        var out: [(Int64, Bool)] = []
        while true {
            let b = beatSample(k, anchor: 0, beatLength: beatLength)
            if b >= end { break }
            if b >= start { out.append((b, ((k % Int64(beatsPerBar)) + Int64(beatsPerBar)) % Int64(beatsPerBar) == 0)) }
            k += 1
        }
        return out
    }
}
