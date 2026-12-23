import AppKit
import SoniqueCore
import SoniquePlugins
import SwiftUI

/// Hosts an Audio Unit's own view, or a generic parameter editor when it has none.
struct AudioUnitEditorSheet: View {
    @Bindable var model: DocumentModel
    let instanceID: UUID
    @State private var controller: NSViewController?
    @State private var parameters: AudioUnitParameterModel?
    @State private var loading = true
    @State private var attempt = 0
    @Environment(\.dismiss) private var dismiss

    private var instance: EffectInstance? {
        guard let (target, id) = model.editingRackEffect, id == instanceID else { return nil }
        return model.rackEffects(target).first { $0.id == id }
    }

    var body: some View {
        NoirSheet(instance?.audioUnit?.name ?? "Audio Unit", systemImage: "puzzlepiece.extension",
                  caption: instance?.audioUnit?.manufacturerName, width: .large,
                  primaryTitle: "Done", cancelTitle: nil,
                  cancel: { saveState(); dismiss() }, primary: { saveState(); dismiss() }, secondary: { presetsMenu }) {
            if let controller {
                let size = AudioUnitViewProvider.preferredContentSize(of: controller)
                ScrollView([.horizontal, .vertical]) {
                    AUViewControllerHost(controller: controller)
                        .frame(width: max(size.width, 360), height: max(size.height, 200))
                }
                .frame(height: min(max(size.height, 200), 560))
                .noirTray(radius: Noir.radiusCard)
            } else if let parameters {
                GenericAUEditor(model: parameters)
            } else if loading {
                HStack(spacing: 10) { NoirProgressRing(fraction: nil); Text("Loading the plug-in").font(.body).foregroundStyle(Noir.ink2) }
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                // A way forward instead of a dead end (S-33).
                NoirEmptyState("This plug-in couldn't be opened. It may not run inside Sonique, or it may have stopped working.", systemImage: "exclamationmark.triangle") {
                    HStack(spacing: 8) {
                        Button("Try Again") { loading = true; attempt += 1 }.buttonStyle(.noir)
                        Button("Remove from Track") {
                            if let (target, id) = model.editingRackEffect { model.removeRackEffect(id, from: target) }
                            dismiss()
                        }
                        .buttonStyle(.noir)
                    }
                }
                .frame(height: 220)
            }
        }
        // The plug-in's own window changes are kept every second, not only when the sheet closes (S-33).
        .task(id: controller != nil) {
            guard controller != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { saveStateIfChanged() }
            }
        }
        .task(id: attempt) {
            controller = nil
            parameters = nil
            if AudioUnitInstancePool.shared.host(for: instanceID) == nil, let ref = instance?.audioUnit {
                _ = try? await AudioUnitInstancePool.shared.preload(instanceID: instanceID, reference: ref)
            }
            if let host = AudioUnitInstancePool.shared.host(for: instanceID) {
                switch await AudioUnitViewProvider.editor(for: host) {
                case let .custom(vc): controller = vc
                case .generic: parameters = AudioUnitParameterModel(host: host)
                }
            }
            loading = false
        }
    }

    @ViewBuilder private var presetsMenu: some View {
        if let host = AudioUnitInstancePool.shared.host(for: instanceID), !host.factoryPresets.isEmpty {
            Menu {
                ForEach(Array(host.factoryPresets.enumerated()), id: \.offset) { _, p in
                    Button(p.name) { _ = host.selectFactoryPreset(number: p.number); saveState() }
                }
            } label: { Label("Presets", systemImage: "square.stack").labelStyle(.titleAndIcon) }
                .menuStyle(.button).buttonStyle(.noirLarge).menuIndicator(.hidden).fixedSize()
        }
    }

    private func saveStateIfChanged() {
        guard let (target, id) = model.editingRackEffect, let host = AudioUnitInstancePool.shared.host(for: id),
              let current = model.rackEffects(target).first(where: { $0.id == id })?.audioUnit else { return }
        if host.makeReference() != current { saveState() }
    }

    /// Stores the plug-in's full state in the project (undoable).
    private func saveState() {
        guard let (target, id) = model.editingRackEffect, let host = AudioUnitInstancePool.shared.host(for: id) else { return }
        let ref = host.makeReference()
        model.mutateRack(target, name: "Adjust \(ref.name)", coalesce: true) { list in
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].audioUnit = ref }
        }
    }
}

struct AUViewControllerHost: NSViewControllerRepresentable {
    let controller: NSViewController
    func makeNSViewController(context: Context) -> NSViewController { controller }
    func updateNSViewController(_ nsViewController: NSViewController, context: Context) {}
}

/// Generic editor built from the AU parameter tree: a labelled slider for every writable parameter.
struct GenericAUEditor: View {
    @Bindable var model: AudioUnitParameterModel

    var body: some View {
        let writable = model.parameters.filter(\.isWritable)
        if writable.isEmpty {
            NoirEmptyState("This plug-in has no settings to show.", systemImage: "slider.horizontal.3").frame(height: 160)
        } else {
            NoirSection("Parameters") {
                ForEach(writable) { p in
                    HStack(spacing: 10) {
                        Text(p.name).font(.body).foregroundStyle(Noir.ink).frame(width: 160, alignment: .leading).lineLimit(1).help(p.name)
                        NoirSlider(LocalizedStringKey(p.name), value: Binding(get: { Double(model.value(p.address)) }, set: { model.setValue(AUValue($0), for: p.address) }),
                                   in: Double(p.minValue)...Double(max(p.maxValue, p.minValue + 1e-6)))
                        Text(model.displayString(p.address)).font(Noir.label(11)).foregroundStyle(Noir.ink2).frame(width: 84, alignment: .trailing)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Restore Defaults") { model.resetToDefaults() }.buttonStyle(.noirCompact)
            }
        }
    }
}

import AudioToolbox
