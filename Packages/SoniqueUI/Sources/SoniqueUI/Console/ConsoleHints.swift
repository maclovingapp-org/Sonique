import AppKit
import Observation
import SwiftUI

/// What the status line shows (UX rebuild §1.8), in this order: the reason an action just could not happen
/// (5 s), a "done" message with how to undo it (5 s), the name and shortcut (or disabled reason) of the control
/// under the pointer, otherwise one line of guidance for the current state (`DocumentModel.statusGuidance`).
/// VoiceOver announces the first two kinds.
@MainActor
@Observable
public final class ConsoleHintState {
    public var hover: String?
    /// Why the last action could not happen.
    public private(set) var blocked: String?
    /// The last completed action ("Split at 0:31.2 · ⌘Z undoes").
    public private(set) var message: String?
    @ObservationIgnored private var clearMessage: Task<Void, Never>?
    @ObservationIgnored private var clearBlocked: Task<Void, Never>?
    /// Seconds a reason or a done message stays.
    public static let holdSeconds: Double = 5

    public init() {}

    /// The line to show, or nil for the state's guidance.
    public var current: String? { blocked ?? message ?? hover }

    /// Shows a "done" message for 5 seconds and announces it.
    public func show(_ text: String) {
        message = Self.sentence(text)
        AccessibilityNotification.Announcement(message ?? text).post()
        clearMessage?.cancel()
        clearMessage = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.holdSeconds))
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }

    /// Shows why an action could not happen, for 5 seconds, and announces it.
    public func block(_ text: String) {
        blocked = Self.sentence(text)
        AccessibilityNotification.Announcement(blocked ?? text).post()
        clearBlocked?.cancel()
        clearBlocked = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.holdSeconds))
            guard !Task.isCancelled else { return }
            self?.blocked = nil
        }
    }

    func setHover(_ text: String, active: Bool) {
        if active { hover = text } else if hover == text { hover = nil }
    }

    /// Sentence case, no closing period (the status line is one short line).
    static func sentence(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix(".") && !t.hasSuffix("…") { t.removeLast() }
        return t
    }
}

/// Shortcut text for deck and title-bar controls, read from `CommandRegistry` so it follows the
/// user's keymap.
@MainActor
enum ConsoleShortcuts {
    static func shortcut(_ id: CommandID) -> Shortcut? { CommandRegistry.shared.shortcut(for: id) }

    /// "⌥⌘M", or nil without a shortcut.
    static func display(_ id: CommandID) -> String? { shortcut(id)?.displayString }

    /// A key-hint cap: one key, or "SPACE". Nil when the shortcut has modifiers or no cap fits.
    static func cap(_ id: CommandID) -> String? {
        guard let s = shortcut(id), !s.command, !s.option, !s.control, !s.shift else { return nil }
        if s.key == "space" { return "SPACE" }
        return s.key.count == 1 ? s.key.uppercased() : nil
    }

    /// "Name · ⌥⌘M" for the status line.
    static func hint(_ title: String, _ id: CommandID?) -> String {
        guard let id, let d = display(id) else { return title }
        return "\(title) · \(d)"
    }

    /// "Name (⌥⌘M)" for tooltips.
    static func help(_ title: String, _ id: CommandID?) -> String {
        guard let id, let d = display(id) else { return title }
        return "\(title) (\(d))"
    }
}

extension View {
    /// Shows `text` in the hint line while the pointer is over this view.
    func consoleHint(_ text: String, _ hints: ConsoleHintState) -> some View {
        onHover { hints.setHover(text, active: $0) }
    }

    /// Places a view at a frame from `ConsoleMetrics` (size and centre; no offsets).
    func place(_ r: CGRect) -> some View {
        frame(width: max(r.width, 0), height: max(r.height, 0)).position(x: r.midX, y: r.midY)
    }
}

/// Reports scroll-wheel deltas while the pointer is over the view (the strip and the wheel), without
/// taking clicks away from SwiftUI.
struct ScrollWheelReader: ViewModifier {
    let onScroll: (_ dx: CGFloat, _ dy: CGFloat, _ precise: Bool) -> Void
    @State private var hovering = false
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    guard hovering else { return event }
                    onScroll(event.scrollingDeltaX, event.scrollingDeltaY, event.hasPreciseScrollingDeltas)
                    return nil
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

extension View {
    func onScrollWheel(_ action: @escaping (_ dx: CGFloat, _ dy: CGFloat, _ precise: Bool) -> Void) -> some View {
        modifier(ScrollWheelReader(onScroll: action))
    }
}
