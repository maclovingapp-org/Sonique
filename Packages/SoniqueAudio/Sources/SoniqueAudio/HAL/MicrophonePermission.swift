import AVFoundation
import Foundation

/// Microphone (TCC) authorization state.
public enum MicrophoneAccess: String, Sendable, Hashable {
    /// Never asked: Sonique asks the first time Record or input monitoring starts.
    case notDetermined
    case denied
    /// Blocked by a device-management profile or parental controls.
    case restricted
    case authorized

    public var isGranted: Bool { self == .authorized }
}

/// Sonique's only TCC permission. The input device is never opened before access is
/// granted, and access is requested only when recording or monitoring starts.
public enum MicrophonePermission {
    /// Current status (reading it never prompts).
    public static var status: MicrophoneAccess {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    /// Prompts if undetermined; returns whether access is granted.
    public static func request() async -> Bool {
        switch status {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        }
    }

    /// Deep link to System Settings ▸ Privacy & Security ▸ Microphone.
    public static var settingsURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }
}
