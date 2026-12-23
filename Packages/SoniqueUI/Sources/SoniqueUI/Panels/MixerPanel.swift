import SoniqueCore
import SwiftUI

/// The mixer: one flat 96 pt strip per audio track in a horizontal scroll, the master pinned at the right.
/// Strips never scroll vertically (P-01): when the dock is tall enough a strip has a vertical fader with a
/// dB scale; when it is short the compact strip has a horizontal fader. `StripLayout` picks one from the
/// height the dock gives, and `LayoutFitTests` checks both at every supported window size.
struct MixerPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let tracks = model.project.audioTracks
        GeometryReader { geo in
            let layout = StripLayout(contentHeight: geo.size.height)
            let h = max(geo.size.height, layout.minHeight)
            HStack(spacing: 0) {
                if tracks.isEmpty {
                    NoirEmptyState("Add an audio track to mix it here.", systemImage: "slider.vertical.3") {
                        Button("Add Track") { model.addTrack(.audio, channels: 1) }.buttonStyle(.noir)
                    }
                } else {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(tracks) { t in ChannelStrip(model: model, track: t, layout: layout).frame(height: h) }
                        }
                    }
                    .scrollIndicators(.automatic)
                }
                Rectangle().fill(Noir.seam).frame(width: 2)
                MasterStrip(model: model, layout: layout)
                    .frame(height: h)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Full strip (vertical fader) or compact strip (horizontal fader), chosen from the dock's height.
enum StripLayout: Equatable {
    case full, compact

    static let width: CGFloat = 96
    static let minFader: CGFloat = 72
    static let gap: CGFloat = 5
    static let plate: CGFloat = 22
    /// Pan 26, values 18, fader 72, keys 24, name plate 22, four 5 pt gaps and 8 pt above.
    static let fullMinHeight: CGFloat = 26 + 18 + minFader + 24 + plate + 4 * gap + 8
    /// Fader 22, value and pan 20, keys 24, name plate 22, three 4 pt gaps and 6 pt above.
    static let compactHeight: CGFloat = 22 + 20 + 24 + plate + 3 * 4 + 6

    init(contentHeight h: CGFloat) {
        self = h >= Self.fullMinHeight ? .full : .compact
    }

    /// The height a strip needs.
    var minHeight: CGFloat { self == .full ? Self.fullMinHeight : Self.compactHeight }
    /// The height the board needs.
    var boardHeight: CGFloat { minHeight }

    static func db(_ v: Double) -> String {
        abs(v) < 0.05 ? "0 dB" : String(format: "%+.1f dB", v).replacingOccurrences(of: "-", with: "−")
    }
}

struct ChannelStrip: View {
    @Bindable var model: DocumentModel
    let track: Track
    var layout: StripLayout = .full

    private var selected: Bool { model.selectedTrackIDs.contains(track.id) }
    private var volume: Binding<Double> {
        Binding(get: { track.gainDB }, set: { v in
            model.updateTrack(track.id, name: "Change Volume", coalesce: true) { $0.gainDB = (v * 2).rounded() / 2 }
        })
    }
    private var pan: Binding<Double> {
        Binding(get: { track.pan }, set: { v in
            model.updateTrack(track.id, name: "Change Pan", coalesce: true) { $0.pan = abs(v) < 0.04 ? 0 : v }
        })
    }

    private var source: (any MeterSource)? { model.meterSource }
    private var number: Int { (model.project.trackIndex(id: track.id) ?? 0) + 1 }

    var body: some View {
        StripFrame(selected: selected) {
            if layout == .full { full } else { compact }
        } plate: {
            NamePlate(name: track.name, number: number, symbol: TrackIcon.symbol(name: track.name, kind: track.kind), color: SoniquePalette.color(track.color))
        }
        .onTapGesture { model.selectTrackOnly(track.id, extend: NSEvent.modifierFlags.contains(.command)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(track.name) channel"))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityAction(named: "Select Track") { model.selectTrackOnly(track.id, extend: false) }
    }

    private var full: some View {
        VStack(spacing: StripLayout.gap) {
            PanRow(label: track.name, value: pan).frame(height: 26)
            ValueBoxes(gain: track.gainDB, isActive: source?.isActive ?? false) { [weak model, track] in model?.meterSource?.levels(track: track.id) ?? .silent }
            HStack(alignment: .bottom, spacing: 5) {
                FaderWithScale(value: volume, label: "Volume of \(track.name)")
                LevelMeterView(isActive: source?.isActive ?? false, vertical: true, style: model.settings.prefs.interface.meterStyle,
                               label: "\(track.name) level",
                               read: { [weak model, track] in model?.meterSource?.levels(track: track.id) ?? .silent },
                               onResetClip: { [weak model, track] in model?.meterSource?.resetClip(track: track.id) })
                    .frame(width: track.channelCount > 1 ? 9 : 5)
            }
            .frame(minHeight: StripLayout.minFader, maxHeight: .infinity)
            keys
        }
    }

    private var compact: some View {
        VStack(spacing: 4) {
            VolumeSlider(value: volume, label: "Volume of \(track.name)", isActive: source?.isActive ?? false, jumpsToClick: true) { [weak model, track] in
                model?.meterSource?.levels(track: track.id) ?? .silent
            }
            .frame(height: 22)
            .help("Drag, use the arrow keys, or double-click for 0 dB")
            HStack(spacing: 2) {
                Text(StripLayout.db(track.gainDB)).font(Noir.label(10)).foregroundStyle(Noir.ink2).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                PanRow(label: track.name, value: pan, compact: true)
            }
            .frame(height: 20)
            keys
        }
    }

    private var keys: some View {
        HStack(spacing: 2) {
            NoirTrackKey(.mute, label: "Mute \(track.name)", isOn: Binding(get: { track.isMuted }, set: { v in model.setTrackFlag(track.id) { $0.isMuted = v } }), width: 25)
            NoirTrackKey(.solo, label: "Solo \(track.name)", isOn: Binding(get: { track.isSoloed }, set: { _ in model.toggleSolo(track.id) }), width: 25)
            FXBadge(model: model, target: .track(track.id), expands: true)
        }
        .frame(height: 24)
    }
}

/// The shared look of a strip: flat, edge to edge, a hairline at its right and the name plate along the bottom.
private struct StripFrame<Content: View, Plate: View>: View {
    var selected = false
    @ViewBuilder let content: Content
    @ViewBuilder let plate: Plate

    var body: some View {
        VStack(spacing: StripLayout.gap) {
            content.padding(.horizontal, 7)
            plate.frame(height: StripLayout.plate)
        }
        .padding(.top, 8)
        .frame(width: StripLayout.width)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .background(selected ? Noir.cardSelected : Noir.tray)
        .overlay(alignment: .trailing) { Rectangle().fill(Noir.line).frame(width: 1) }
        .overlay { if selected && Noir.theme.increaseContrast { Rectangle().strokeBorder(Noir.ink, lineWidth: 1.5) } }
        .contentShape(Rectangle())
    }
}

/// The coloured plate at the foot of a strip: the track's number, icon and name.
private struct NamePlate: View {
    let name: String
    let number: Int?
    let symbol: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if let number { Text("\(number)").font(Noir.label(10, .regular)).opacity(0.8) }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 0.5, y: 0.5)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color)
        .help(name)
    }
}

/// The fader's level in white and the highest peak in green, side by side.
private struct ValueBoxes: View {
    let gain: Double
    let isActive: Bool
    let read: @MainActor () -> MeterLevels

    static func number(_ db: Double) -> String {
        db <= -60 ? "−∞" : String(format: "%.1f", abs(db) < 0.05 ? 0 : db).replacingOccurrences(of: "-", with: "−")
    }

    var body: some View {
        HStack(spacing: 3) {
            box(Self.number(gain), Noir.ink).help("Volume in dB")
            TimelineView(.animation(minimumInterval: 0.1, paused: !isActive)) { _ in
                let lv = read()
                let peak = lv.hold.max() ?? lv.peak.max() ?? 0
                box(Self.number(20 * log10(max(Double(peak), 1e-6))), lv.clipped ? Noir.record : Noir.meterLit)
            }
            .help("Highest level in dB")
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }

    private func box(_ text: String, _ color: Color) -> some View {
        Text(text).font(Noir.label(10.5).monospacedDigit()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Noir.tagShape.fill(Noir.key))
    }
}

/// "Pan" with a knob and its value ("Center", "30 L").
struct PanRow: View {
    let label: String
    @Binding var value: Double
    var compact = false

    private var knob: NoirKnob {
        var k = NoirKnob("Pan", showsLabel: false, value: $value, in: -1...1, diameter: compact ? 18 : 24, defaultValue: 0,
                         format: { TrackHeaderView.pan($0) })
        k.showsValue = false
        return k
    }

    var body: some View {
        HStack(spacing: 4) {
            knob.accessibilityLabel("Pan of \(label)")
            if compact {
                Text(value == 0 ? "C" : TrackHeaderView.pan(value))
                    .font(Noir.label(10)).foregroundStyle(Noir.ink2).lineLimit(1).fixedSize()
            } else {
                // "Pan" over its value, beside the knob, so both fit the 96 pt strip.
                VStack(alignment: .leading, spacing: 0) {
                    Text("Pan").font(Noir.label(10)).foregroundStyle(Noir.ink2)
                    Text(TrackHeaderView.pan(value)).font(Noir.label(10)).foregroundStyle(Noir.ink).lineLimit(1).fixedSize()
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct MasterStrip: View {
    @Bindable var model: DocumentModel
    var layout: StripLayout = .full

    private var volume: Binding<Double> {
        Binding(get: { model.project.masterGainDB }, set: { v in
            model.edit("Master Volume", coalesce: true) { p, _ in p.masterGainDB = (v * 2).rounded() / 2 }
        })
    }

    private var isActive: Bool { model.meterSource?.isActive ?? false }

    var body: some View {
        StripFrame {
            if layout == .full {
                VStack(spacing: StripLayout.gap) {
                    Color.clear.frame(height: 26)
                    ValueBoxes(gain: model.project.masterGainDB, isActive: isActive) { [weak model] in model?.meterSource?.playbackLevels ?? .silent }
                    HStack(alignment: .bottom, spacing: 5) {
                        FaderWithScale(value: volume, label: "Master volume")
                        LevelMeterView(isActive: isActive, vertical: true, style: model.settings.prefs.interface.meterStyle, label: "Output level",
                                       read: { [weak model] in model?.meterSource?.playbackLevels ?? .silent },
                                       onResetClip: { [weak model] in model?.meterSource?.resetClip(track: nil) })
                            .frame(width: 9)
                    }
                    .frame(minHeight: StripLayout.minFader, maxHeight: .infinity)
                    FXBadge(model: model, target: .master, expands: true).frame(height: 24)
                }
            } else {
                VStack(spacing: 4) {
                    VolumeSlider(value: volume, label: "Master volume", isActive: isActive, jumpsToClick: true) { [weak model] in model?.meterSource?.playbackLevels ?? .silent }
                        .frame(height: 22)
                        .help("Drag, use the arrow keys, or double-click for 0 dB")
                    Text(StripLayout.db(model.project.masterGainDB)).font(Noir.label(10)).foregroundStyle(Noir.ink2).frame(height: 20)
                    FXBadge(model: model, target: .master, expands: true).frame(height: 24)
                }
            }
        } plate: {
            NamePlate(name: "Master", number: nil, symbol: "slider.vertical.3", color: Noir.keyPressed)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Master channel")
    }
}

/// A vertical fader with a dB scale beside it.
struct FaderWithScale: View {
    @Binding var value: Double
    let label: String

    var body: some View {
        HStack(alignment: .top, spacing: 3) {
            VerticalFader(value: $value)
                .frame(width: 28)
                .accessibilityLabel(label)
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ForEach([12.0, 0, -12, -24, -48], id: \.self) { db in
                        HStack(spacing: 2) {
                            Rectangle().fill(Noir.ink3).frame(width: 4, height: 1)
                            Text(db == 0 ? "0" : String(format: "%.0f", abs(db)))
                                .font(Noir.label(9.5, .regular)).foregroundStyle(Noir.ink2).fixedSize()
                            Spacer(minLength: 0)
                        }
                        .position(x: geo.size.width / 2, y: max(min(VerticalFader.center(of: db, in: geo.size.height), geo.size.height - 5), 5))
                    }
                }
            }
            .frame(width: 22)
            .accessibilityHidden(true)
        }
    }
}

/// A vertical fader for dB gain (−60…+12): drag (⌥ for fine), click the track to jump, arrow keys, double-click
/// resets to 0 dB.
struct VerticalFader: View {
    @Binding var value: Double
    static let range: ClosedRange<Double> = -60...12
    @State private var dragStart: Double?
    @FocusState private var focused: Bool

    static func fraction(_ db: Double) -> Double { pow((db - range.lowerBound) / (range.upperBound - range.lowerBound), 1.6) }
    static func db(_ f: Double) -> Double { range.lowerBound + pow(min(max(f, 0), 1), 1 / 1.6) * (range.upperBound - range.lowerBound) }
    /// The cap's height in a fader `h` tall; it always stays inside.
    static func cap(in h: CGFloat) -> CGFloat { min(max(h * 0.24, 20), 38) }
    /// The centre of the cap at `db`.
    static func center(of db: Double, in h: CGFloat) -> CGFloat { cap(in: h) / 2 + (h - cap(in: h)) * (1 - fraction(db)) }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height, cap = Self.cap(in: h), travel = max(h - cap, 1)
            let y = Self.center(of: value, in: h)
            ZStack(alignment: .top) {
                Capsule().fill(Noir.lane).frame(width: 6)
                    .overlay { if Noir.theme.increaseContrast { Capsule().strokeBorder(Noir.hairline, lineWidth: 1).frame(width: 6) } }
                RoundedRectangle(cornerRadius: Noir.radiusTag, style: .continuous)
                    .fill(LinearGradient(colors: [Noir.faderCapTop, Noir.faderCapBottom], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().fill(Color.white).frame(height: 1.5))
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                    .frame(width: 26, height: cap)
                    .offset(y: y - cap / 2)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .noirFocusRing(Noir.keyShape, isFocused: focused)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if dragStart == nil {
                    // A press on the cap moves it from where it is; a press on the track brings it there.
                    let onCap = abs(g.startLocation.y - y) <= cap / 2
                    dragStart = onCap ? Self.fraction(value) : 1 - Double((g.startLocation.y - cap / 2) / travel)
                }
                let fine = NSEvent.modifierFlags.contains(.option) ? 0.2 : 1
                value = Self.db((dragStart ?? 0) - Double(g.translation.height / travel) * fine)
            }.onEnded { _ in dragStart = nil })
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = 0 })
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { nudge(0.5); return .handled }
        .onKeyPress(.downArrow) { nudge(-0.5); return .handled }
        .help("Drag, use the arrow keys, or double-click for 0 dB")
        .accessibilityElement()
        .accessibilityValue(String(format: "%.1f decibels", value))
        .accessibilityAdjustableAction { dir in nudge(dir == .increment ? 1 : -1) }
    }

    private func nudge(_ d: Double) { value = min(max(value + d, Self.range.lowerBound), Self.range.upperBound) }
}
