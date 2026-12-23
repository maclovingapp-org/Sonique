import SoniqueCore
import SoniqueDSP
import SwiftUI

// The expanded console's edit keys and the Effects picker.

/// The deck's Delete options, as registry nodes: the same names and rules as the menu bar.
@MainActor
enum DeckMenus {
    static var deleteOptions: [MenuNode] {
        MainMenuBuilder.ids(["edit.silence", "edit.splitDelete", "edit.rippleDelete", "-", "tracks.syncLock"])
    }
}

/// An edit key of the console: a flat rounded key with hover and pressed states.
struct DeckPillStyle: ButtonStyle {
    var isOn = false
    func makeBody(configuration: Configuration) -> some View {
        DeckPillBody(configuration: configuration, isOn: isOn)
    }
}

private struct DeckPillBody: View {
    let configuration: ButtonStyleConfiguration
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hover = false

    var body: some View {
        let fill = isOn ? Noir.keyOn : (configuration.isPressed ? Noir.keyPressed : (hover ? Noir.keyHover : Noir.key))
        configuration.label
            .foregroundStyle(isOn ? Noir.keyOnInk : Noir.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Noir.keyShape.fill(fill))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Noir.keyShape)
            .noirFocusRing(Noir.keyShape, isFocused: isFocused)
            .onHover { hover = $0 && isEnabled }
            .animation(Motion.press, value: configuration.isPressed)
    }
}

// MARK: - Effect picker

/// The Effects key's popover: a search field, Recent, Favourites, then every category. Choosing an effect
/// opens its sheet; the footer shows the effects rack.
struct EffectPicker: View {
    @Bindable var model: DocumentModel
    let dismiss: () -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var effects: [EffectDescriptor] {
        EffectRegistry.descriptors(kind: .effect).filter { !model.settings.prefs.effects.disabledEffects.contains($0.id) }
    }

    static func summary(for d: EffectDescriptor) -> String { d.plainSummary }

    var sections: [(title: String, items: [EffectDescriptor])] {
        let all = effects
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            let hits = all.filter { $0.name.lowercased().contains(q) || $0.category.rawValue.lowercased().contains(q) || $0.summary.lowercased().contains(q) || Self.summary(for: $0).lowercased().contains(q) }
            return [("Results", hits)]
        }
        let commonIDs = ["sonique.noiseSuppression", "sonique.normalize", "sonique.loudnessNormalization", "sonique.compressor", "sonique.fadeIn", "sonique.fadeOut", "sonique.noiseReduction"]
        var out: [(String, [EffectDescriptor])] = [("Common edits", commonIDs.compactMap { id in all.first { $0.id == id } })]
        let recent = model.settings.prefs.recentEffects.compactMap { id in all.first { $0.id == id } }
        if !recent.isEmpty { out.append(("Recent", recent)) }
        let favs = all.filter { model.settings.prefs.effects.favoriteEffects.contains($0.id) }
        if !favs.isEmpty { out.append(("Favorites", favs)) }
        for c in EffectCategory.allCases {
            let items = all.filter { $0.category == c }
            if !items.isEmpty { out.append((c.rawValue, items)) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Effects").font(Noir.sheetTitleFont).foregroundStyle(Noir.ink)
                Text(model.effectTargetDescription).font(Noir.detailFont).foregroundStyle(Noir.ink2)
                Text("Choose an effect, listen to a preview, then apply.").font(Noir.detailFont).foregroundStyle(Noir.ink2)
            }.padding(12)
            NoirSearchField("Search effects", text: $query)
                .focused($searchFocused)
                .padding(12)
            Rectangle().fill(Noir.line).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: []) {
                    let secs = sections
                    if secs.allSatisfy(\.items.isEmpty) {
                        Text("No effect matches “\(query)”.").font(.body).foregroundStyle(Noir.ink2).padding(16)
                    }
                    ForEach(secs, id: \.title) { sec in
                        if !sec.items.isEmpty {
                            Text(sec.title).noirCaption().padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
                            ForEach(sec.items, id: \.id) { d in
                                // Fade In and Fade Out show the registry's state: dimmed with the reason without a range.
                                let p = d.isInstant ? CommandPresentation(CommandID("fx.\(d.id)"), document: model) : nil
                                EffectPickerRow(descriptor: d, isFavourite: model.settings.prefs.effects.favoriteEffects.contains(d.id),
                                                unavailableReason: p.flatMap { $0.isEnabled ? nil : $0.reason }) {
                                    dismiss()
                                    model.openEffect(id: d.id)
                                } toggleFavourite: {
                                    if model.settings.prefs.effects.favoriteEffects.contains(d.id) {
                                        model.settings.prefs.effects.favoriteEffects.remove(d.id)
                                    } else {
                                        model.settings.prefs.effects.favoriteEffects.insert(d.id)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
            .frame(height: 340)
            Rectangle().fill(Noir.line).frame(height: 1)
            HStack {
                Text("Track effects stay adjustable.").font(Noir.detailFont).foregroundStyle(Noir.ink2)
                Spacer()
                Button("Track Effects") {
                    dismiss()
                    model.panels.show(.effectsRack)
                }
                .buttonStyle(.noir)
            }
            .padding(12)
        }
        .frame(width: 380)
        .background(Noir.sheet)
        .noirScreen()
        .onAppear { searchFocused = true }
    }
}

private struct EffectPickerRow: View {
    let descriptor: EffectDescriptor
    let isFavourite: Bool
    var unavailableReason: String?
    let open: () -> Void
    let toggleFavourite: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(descriptor.name).font(.body).foregroundStyle(Noir.ink)
                    if !descriptor.summary.isEmpty {
                        Text(descriptor.plainSummary).font(Noir.detailFont).foregroundStyle(Noir.ink2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(unavailableReason != nil)
            .opacity(unavailableReason == nil ? 1 : 0.45)
            .help(unavailableReason ?? "")
            Button(action: toggleFavourite) {
                Image(systemName: isFavourite ? "star.fill" : "star").font(.system(size: 11))
                    .foregroundStyle(isFavourite ? Noir.ink : Noir.ink2)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hover || isFavourite ? 1 : 0)
            .help(isFavourite ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityLabel(isFavourite ? "Remove from Favorites" : "Add to Favorites")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(hover ? Noir.keyHover : Color.clear))
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: isFavourite ? "Remove from Favorites" : "Add to Favorites", toggleFavourite)
    }
}
