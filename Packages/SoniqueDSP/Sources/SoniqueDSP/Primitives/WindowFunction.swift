import Accelerate
import Foundation

/// Analysis windows shared by Plot Spectrum, the spectrogram, and STFT-based effects.
public enum WindowFunction: String, CaseIterable, Codable, Sendable, Hashable {
    case rectangular = "Rectangular"
    case bartlett = "Bartlett"
    case hamming = "Hamming"
    case hann = "Hann"
    case blackman = "Blackman"
    case blackmanHarris = "Blackman-Harris"
    case welch = "Welch"
    case gaussian25 = "Gaussian(a=2.5)"
    case gaussian35 = "Gaussian(a=3.5)"
    case gaussian45 = "Gaussian(a=4.5)"

    /// Builds a window of `size` samples (periodic form, suited to STFT overlap-add).
    public func make(size: Int) -> [Float] {
        guard size > 1 else { return [1] }
        switch self {
        case .rectangular:
            return [Float](repeating: 1, count: size)
        case .hann:
            return vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        case .hamming:
            return vDSP.window(ofType: Float.self, usingSequence: .hamming, count: size, isHalfWindow: false)
        case .blackman:
            return vDSP.window(ofType: Float.self, usingSequence: .blackman, count: size, isHalfWindow: false)
        default:
            let n = Double(size)
            return (0..<size).map { i -> Float in
                let x = Double(i)
                switch self {
                case .bartlett:
                    return Float(1 - abs((x - n / 2) / (n / 2)))
                case .blackmanHarris:
                    let a = 2 * Double.pi * x / n
                    return Float(0.35875 - 0.48829 * cos(a) + 0.14128 * cos(2 * a) - 0.01168 * cos(3 * a))
                case .welch:
                    let t = (x - n / 2) / (n / 2)
                    return Float(1 - t * t)
                case .gaussian25, .gaussian35, .gaussian45:
                    let alpha = self == .gaussian25 ? 2.5 : (self == .gaussian35 ? 3.5 : 4.5)
                    let t = (x - n / 2) / (n / 2)
                    return Float(exp(-0.5 * pow(alpha * t, 2)))
                default:
                    return 1
                }
            }
        }
    }

    /// Sum of window samples / size — used to normalize spectrum magnitudes.
    public func coherentGain(size: Int) -> Float {
        let w = make(size: size)
        return vDSP.sum(w) / Float(size)
    }
}
