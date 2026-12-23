import AppKit
import MaclovingOnboarding
import SoniqueAudio
import SoniqueUI

/// First-run onboarding on the shared Macloving template: what Sonique does, the microphone (optional),
/// and how to start, in the words of the Home screen that opens next (A-20). Reopens from Help › Show
/// Welcome Screens.
@MainActor
enum SoniqueOnboarding {
    @OnboardingBuilder
    static func pages() -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: MaclovingOnboarding.welcomeTitle,
            message: "Record, edit and mix audio, then export it in the format you need.",
            items: [
                OnboardingItem(symbol: "waveform", title: "Edit with many tracks", detail: "Cut, fade and arrange clips, with undo for every step."),
                OnboardingItem(symbol: "slider.horizontal.3", title: "Effects", detail: "Fades, volume, noise reduction and more, with a preview before you apply."),
                OnboardingItem(symbol: "square.and.arrow.up", title: "Export anywhere", detail: "WAV, AIFF, FLAC, Apple Lossless, AAC, MP3, Ogg Vorbis, Opus and more."),
            ]
        )
        OnboardingPage.permission(microphone)
        OnboardingPage.done(
            title: "Start a project",
            message: "Your audio stays on your Mac. Sonique never uploads it.",
            items: [
                OnboardingItem(symbol: "folder", title: "Open a file", detail: "Open File… on the Home screen, or drag audio onto Sonique."),
                OnboardingItem(symbol: "record.circle", title: "Record", detail: "New Recording checks your microphone, then records your voice."),
                OnboardingItem(symbol: "graduationcap", title: "Try the demo", detail: "Open the Demo Project on the Home screen for a five-step tour."),
            ],
            finishTitle: "Open Sonique"
        )
    }

    /// " (⌘N)" for a command's current shortcut, or nothing when it has none.
    static func key(_ id: CommandID) -> String {
        CommandRegistry.shared.shortcut(for: id).map { " (\($0.displayString))" } ?? ""
    }

    /// Optional: Sonique works without it, and asks again the first time you record.
    static var microphone: OnboardingPermission {
        OnboardingPermission(
            id: "microphone",
            name: "Microphone",
            symbol: OnboardingSymbol("mic.fill", tint: .red),
            reason: "Sonique uses the microphone only while you record or monitor an input. Editing and playback work without it.",
            instructions: "Turn on Sonique under Microphone. You can also skip this; Sonique asks the first time you record.",
            settingsURL: MicrophonePermission.settingsURL ?? URL(string: "x-apple.systempreferences:com.apple.preference.security")!,
            isGranted: { MicrophonePermission.status.isGranted },
            request: {
                // Asks macOS for access (adds Sonique to the list). Never opens the input device.
                Task { _ = await MicrophonePermission.request() }
            }
        )
    }
}
