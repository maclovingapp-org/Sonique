import AppKit
import SoniqueCore

/// Stable identifier of a command ("edit.cut"). Used by menus, keymaps, the command
/// palette, macros and Sonique Script.
public struct CommandID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, Comparable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ raw: String) { rawValue = raw }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }
    public static func < (a: CommandID, b: CommandID) -> Bool { a.rawValue < b.rawValue }
}

/// What a command runs against.
@MainActor
public struct CommandContext {
    public let document: DocumentModel?
    public let app: AppController

    /// Parameters when invoked from a macro or script (empty from menus).
    public var parameters: [String: CommandArgument] = [:]
}

/// A loosely-typed argument for macro/script invocation.
public enum CommandArgument: Sendable, Hashable {
    case number(Double), string(String), bool(Bool)

    public var number: Double? {
        switch self {
        case let .number(d): d
        case let .bool(b): b ? 1 : 0
        case let .string(s): Double(s)
        }
    }

    public var string: String {
        switch self {
        case let .number(d): String(d)
        case let .bool(b): b ? "true" : "false"
        case let .string(s): s
        }
    }

    public var bool: Bool {
        switch self {
        case let .bool(b): b
        case let .number(d): d != 0
        case let .string(s): ["1", "true", "yes", "on"].contains(s.lowercased())
        }
    }
}

/// Declares a scripting parameter of a command.
public struct CommandParameter: Sendable, Hashable {
    public enum Kind: String, Sendable { case number, string, bool, time, choice }
    public var id: String
    public var name: String
    public var kind: Kind
    public var defaultValue: CommandArgument?
    public var choices: [String]?

    public init(_ id: String, _ name: String, _ kind: Kind, default d: CommandArgument? = nil, choices: [String]? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        defaultValue = d
        self.choices = choices
    }
}

/// A user-invocable action.
@MainActor
public struct SoniqueCommand: Identifiable {
    public let id: CommandID
    public let title: String
    /// Top-level menu (for the palette's category column and shortcut editor grouping).
    public let category: String
    public let systemImage: String?
    public let help: String
    public let requiresDocument: Bool
    public let parameters: [CommandParameter]
    public let isEnabled: @MainActor (CommandContext) -> Bool
    public let isChecked: (@MainActor (CommandContext) -> Bool)?
    public let perform: @MainActor (CommandContext) -> Void
    /// When the command is blocked (edit, transport, view, app).
    public let commandClass: CommandClass
    /// The title with its context, for Search ("Snap: Off", "Track Color: Blue"). Defaults to `title`.
    public var searchTitle: String
    /// Other words people search for ("louder", "mp3", "chapter").
    public var keywords: [String]
    /// Kept only so 1.1.1 scripts, macros and the Audacity keymap still work: not in Search, menus or the
    /// shortcut list.
    public var isHidden: Bool
    /// A shorter name for deck keys ("Trim" for Trim to Selection). Defaults to `title`.
    public var shortTitle: String
    /// Plain words for why `isEnabled` is false right now (shown as tooltip and status line).
    public let unavailableReason: (@MainActor (CommandContext) -> String?)?

    public init(
        _ id: CommandID,
        _ title: String,
        category: String,
        image: String? = nil,
        help: String = "",
        requiresDocument: Bool = true,
        parameters: [CommandParameter] = [],
        enabled: (@MainActor (CommandContext) -> Bool)? = nil,
        checked: (@MainActor (CommandContext) -> Bool)? = nil,
        commandClass: CommandClass? = nil,
        reason: (@MainActor (CommandContext) -> String?)? = nil,
        perform: @escaping @MainActor (CommandContext) -> Void
    ) {
        self.id = id
        self.title = title
        self.category = category
        systemImage = image
        self.help = help
        self.requiresDocument = requiresDocument
        self.parameters = parameters
        let needsDoc = requiresDocument
        isEnabled = { ctx in
            if needsDoc && ctx.document == nil { return false }
            return enabled?(ctx) ?? true
        }
        isChecked = checked
        self.perform = perform
        self.commandClass = commandClass ?? CommandClass.inferred(for: id)
        unavailableReason = reason
        searchTitle = title
        keywords = []
        isHidden = false
        shortTitle = title
    }
}

/// App-specific services the UI package asks the app target for.
@MainActor
public protocol AppHost: AnyObject {
    func newDocument(template: ProjectTemplate?, startRecording: Bool)
    func openDocumentPanel()
    func open(urls: [URL])
    func showHome()
    func showSettings(pane: SettingsPane?)
    func showOnboarding()
    func showAbout()
    func showHelpDocument(_ doc: HelpDocument)
    func checkForUpdates()
    var updaterStatus: UpdaterStatus { get }
    /// Sparkle's automatic checks (Settings ▸ Updates).
    var automaticallyChecksForUpdates: Bool { get set }
    /// Seconds between automatic checks.
    var updateCheckInterval: TimeInterval { get set }
    /// Beta versions as well as stable ones.
    var receivesBetaUpdates: Bool { get set }
    /// Opens a project or audio file and returns its document once loaded (scripts, macros).
    func openDocument(_ url: URL) async throws -> DocumentModel
    /// Creates a new empty project and returns it.
    func makeNewDocument() -> DocumentModel?
    func currentDocumentModel() -> DocumentModel?
    func allDocumentModels() -> [DocumentModel]
    func recentDocumentURLs() -> [URL]
    func clearRecentDocuments()
}

/// Update availability as reported by the app's Sparkle integration.
public struct UpdaterStatus: Sendable, Hashable {
    public var isConfigured: Bool
    public var canCheck: Bool
    public var lastCheck: Date?
    public var feedURL: String

    public init(isConfigured: Bool, canCheck: Bool, lastCheck: Date?, feedURL: String) {
        self.isConfigured = isConfigured
        self.canCheck = canCheck
        self.lastCheck = lastCheck
        self.feedURL = feedURL
    }
}

/// App-level coordinator: command registry access, app host, shared services.
@MainActor
@Observable
public final class AppController {
    public static let shared = AppController()
    @ObservationIgnored public weak var host: (any AppHost)?
    public let settings = AppSettings.shared
    /// Bumps when commands/keymaps change so menus rebuild.
    public var commandsRevision = 0 {
        didSet { if NSApp?.mainMenu != nil { MainMenuBuilder.install() } }
    }

    public var currentDocument: DocumentModel? { host?.currentDocumentModel() }

    public func context(for doc: DocumentModel? = nil, parameters: [String: CommandArgument] = [:]) -> CommandContext {
        CommandContext(document: doc ?? currentDocument, app: self, parameters: parameters)
    }

    /// Runs a command by id against the current (or given) document.
    @discardableResult
    public func run(_ id: CommandID, document: DocumentModel? = nil, parameters: [String: CommandArgument] = [:]) -> Bool {
        guard let cmd = CommandRegistry.shared.command(id) else { return false }
        let ctx = context(for: document, parameters: parameters)
        let a = cmd.availability(ctx)
        guard a.isEnabled else {
            if let r = a.reason, let d = ctx.document { d.toast(r, style: .warning) }
            return false
        }
        cmd.perform(ctx)
        return true
    }
}

/// All registered commands.
@MainActor
public final class CommandRegistry {
    public static let shared = CommandRegistry()
    public private(set) var byID: [CommandID: SoniqueCommand] = [:]
    public private(set) var ordered: [SoniqueCommand] = []

    init() { registerBuiltIns() }

    public func register(_ c: SoniqueCommand) {
        if byID[c.id] == nil { ordered.append(c) } else if let i = ordered.firstIndex(where: { $0.id == c.id }) { ordered[i] = c }
        byID[c.id] = c
    }

    public func command(_ id: CommandID) -> SoniqueCommand? { byID[id] }

    /// The registry title of a command: what every surface and every undo step calls it.
    public static func title(_ id: CommandID) -> String { shared.command(id)?.title ?? id.rawValue }

    /// Adds Search words and context to a registered command.
    func describe(_ id: CommandID, search: String? = nil, keywords: [String] = [], hidden: Bool? = nil, short: String? = nil) {
        guard var c = byID[id] else { return }
        if let search { c.searchTitle = search }
        if let short { c.shortTitle = short }
        c.keywords += keywords
        if let hidden { c.isHidden = hidden }
        register(c)
    }

    /// Commands people can find: not hidden aliases.
    public var visible: [SoniqueCommand] { ordered.filter { !$0.isHidden } }

    /// Effective shortcut for a command: user override, else the active keymap default.
    public func shortcut(for id: CommandID, prefs: Preferences.Shortcuts = AppSettings.shared.prefs.shortcuts) -> Shortcut? {
        if let o = prefs.overrides[id.rawValue] { return o.isEmpty ? nil : Shortcut(parsing: o) }
        return Keymap.named(prefs.keymap).shortcuts[id]
    }

    /// Extra shortcuts of the active keymap (⌘F for Search, ⌘← for Go to Start), as (command, shortcut).
    public func alternateShortcuts(prefs: Preferences.Shortcuts = AppSettings.shared.prefs.shortcuts) -> [(CommandID, Shortcut)] {
        Keymap.named(prefs.keymap).alternates.filter { prefs.overrides[$0.0.rawValue] == nil }
    }

    /// Commands whose shortcut equals `s` (conflict detection).
    public func commands(using s: Shortcut) -> [SoniqueCommand] {
        ordered.filter { shortcut(for: $0.id) == s }
    }

    private func registerBuiltIns() {
        registerFileCommands()
        registerEditCommands()
        registerSelectCommands()
        registerViewCommands()
        registerTracksCommands()
        registerToolsCommands()
        registerHelpCommands()
        registerEffectCommands()
        registerTransportCommands()
        describeForSearch()
    }
}
