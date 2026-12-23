import AppKit
import SoniqueCore
import SoniqueDSP

extension CommandRegistry {
    /// `gen.<id>`, `fx.<id>`, `an.<id>` for every built-in descriptor, plus repeat/profile commands.
    func registerEffectCommands() {
        for d in EffectRegistry.all {
            let prefix = d.kind == .generator ? "gen" : (d.kind == .analyzer ? "an" : "fx")
            let menu = d.kind == .generator ? "Effects ▸ Generate" : (d.kind == .analyzer ? "Effects ▸ Analyze" : "Effects")
            let params = d.params.map { spec -> CommandParameter in
                switch spec.kind {
                case let .number(_, _, def, _, _, _): CommandParameter(spec.id, spec.name, .number, default: .number(def))
                case let .integer(_, _, def, _): CommandParameter(spec.id, spec.name, .number, default: .number(Double(def)))
                case let .choice(options, def): CommandParameter(spec.id, spec.name, .choice, default: .number(Double(def)), choices: options)
                case let .toggle(def): CommandParameter(spec.id, spec.name, .bool, default: .bool(def))
                case let .text(def): CommandParameter(spec.id, spec.name, .string, default: .string(def))
                case .curve: CommandParameter(spec.id, spec.name, .string)
                }
            }
            register(SoniqueCommand(
                CommandID("\(prefix).\(d.id)"), d.isInstant ? d.name : d.name + "…", category: menu + (d.isLegacy ? " ▸ Legacy" : " ▸ \(d.category.rawValue)"),
                image: nil, help: d.summary, parameters: params,
                // Fade In and Fade Out act at once, so they need a dragged range over unlocked audio, like TRIM;
                // everything else opens a sheet that says what it applies to (§1.2, C-06).
                enabled: { ctx in
                    guard let doc = ctx.document else { return false }
                    if d.kind == .generator { return true }
                    return d.isInstant ? doc.selectedAudioRangeHasContent : doc.hasAudioContent
                },
                reason: { ctx in
                    guard d.isInstant, let doc = ctx.document, doc.hasAudioContent else { return "Add some audio first" }
                    return doc.instantEffectUnavailableReason
                },
                perform: { ctx in
                    guard let doc = ctx.document else { return }
                    if ctx.parameters.isEmpty {
                        // Fade In and Fade Out act at once on every surface (C-06); everything else has a sheet.
                        if d.isInstant { doc.applyInstantEffect(d) } else { doc.openEffect(id: d.id) }
                    } else {
                        var p = d.defaultParameters
                        for (k, v) in ctx.parameters { p.values[k] = v.number.map { .number($0) } ?? .text(v.string) }
                        doc.applyEffect(id: d.id, parameters: p.normalized(for: d.params))
                    }
                }))
        }
        doc("fx.repeatLast", "Repeat Last Effect", "Effects", image: "arrow.clockwise", enabled: { $0.lastEffect != nil }) { $0.repeatLast(.effect) }
        doc("gen.repeatLast", "Repeat Last Generator", "Effects ▸ Generate", enabled: { $0.lastGenerator != nil }) { $0.repeatLast(.generator) }
        doc("an.repeatLast", "Repeat Last Analyzer", "Effects ▸ Analyze", enabled: { $0.lastAnalyzer != nil }) { $0.repeatLast(.analyzer) }
        doc("fx.getNoiseProfile", "Get Noise Profile", "Effects", image: "waveform.badge.magnifyingglass", enabled: { $0.hasSelection }) { $0.captureNoiseProfile() }
        doc("fx.addRealtime", "Show Track Effects (Alias)", "Effects", image: "slider.horizontal.3") { $0.panels.show(.effectsRack) }
        doc("fx.masterRack", "Master Effects", "Effects", image: "dial.high") { $0.showTrackEffects(.master) }
        app("fx.managePlugins", "Manage Plug-ins…", "Effects", image: "puzzlepiece.extension") { $0.app.host?.showSettings(pane: .effects) }
        doc("an.contrast", "Contrast", "Effects ▸ Analyze", image: "circle.lefthalf.filled") { $0.panels.show(.contrast) }
        doc("an.plotSpectrumPanel", "Show Spectrum (Alias)", "Effects ▸ Analyze", image: "chart.bar.xaxis") { $0.panels.show(.plotSpectrum) }
    }
}

extension DocumentModel {
    /// Browsing an effect always opens its explanation and preview before changing audio.
    public func openEffect(id: String) {
        guard let d = EffectRegistry.descriptor(id: id) else { return }
        // Fade In and Fade Out are instant on every surface (§1.10).
        if d.isInstant { applyInstantEffect(d); return }
        noteRecentEffect(id)
        if d.id == "sonique.contrast" { panels.show(.contrast); return }
        if d.id == "sonique.plotSpectrum" { panels.show(.plotSpectrum); return }
        sheet = .effect(id: id, mode: .apply)
    }
}

extension DocumentModel {
    /// Remembers an effect for the EFFECT picker's "Recent" list (newest first, at most six).
    public func noteRecentEffect(_ id: String) {
        var r = settings.prefs.recentEffects.filter { $0 != id }
        r.insert(id, at: 0)
        settings.prefs.recentEffects = Array(r.prefix(6))
    }
}

/// Generate / Effect / Analyze menus built from the registry (and Audio Units).
@MainActor
enum EffectMenus {
    static var audioUnitItems: (_ kind: EffectKind, _ menu: NSMenu) -> Void = { _, _ in }

    /// The Effects menu: the everyday effects first, then the categories, Generate, Analyze, Audio Units,
    /// Master Effects and plug-ins (UX rebuild §1.7, C-26).
    static func effectsMenu() -> [MenuNode] {
        var out: [MenuNode] = [.command("fx.repeatLast"), .separator,
                               .command("fx.sonique.fadeIn"), .command("fx.sonique.fadeOut"), .command("fx.sonique.amplify"), .command("fx.sonique.normalize"),
                               .separator]
        out += nodes(.effect).filter { node in
            if case let .command(id) = node { return !["fx.repeatLast", "fx.addRealtime", "fx.masterRack", "fx.managePlugins"].contains(id.rawValue) }
            return true
        }
        out += [.separator,
                .submenu("Generate", nodes(.generator)),
                .submenu("Analyze", nodes(.analyzer)),
                .separator,
                .command("tools.gainStaging"), .command("fx.masterRack"), .command("fx.managePlugins")]
        return out
    }

    static func nodes(_ kind: EffectKind) -> [MenuNode] {
        let prefix = kind == .generator ? "gen" : (kind == .analyzer ? "an" : "fx")
        var out: [MenuNode] = [.command(CommandID("\(prefix).repeatLast"))]
        switch kind {
        case .effect: out += [.separator]
        case .analyzer: out += [.separator, .command("an.contrast")]
        case .generator: out += [.separator]
        }
        let descriptors = EffectRegistry.descriptors(kind: kind).filter { !AppSettings.shared.prefs.effects.disabledEffects.contains($0.id) }
        let grouping = AppSettings.shared.prefs.effects.grouping
        if kind == .effect && grouping != .flat {
            for cat in EffectCategory.allCases {
                let items = descriptors.filter { $0.category == cat && !$0.isLegacy }
                guard !items.isEmpty else { continue }
                out.append(.submenu(cat.rawValue, items.map { .command(CommandID("fx.\($0.id)")) }))
            }
            let legacy = descriptors.filter(\.isLegacy)
            if !legacy.isEmpty { out.append(.submenu("Legacy", legacy.map { .command(CommandID("fx.\($0.id)")) })) }
            if kind == .effect { out.insert(.command("fx.getNoiseProfile"), at: 4) }
        } else {
            out += descriptors.sorted { $0.name < $1.name }.map { .command(CommandID("\(prefix).\($0.id)")) }
        }
        if kind != .analyzer {
            out.append(.separator)
            out.append(.dynamic("Audio Units") { menu in audioUnitItems(kind, menu) })
        }
        return out
    }
}
