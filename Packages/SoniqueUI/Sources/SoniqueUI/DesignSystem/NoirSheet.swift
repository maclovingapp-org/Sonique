import AppKit
import SwiftUI

/// The keys a sheet shows, checked against the rules (UX rebuild §1.10, S-11, S-12).
public struct SheetKeys: Equatable, Sendable {
    public let title: String
    public let primary: String?
    public let cancel: String?

    /// A sheet whose changes are live: one key, "Done", and Esc means Done.
    public var isLive: Bool { cancel == nil && primary == "Done" }

    /// One-verb primaries the rules allow ("Save" only saves the project; "Done" only for live sheets).
    public static let verbs: Set<String> = ["Apply", "Apply to All Audio", "Export…", "Share…", "Import", "Resample", "Split",
                                            "Remove Silences", "Transcribe", "Start Timer", "Add", "Generate", "Analyze", "Measure",
                                            "Done", "Close"]

    /// What breaks the rules, if anything.
    public var violations: [String] {
        var v: [String] = []
        if let p = primary, !Self.verbs.contains(p) { v.append("primary “\(p)” is not one of the action verbs") }
        if primary == "Done" && cancel != nil { v.append("a Done sheet is live and has no Cancel") }
        if primary != nil && primary != "Done" && primary != "Close" && cancel != "Cancel" { v.append("an action sheet needs Cancel beside its primary") }
        if primary == "Save" { v.append("“Save” only saves the project") }
        return v
    }
}

/// Records the keys of every sheet that is built, for the test that walks every sheet.
@MainActor
public enum SheetKeyLog {
    public static var isRecording = false
    public static private(set) var entries: [SheetKeys] = []
    public static func record(_ k: SheetKeys) { if isRecording { entries.append(k) } }
    public static func reset() { entries = [] }
}

/// The one sheet scaffold. Header: the sheet's glyph, the title (15 pt semibold) and an optional
/// caption. Content: a warning row when something needs saying first (why the
/// primary can't run, or what it will change), then `NoirSection`s that scroll once the sheet would be
/// taller than the window allows. Footer: secondary actions at the left, Cancel and the blue primary at the
/// right.
///
/// Keys (S-09, S-11): Return runs the primary, except while a text or number field is being typed in
/// (Return then commits the field). Esc cancels; in a live sheet (only "Done") Esc means Done.
public struct NoirSheet<Content: View, Secondary: View>: View {
    public enum Width: CGFloat, Sendable {
        case small = 440, medium = 560, large = 720
    }

    let title: String
    let systemImage: String
    let caption: String?
    let width: Width
    let primaryTitle: String?
    let primaryDisabledReason: String?
    let warning: String?
    let cancelTitle: String?
    let primary: () -> Void
    let cancel: (() -> Void)?
    let secondary: Secondary
    let content: Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.noirSheetMaxHeight) private var maxHeight
    @State private var editingField = false

    public init(_ title: String, systemImage: String, caption: String? = nil, width: Width = .medium,
                primaryTitle: String? = "Done", primaryDisabledReason: String? = nil, warning: String? = nil,
                cancelTitle: String? = "Cancel",
                cancel: (() -> Void)? = nil, primary: @escaping () -> Void = {},
                @ViewBuilder secondary: () -> Secondary, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.caption = caption
        self.width = width
        self.primaryTitle = primaryTitle
        self.primaryDisabledReason = primaryDisabledReason
        self.warning = warning
        self.cancelTitle = cancelTitle
        self.cancel = cancel
        self.primary = primary
        self.secondary = secondary()
        self.content = content()
    }

    static var headerHeight: CGFloat { 60 }
    static var footerHeight: CGFloat { 62 }

    var keys: SheetKeys { SheetKeys(title: title, primary: primaryTitle, cancel: cancelTitle) }

    public var body: some View {
        let _ = SheetKeyLog.record(keys)
        VStack(spacing: 0) {
            header
            Rectangle().fill(Noir.line).frame(height: 1)
            ScrollHeightCap(max: max(maxHeight - Self.headerHeight - Self.footerHeight, 160)) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // Why the primary can't run, or what it will change, comes first (S-36, S-15).
                        if let note = primaryDisabledReason ?? warning { NoirWarningRow(note) }
                        content
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
            }
            Rectangle().fill(Noir.line).frame(height: 1)
            footer
        }
        .frame(width: width.rawValue)
        .background(Noir.sheet)
        .noirScreen()
        .onExitCommand { keys.isLive ? primary() : runCancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidBeginEditingNotification)) { _ in editingField = true }
        .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidEndEditingNotification)) { _ in editingField = false }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Noir.ink)
                .frame(width: 30, height: 30)
                .background(Noir.keyShape.fill(Noir.roundKey))
                .accessibilityHidden(true)
            Text(title).font(Noir.sheetTitleFont).foregroundStyle(Noir.ink).lineLimit(2).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let caption { Text(caption).noirCaption(12).lineLimit(1) }
        }
        .padding(.horizontal, 20)
        .frame(height: Self.headerHeight - 1)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) { secondary }.fixedSize()
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                if let cancelTitle {
                    Button(cancelTitle) { runCancel() }
                        .buttonStyle(.noirLarge)
                        .keyboardShortcut(.cancelAction)
                }
                if let primaryTitle {
                    Button(primaryTitle) { primary() }
                        .buttonStyle(.noirPrimary)
                        // Return in a field commits the field, not the sheet (S-09).
                        .keyboardShortcut(Self.returnShortcut(editingField: editingField))
                        .disabled(primaryDisabledReason != nil)
                        .help(primaryDisabledReason ?? "")
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .frame(height: Self.footerHeight - 1)
    }

    /// Return presses the primary only when no field is being typed in.
    static func returnShortcut(editingField: Bool) -> KeyboardShortcut? { editingField ? nil : .defaultAction }

    private func runCancel() {
        if let cancel { cancel() } else { dismiss() }
    }
}

extension NoirSheet where Secondary == EmptyView {
    public init(_ title: String, systemImage: String, caption: String? = nil, width: Width = .medium,
                primaryTitle: String? = "Done", primaryDisabledReason: String? = nil, warning: String? = nil,
                cancelTitle: String? = "Cancel",
                cancel: (() -> Void)? = nil, primary: @escaping () -> Void = {},
                @ViewBuilder content: () -> Content) {
        self.init(title, systemImage: systemImage, caption: caption, width: width, primaryTitle: primaryTitle,
                  primaryDisabledReason: primaryDisabledReason, warning: warning, cancelTitle: cancelTitle, cancel: cancel, primary: primary,
                  secondary: { EmptyView() }, content: content)
    }
}

/// A warning row at the top of a sheet's content: an amber glyph and one or two sentences.
public struct NoirWarningRow: View {
    let text: String
    public init(_ text: String) { self.text = text }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Noir.warn)
            Text(text).font(.body).foregroundStyle(Noir.ink).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noirCard()
        .accessibilityElement(children: .combine)
    }
}
