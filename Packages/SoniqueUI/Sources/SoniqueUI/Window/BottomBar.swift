import SoniqueCore
import SwiftUI

/// The bottom bar (44 pt). Left: Add Audio and the Inspector. Middle: Track Effects and the Mixer, light grey
/// while their panel is in front. Right: the output meter, the master volume and the key that opens the larger
/// console.
struct BottomBar: View {
    @Bindable var model: DocumentModel
    var compact = false
    let expand: () -> Void

    var body: some View {
        TitleBarLayout {
            HStack(spacing: 6) {
                CommandKey(id: "file.importAudio", model: model) { p in
                    Label(p.title.replacingOccurrences(of: "…", with: ""), systemImage: "plus")
                }
                .buttonStyle(.noir)
                .accessibilityIdentifier("workflow.import")
                panelKey(.inspector, icon: "switch.2")
            }
            HStack(spacing: 6) {
                panelKey(.effectsRack, icon: "dial.medium")
                panelKey(.mixer, icon: "slider.vertical.3")
            }
            HStack(spacing: 10) {
                OutputControl(model: model, compact: compact)
                Button(action: expand) { Image(systemName: "chevron.up").font(.system(size: 12, weight: .semibold)) }
                    .buttonStyle(NoirIconKeyStyle(isPlain: true))
                    .help("Show the large console")
                    .accessibilityLabel("Expand transport")
                    .accessibilityIdentifier("bottom.expand")
            }
        }
        .padding(.horizontal, ConsoleMetrics.gutter)
        .frame(height: ConsoleMetrics.bottomBarHeight)
        .background(Noir.body)
        .environment(\.noirSurface, .body)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Panels and output")
    }

    /// A three-state panel key: lit only when its panel is in front (P-04). Its name is in the tooltip and on
    /// the status line.
    private func panelKey(_ p: PanelKind, icon: String) -> some View {
        let id = CommandID("view.panel.\(p.rawValue)")
        let front = model.panels.isInFront(p)
        return CommandKey(id: id, model: model) { _ in Image(systemName: icon).font(.system(size: 16, weight: .regular)) }
            .buttonStyle(BottomKeyStyle(isOn: front))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(CommandRegistry.title(id))
            .accessibilityAction { AppController.shared.run(id, document: model) }
            .accessibilityValue(front ? "Shown" : "Hidden")
            .accessibilityIdentifier("workflow.\(p.rawValue)")
    }
}

/// A wide icon key of the bottom bar: clear, or light grey with a black icon while its panel is in front.
private struct BottomKeyStyle: ButtonStyle {
    let isOn: Bool
    @State private var hover = false
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .foregroundStyle(isOn ? Noir.keyOnInk : Noir.ink)
            .frame(width: 42, height: 30)
            .background(Noir.keyShape.fill(isOn ? (pressed ? Noir.keyOnPressed : Noir.keyOn) : (pressed ? Noir.keyPressed : (hover ? Noir.roundKeyHover : .clear))))
            .contentShape(Noir.keyShape)
            .noirFocusRing(Noir.keyShape, isFocused: isFocused)
            .onHover { hover = $0 }
            .animation(Motion.press, value: pressed)
    }
}

/// The output level inside the master volume's track, like a track's volume control, with the level in dB.
private struct OutputControl: View {
    @Bindable var model: DocumentModel
    let compact: Bool

    private var gain: Binding<Double> {
        Binding(get: { model.project.masterGainDB }, set: { v in
            model.edit("Master Volume", coalesce: true) { p, _ in p.masterGainDB = (v * 2).rounded() / 2 }
        })
    }

    var body: some View {
        HStack(spacing: 8) {
            PeakReadout(model: model)
            VolumeSlider(value: gain, range: -24...12, label: "Master", isActive: model.meterSource?.isActive ?? false,
                         read: { [weak model] in model?.meterSource?.playbackLevels ?? .silent })
                .frame(width: compact ? 110 : 150, height: 24)
                .help("Master volume: \(TransportZone.db(model.project.masterGainDB)). Double-click resets to 0 dB.")
                .consoleHint("Master volume · \(TransportZone.db(model.project.masterGainDB))", model.hints)
                .accessibilityIdentifier("deck.master")
        }
    }
}

/// The output's peak in dB. Turns red and reads "Clip" when the output clipped; click to clear it.
private struct PeakReadout: View {
    @Bindable var model: DocumentModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !(model.meterSource?.isActive ?? false))) { _ in
            let lv = model.meterSource?.playbackLevels ?? .silent
            let peak = 20 * log10(max(Double(lv.peak.max() ?? 0), 0.000001))
            let silent = peak < -60
            Button { model.meterSource?.resetClip(track: nil) } label: {
                Text(lv.clipped ? "Clip" : (silent ? "−∞" : String(format: "%.1f", peak).replacingOccurrences(of: "-", with: "−")))
                    .font(Noir.label(11))
                    .foregroundStyle(lv.clipped ? Color.white : (silent ? Noir.ink2 : Noir.ok))
                    .frame(width: 44, height: 20)
                    .background(RoundedRectangle(cornerRadius: Noir.radiusTag, style: .continuous).fill(lv.clipped ? Noir.record : Noir.field))
            }
            .buttonStyle(.plain)
            .help("Output level in dB. Click to clear the clip light.")
            .accessibilityLabel("Output level")
            .accessibilityValue(lv.clipped ? "Clipping" : (silent ? "Silent" : String(format: "%.1f decibels", peak)))
        }
    }
}
