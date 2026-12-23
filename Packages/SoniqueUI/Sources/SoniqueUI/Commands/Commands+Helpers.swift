import AppKit
import SoniqueCore

extension CommandRegistry {
    /// Registers a document command.
    func doc(
        _ id: CommandID, _ title: String, _ category: String, image: String? = nil, help: String = "",
        parameters: [CommandParameter] = [],
        enabled: (@MainActor (DocumentModel) -> Bool)? = nil,
        checked: (@MainActor (DocumentModel) -> Bool)? = nil,
        kind: CommandClass? = nil,
        reason: (@MainActor (DocumentModel) -> String?)? = nil,
        _ perform: @escaping @MainActor (DocumentModel) -> Void
    ) {
        let liftedReason = CommandRegistry.liftReason(reason)
        register(SoniqueCommand(
            id, title, category: category, image: image, help: help, requiresDocument: true, parameters: parameters,
            enabled: CommandRegistry.lift(enabled),
            checked: CommandRegistry.lift(checked),
            commandClass: kind,
            reason: liftedReason,
            perform: { ctx in if let d = ctx.document { perform(d) } }
        ))
    }

    /// Registers a document command that reads script/macro parameters.
    func docWithArgs(
        _ id: CommandID, _ title: String, _ category: String, image: String? = nil, help: String = "",
        parameters: [CommandParameter],
        enabled: (@MainActor (DocumentModel) -> Bool)? = nil,
        _ perform: @escaping @MainActor (DocumentModel, [String: CommandArgument]) -> Void
    ) {
        register(SoniqueCommand(
            id, title, category: category, image: image, help: help, requiresDocument: true, parameters: parameters,
            enabled: CommandRegistry.lift(enabled),
            perform: { ctx in if let d = ctx.document { perform(d, ctx.parameters) } }
        ))
    }

    /// Registers an app-level command (works with no document open).
    func app(
        _ id: CommandID, _ title: String, _ category: String, image: String? = nil, help: String = "",
        enabled: (@MainActor (CommandContext) -> Bool)? = nil,
        checked: (@MainActor (CommandContext) -> Bool)? = nil,
        kind: CommandClass? = nil,
        _ perform: @escaping @MainActor (CommandContext) -> Void
    ) {
        register(SoniqueCommand(id, title, category: category, image: image, help: help, requiresDocument: false, enabled: enabled, checked: checked, commandClass: kind, perform: perform))
    }

    /// Adapts a document reason to a context reason.
    static func liftReason(_ r: (@MainActor (DocumentModel) -> String?)?) -> (@MainActor (CommandContext) -> String?)? {
        guard let r else { return nil }
        let adapted: @MainActor (CommandContext) -> String? = { ctx in
            guard let d = ctx.document else { return nil }
            return r(d)
        }
        return adapted
    }

    /// Adapts a document predicate to a context predicate.
    static func lift(_ f: (@MainActor (DocumentModel) -> Bool)?) -> (@MainActor (CommandContext) -> Bool)? {
        guard let f else { return nil }
        let adapted: @MainActor (CommandContext) -> Bool = { ctx in
            guard let d = ctx.document else { return false }
            return f(d)
        }
        return adapted
    }

    /// Sends a standard AppKit action up the responder chain (Save, Close, …).
    static func sendAction(_ selector: Selector) {
        NSApp.sendAction(selector, to: nil, from: nil)
    }
}
