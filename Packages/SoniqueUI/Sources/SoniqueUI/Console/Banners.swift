import AppKit
import SwiftUI

/// A message across the top of the timeline tray (UX rebuild §1.8): an icon, one plain sentence, an optional
/// action key, a "Details" disclosure for the technical text, and a close key. Errors stay until closed;
/// warnings stay 8 seconds; results (an export that finished) stay until closed.
@MainActor
public struct Banner: Identifiable, Equatable {
    public enum Style: Sendable { case warning, error, result }
    public let id = UUID()
    public var style: Style
    public var message: String
    public var details: String?
    public var actionTitle: String?
    public var action: (@MainActor () -> Void)?

    public init(_ message: String, style: Style, details: String? = nil, actionTitle: String? = nil, action: (@MainActor () -> Void)? = nil) {
        self.message = message
        self.style = style
        self.details = details
        self.actionTitle = actionTitle
        self.action = action
    }

    public nonisolated static func == (a: Banner, b: Banner) -> Bool { a.id == b.id }

    /// Seconds before it closes itself, or nil when it stays until closed.
    public var lifetime: Double? { style == .warning ? 8 : nil }
}

extension DocumentModel {
    /// Shows a banner. Warnings close themselves after 8 seconds.
    public func banner(_ b: Banner) {
        banners.removeAll { $0.message == b.message }
        banners.append(b)
        AccessibilityNotification.Announcement(b.message).post()
        if let life = b.lifetime {
            let id = b.id
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(life))
                self?.banners.removeAll { $0.id == id }
            }
        }
    }

    public func closeBanner(_ id: UUID) { banners.removeAll { $0.id == id } }

    /// The one line of guidance for the current state, when nothing else is on the status line (§1.8).
    public var statusGuidance: String { statusGuidance(compact: false) }

    /// The guidance line; `compact` gives the short form for a narrow deck (880 pt windows).
    public func statusGuidance(compact: Bool) -> String {
        if let n = recorder.countdown { return "Recording starts in \(n)" }
        if isRecording {
            let target = recordTargetName ?? "a new track"
            return compact ? "Recording to \(target) · R stops" : "Recording to \(target) · R or Space stops"
        }
        if timeline.effectiveTool != .selection { return "\(timeline.effectiveTool.title) tool · Esc returns to selecting" }
        if timeline.showEnvelopes { return "Editing volume curves · Esc to finish" }
        if !hasAudioContent { return compact ? "Add audio or press Record" : "Add audio or press Record to begin" }
        if project.isLooping && loopIsOnOutsidePlayhead && !isPlaying { return "Loop is on · Play starts at the playhead, outside the loop" }
        if !selection.clipIDs.isEmpty { return "⌫ deletes selected clips · Choose Range to edit inside a clip" }
        if !selection.isCursor { return compact ? "Space plays · Edit or add effects" : "Space plays from the playhead · Edit and Effects change the selection" }
        if !selection.labelIDs.isEmpty { return "⌫ deletes the selected markers · Double-click a marker to rename it" }
        return timeline.moveClipsByDefault ? "Drag clips to move them · Choose Range to select audio" : "Drag to select audio · Drag a clip's title to move it"
    }
}

/// The banner view: built from the Noir tokens only.
struct NoirBanner: View {
    let banner: Banner
    let close: () -> Void
    @State private var showDetails = false

    private var icon: String {
        switch banner.style {
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .result: "checkmark.circle.fill"
        }
    }

    private var tint: Color { banner.style == .result ? Noir.ok : Noir.warn }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true)
                Text(banner.message).font(.body).foregroundStyle(Noir.ink).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if banner.details != nil {
                    Button(showDetails ? "Hide Details" : "Details") { showDetails.toggle() }.buttonStyle(.noirCompact)
                }
                if let title = banner.actionTitle, let action = banner.action {
                    Button(title) { action(); close() }.buttonStyle(.noirCompact)
                }
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Noir.ink2)
                .help("Close")
                .accessibilityLabel("Close")
            }
            if showDetails, let d = banner.details {
                Text(d).font(Noir.label(10.5)).foregroundStyle(Noir.ink2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(Noir.card))
        .overlay(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).strokeBorder(tint.opacity(0.45), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(banner.message))
        .accessibilityIdentifier("banner")
    }
}

/// The stack of banners across the top of the timeline tray.
struct BannerStack: View {
    @Bindable var model: DocumentModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 6) {
            ForEach(model.banners) { b in
                NoirBanner(banner: b) { model.closeBanner(b.id) }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(8)
        .animation(Motion.adaptive(reduceMotion), value: model.banners)
    }
}
