import SoniqueCore
import SoniqueDSP
import SoniquePlugins
import SwiftUI

/// Track Effects: effects that stay adjustable on a track or on the whole mix while you play. It shows
/// the selected track's effects (or the Master's), and the chain an FX key chose until the selection
/// changes, unless the pin is on (P-20). A removed track falls back to the selection (P-21).
struct EffectsRackPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let target = model.currentRackTarget
        let effects = model.rackEffects(target)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                NoirPopup("Effects on", selection: Binding(get: { target }, set: { model.rackTarget = $0 }), maxWidth: 150) {
                    ForEach(model.project.audioTracks) { Text($0.name).tag(RackTarget.track($0.id)) }
                    Text("Master").tag(RackTarget.master)
                }
                Button { model.rackPinned.toggle(); if model.rackPinned { model.rackTarget = target } } label: {
                    Image(systemName: model.rackPinned ? "pin.fill" : "pin")
                }
                .buttonStyle(NoirTrayKeyStyle(width: 24, height: 24, isOn: model.rackPinned))
                .help(model.rackPinned ? "Pinned to \(model.rackTargetName(target)). Click to follow the selected track again." : "Keep showing \(model.rackTargetName(target)) whatever is selected")
                .accessibilityLabel("Pin to \(model.rackTargetName(target))")
                .accessibilityValue(model.rackPinned ? "On" : "Off")
                Spacer(minLength: 4)
                if !effects.isEmpty {
                    let off = model.rackIsBypassed(target)
                    Button { model.setRackBypassed(target, !off) } label: { Image(systemName: "power") }
                        .buttonStyle(NoirIconKeyStyle(size: 24, isOn: !off))
                        .help(off ? "Turn all of \(model.rackTargetName(target))'s effects back on" : "Turn off all of \(model.rackTargetName(target))'s effects to compare")
                        .accessibilityLabel("All effects on \(model.rackTargetName(target))")
                        .accessibilityValue(off ? "Off" : "On")
                }
            }
            .padding(.horizontal, PanelHeader.padding)
            .padding(.vertical, 8)
            if effects.isEmpty {
                NoirEmptyState(target == .master ? "Effects here change the whole mix as you play, and are part of the export. Use Add Effect above." : "Effects here stay adjustable while you play. Use Add Effect above.",
                               systemImage: "slider.horizontal.3") { EmptyView() }
            } else {
                ScrollView {
                    RackSection(model: model, target: target)
                        .padding(.horizontal, PanelHeader.padding)
                        .padding(.bottom, 12)
                }
            }
        }
        .onAppear { PluginsService.shared.ensureScanned() }
    }
}

/// One chain (track or whole mix): rows reordered by their grip.
struct RackSection: View {
    @Bindable var model: DocumentModel
    let target: RackTarget
    @State private var dropIndex: Int?

    var body: some View {
        let effects = model.rackEffects(target)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(effects.enumerated()), id: \.element.id) { index, e in
                VStack(spacing: 2) {
                    insertionLine(visible: dropIndex == index)
                    RackRow(model: model, target: target, effect: e, index: index, count: effects.count)
                        .dropDestination(for: String.self) { items, _ in
                            defer { dropIndex = nil }
                            guard let s = items.first, let from = effects.firstIndex(where: { $0.id.uuidString == s }) else { return false }
                            model.moveRackEffects(in: target, from: [from], to: index)
                            return true
                        } isTargeted: { t in if t { dropIndex = index } else if dropIndex == index { dropIndex = nil } }
                }
            }
            Color.clear.frame(height: 18)
                .overlay(alignment: .top) { insertionLine(visible: dropIndex == effects.count) }
                .dropDestination(for: String.self) { items, _ in
                    defer { dropIndex = nil }
                    guard let s = items.first, let from = effects.firstIndex(where: { $0.id.uuidString == s }) else { return false }
                    model.moveRackEffects(in: target, from: [from], to: effects.count)
                    return true
                } isTargeted: { t in if t { dropIndex = effects.count } else if dropIndex == effects.count { dropIndex = nil } }
        }
    }

    private func insertionLine(visible: Bool) -> some View {
        Capsule().fill(Noir.ink).frame(height: 2).opacity(visible ? 1 : 0).accessibilityHidden(true)
    }
}

struct RackRow: View {
    @Bindable var model: DocumentModel
    let target: RackTarget
    let effect: EffectInstance
    let index: Int
    let count: Int

    private var descriptor: EffectDescriptor? { EffectRegistry.descriptor(id: effect.effectID) }
    private var name: String { effect.audioUnit?.name ?? descriptor?.name ?? effect.effectID }
    private var subtitle: String? {
        if let p = effect.presetName, !p.isEmpty { return p }
        return effect.audioUnit?.manufacturerName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Noir.ink3)
                    .frame(width: 14, height: 24)
                    .contentShape(Rectangle())
                    .draggable(effect.id.uuidString)
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
                Button { model.setRackEffect(effect.id, in: target, enabled: !effect.isEnabled) } label: { Image(systemName: "power") }
                    .buttonStyle(NoirIconKeyStyle(size: 24, isOn: effect.isEnabled))
                    .help(effect.isEnabled ? "Turn \(name) off" : "Turn \(name) on")
                    .accessibilityLabel(name)
                    .accessibilityValue(effect.isEnabled ? Text("On") : Text("Off"))
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.body.weight(.semibold)).foregroundStyle(effect.isEnabled ? Noir.ink : Noir.ink2).lineLimit(1)
                    if let subtitle { Text(subtitle).font(Noir.detailFont).foregroundStyle(Noir.ink2).lineLimit(1) }
                }
                Spacer(minLength: 4)
                Button("Edit") { model.editRackEffect(effect.id, in: target) }
                    .buttonStyle(NoirTrayKeyStyle(height: 24))
                    .help("Open \(name)'s settings (or double-click the row)")
                    .accessibilityLabel("Edit \(name)")
                NoirMoreMenu("More for \(name)") {
                    if let presets = descriptor?.factoryPresets, !presets.isEmpty {
                        Menu("Presets") {
                            ForEach(presets) { p in
                                Button(p.name) { model.mutateRack(target, name: "Effect Preset") { list in if let i = list.firstIndex(where: { $0.id == effect.id }) { list[i].parameters = p.parameters.normalized(for: descriptor?.params ?? []); list[i].presetName = p.name } } }
                            }
                        }
                        NoirMenuSeparator()
                    }
                    Button("Move Up") { model.moveRackEffects(in: target, from: [index], to: index - 1) }.disabled(index == 0)
                    Button("Move Down") { model.moveRackEffects(in: target, from: [index], to: index + 2) }.disabled(index == count - 1)
                    if case .track = target, !effect.isAudioUnit {
                        Button("Make Permanent…") { model.makeRackEffectPermanent(effect.id, from: target) }
                            .disabled(model.makePermanentUnavailableReason(effect.id, in: target) != nil)
                            .help(model.makePermanentUnavailableReason(effect.id, in: target) ?? "Apply this effect to the track's audio and remove it from the track")
                    }
                    NoirMenuSeparator()
                    Button("Remove", role: .destructive) { model.removeRackEffect(effect.id, from: target) }
                }
            }
            HStack(spacing: 6) {
                Text("Original").noirCaption(9.5)
                NoirSlider("Dry and wet mix for \(name)", value: Binding(get: { effect.wetDry }, set: { model.setRackEffect(effect.id, in: target, wetDry: $0) }), in: 0...1,
                           defaultValue: 1, valueText: { String(format: "%.0f%%", $0 * 100) })
                Text("Effect").noirCaption(9.5)
            }
        }
        .padding(10)
        .noirCard()
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.editRackEffect(effect.id, in: target) }
        .accessibilityElement(children: .contain)
    }
}

/// "Add Effect": built-in real-time effects by category, then Audio Units by manufacturer. The new effect's
/// settings open at once (P-25).
struct AddEffectMenu: View {
    @Bindable var model: DocumentModel
    let target: RackTarget

    var body: some View {
        Menu {
            ForEach(EffectCategory.allCases, id: \.self) { cat in
                let items = EffectRegistry.realtimeEffects.filter { $0.category == cat }
                if !items.isEmpty {
                    Menu(cat.rawValue) {
                        ForEach(items) { d in
                            Button(d.name) { model.addRackEffect(d.id, parameters: d.defaultParameters, target: target, openSettings: true) }
                        }
                    }
                }
            }
            NoirMenuSeparator()
            let catalog = PluginsService.shared.catalog
            if !catalog.favorites.isEmpty {
                Menu("Favorite Audio Units") {
                    ForEach(catalog.favorites) { c in Button(c.name) { model.addRackAudioUnit(c.reference, target: target, openSettings: true) }.disabled(!c.canLoadInSandbox) }
                }
            }
            Menu("Audio Units") {
                ForEach(catalog.sections(kinds: [.effect, .musicEffect])) { section in
                    Menu(section.title) {
                        ForEach(section.components) { c in
                            Button(c.name) { model.addRackAudioUnit(c.reference, target: target, openSettings: true) }.disabled(!c.canLoadInSandbox)
                        }
                    }
                }
                // Why some are greyed out (P-26).
                if catalog.sections(kinds: [.effect, .musicEffect]).contains(where: { $0.components.contains { !$0.canLoadInSandbox } }) {
                    NoirMenuSeparator()
                    Text("Greyed-out Audio Units can't run inside Sonique's sandbox.")
                }
            }
        } label: {
            Text("Add Effect")
        }
        .menuStyle(.button)
        .buttonStyle(.noirCompact)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add an effect that stays adjustable on \(model.rackTargetName(target))")
    }
}
