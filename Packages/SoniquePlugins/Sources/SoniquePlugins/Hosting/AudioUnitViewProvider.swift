import AppKit
import AudioToolbox
import CoreAudioKit

/// Loads the editor UI for a hosted Audio Unit.
///
/// Custom views come from `AUAudioUnit.requestViewController` — for out-of-process units that is
/// a remote view bridged into Sonique's process by CoreAudioKit, ready to embed in a glass window.
/// Units without a custom view fall back to the generic editor: Sonique's own SwiftUI editor
/// driven by `AudioUnitParameterModel`, or CoreAudioKit's `AUGenericViewController`.
@MainActor
public enum AudioUnitViewProvider {
    /// What to show in the plug-in window.
    public enum Editor {
        /// The plug-in's own view controller.
        case custom(NSViewController)
        /// No custom view: show the generic parameter editor.
        case generic
    }

    /// The plug-in's custom view controller, or nil when it has none (or it failed to load).
    public static func requestCustomViewController(for host: AudioUnitHost) async -> NSViewController? {
        guard !host.isInvalidated, host.audioUnit.providesUserInterface || AudioUnitScanner.component(host.componentID)?.hasCustomView == true else {
            return nil
        }
        let signpost = PluginsLog.signposter.beginInterval("AU view")
        defer { PluginsLog.signposter.endInterval("AU view", signpost) }
        let box: ViewControllerBox = await withCheckedContinuation { continuation in
            host.audioUnit.requestViewController { @Sendable controller in
                continuation.resume(returning: ViewControllerBox(controller: controller))
            }
        }
        if box.controller == nil {
            PluginsLog.hosting.notice("\(host.componentID.rawValue, privacy: .public) returned no custom view; using the generic editor")
        }
        return box.controller
    }

    /// The custom view when available, otherwise `.generic`.
    public static func editor(for host: AudioUnitHost) async -> Editor {
        if let controller = await requestCustomViewController(for: host) { return .custom(controller) }
        return .generic
    }

    /// CoreAudioKit's stock generic editor for the unit (sliders for every parameter).
    public static func systemGenericViewController(for host: AudioUnitHost) -> NSViewController {
        let controller = AUGenericViewController()
        controller.auAudioUnit = host.audioUnit
        return controller
    }

    /// A reasonable initial window content size for a custom view.
    public static func preferredContentSize(of controller: NSViewController) -> CGSize {
        let size = controller.preferredContentSize
        if size.width > 1, size.height > 1 { return size }
        let frame = controller.view.frame.size
        return frame.width > 1 && frame.height > 1 ? frame : CGSize(width: 480, height: 320)
    }
}

/// Carries the (main-thread) view controller out of the completion handler.
private struct ViewControllerBox: @unchecked Sendable {
    let controller: NSViewController?
}
