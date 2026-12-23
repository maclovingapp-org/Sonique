import AppKit
import SoniqueDSP
import SwiftUI

/// A labelled slider with ⌥-drag fine control (10× finer), log mapping and steps. Arrow keys and
/// VoiceOver step it along the same mapping.
struct FineSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let logarithmic: Bool
    let step: Double?
    @State private var dragStart: (value: Double, x: CGFloat)?
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, logarithmic: Bool, step: Double?) {
        self.label = label
        _value = value
        self.range = range
        self.logarithmic = logarithmic
        self.step = step
    }

    private var isLog: Bool { logarithmic && range.lowerBound > 0 }

    func fraction(_ v: Double) -> Double {
        if isLog { return (log(v) - log(range.lowerBound)) / (log(range.upperBound) - log(range.lowerBound)) }
        return (v - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-12)
    }

    func value(_ f: Double) -> Double {
        let c = min(max(f, 0), 1)
        var v = isLog ? exp(log(range.lowerBound) + c * (log(range.upperBound) - log(range.lowerBound)))
            : range.lowerBound + c * (range.upperBound - range.lowerBound)
        if let step, step > 0 { v = (v / step).rounded() * step }
        return min(max(v, range.lowerBound), range.upperBound)
    }

    /// One keyboard or VoiceOver step: the parameter's step, or 1/50 of the travel on its own scale.
    private func nudge(_ dir: Double) {
        if let step, step > 0 {
            value = min(max(value + dir * step, range.lowerBound), range.upperBound)
        } else {
            value = value(fraction(value) + dir / 50)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let thumb: CGFloat = 16
            let f = CGFloat(min(max(fraction(value), 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(Noir.sliderTrack).overlay(Capsule().strokeBorder(Noir.theme.increaseContrast ? Noir.hairline : .clear, lineWidth: 1)).frame(height: 5)
                Capsule().fill(Noir.ok).frame(width: max(f * (w - thumb) + thumb / 2, 5), height: 5)
                NoirThumb().frame(width: thumb, height: thumb).offset(x: f * (w - thumb))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let fine = NSEvent.modifierFlags.contains(.option)
                if dragStart == nil { dragStart = (fine ? value : self.value(Double(g.startLocation.x / w)), g.startLocation.x) }
                guard let s = dragStart else { return }
                let dx = Double(g.location.x - s.x) / Double(w) * (fine ? 0.1 : 1)
                value = self.value(fraction(s.value) + dx)
            }.onEnded { _ in dragStart = nil })
        }
        .frame(height: 24)
        .noirFocusRing(Capsule(), isFocused: focused)
        .opacity(isEnabled ? 1 : 0.45)
        .focusable(isEnabled)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { nudge(-1); return .handled }
        .onKeyPress(.downArrow) { nudge(-1); return .handled }
        .onKeyPress(.rightArrow) { nudge(1); return .handled }
        .onKeyPress(.upArrow) { nudge(1); return .handled }
        .accessibilityElement()
        .accessibilityLabel(Text(label))
        .accessibilityValue(String(format: "%g", value))
        .accessibilityAdjustableAction { dir in nudge(dir == .increment ? 1 : -1) }
    }
}

/// Builds the right control for a parameter spec, as a row inside a `NoirSection`.
struct ParameterControl: View {
    let spec: ParamSpec
    @Binding var parameters: EffectParameters

    private var number: Binding<Double> {
        Binding(get: { parameters.number(spec.id, spec.defaultValue.number ?? 0) }, set: { parameters.set(spec.id, spec.clamp($0)) })
    }

    var body: some View {
        Group {
            switch spec.kind {
            case let .number(lo, hi, _, unit, scale, step):
                row {
                    FineSlider(spec.name, value: number, range: lo...hi, logarithmic: scale == .logarithmic, step: step)
                        .frame(minWidth: 120)
                    NumberEntry(label: spec.name, value: number, unit: unit.symbol, fractionDigits: (hi - lo) > 100 ? 0 : 2)
                }
            case let .integer(lo, hi, _, unit):
                row {
                    Spacer(minLength: 0)
                    NoirNumberField(LocalizedStringKey(spec.name), value: Binding(get: { Int(number.wrappedValue) }, set: { number.wrappedValue = Double($0) }),
                                    in: lo...hi, unit: unit.symbol.isEmpty ? nil : unit.symbol, fieldWidth: 56)
                }
            case let .choice(options, _):
                row {
                    Spacer(minLength: 0)
                    let sel = Binding(get: { Int(number.wrappedValue) }, set: { number.wrappedValue = Double($0) })
                    if options.count <= 3 {
                        NoirSegmented(LocalizedStringKey(spec.name), selection: sel) {
                            ForEach(Array(options.enumerated()), id: \.offset) { i, o in Text(o).tag(i) }
                        }
                    } else {
                        NoirPopup(LocalizedStringKey(spec.name), selection: sel, maxWidth: 220) {
                            ForEach(Array(options.enumerated()), id: \.offset) { i, o in Text(o).tag(i) }
                        }
                    }
                }
            case .toggle:
                Toggle(spec.name, isOn: Binding(get: { number.wrappedValue >= 0.5 }, set: { number.wrappedValue = $0 ? 1 : 0 }))
            case .text:
                row {
                    TextField(spec.name, text: Binding(get: { parameters.text(spec.id) }, set: { parameters.set(spec.id, $0) }))
                }
            case .curve:
                VStack(alignment: .leading, spacing: 6) {
                    Text(spec.name).font(.body).foregroundStyle(Noir.ink)
                    CurveEditor(label: spec.name, points: Binding(get: { parameters.curve(spec.id) }, set: { parameters.set(spec.id, $0) }))
                        .frame(height: 180)
                    Text("Click to add a point, drag to move it, double-click to remove it. Tab to the curve, then use the arrow keys and Delete.")
                        .font(Noir.detailFont).foregroundStyle(Noir.ink2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            }
        }
        .help(spec.help)
    }

    /// The label at the left in a fixed column (toggles use the same left edge), the control at the right.
    private func row<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) {
            Text(spec.name).font(.body).foregroundStyle(Noir.ink).frame(width: 140, alignment: .leading).lineLimit(2)
            content()
        }
    }
}

/// Numeric entry with its unit (a capsule field).
struct NumberEntry: View {
    let label: String
    @Binding var value: Double
    let unit: String
    let fractionDigits: Int

    var body: some View {
        HStack(spacing: 4) {
            TextField(label, value: $value, format: .number.precision(.fractionLength(0...fractionDigits)))
                .font(Noir.label(12).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .frame(width: 76)
            Text(unit).noirCaption().frame(width: 34, alignment: .leading)
        }
    }
}

/// A drawable EQ curve: log frequency across (20 Hz to 20 kHz), dB up (±30). Click to add a point,
/// drag to move it, double-click to remove it. With keyboard focus, Tab selects points in turn, the
/// arrow keys move the selected one and Delete removes it.
struct CurveEditor: View {
    let label: String
    @Binding var points: [CurvePoint]
    @State private var dragging: Int?
    @State private var selected: Int?
    @FocusState private var focused: Bool
    private let hzRange = (20.0, 20_000.0)
    private let dbRange = (-30.0, 30.0)

    private func x(_ hz: Double, _ w: CGFloat) -> CGFloat { CGFloat((log10(hz) - log10(hzRange.0)) / (log10(hzRange.1) - log10(hzRange.0))) * w }
    private func hz(_ x: CGFloat, _ w: CGFloat) -> Double { pow(10, log10(hzRange.0) + Double(x / w) * (log10(hzRange.1) - log10(hzRange.0))) }
    private func y(_ db: Double, _ h: CGFloat) -> CGFloat { CGFloat(1 - (db - dbRange.0) / (dbRange.1 - dbRange.0)) * h }
    private func db(_ y: CGFloat, _ h: CGFloat) -> Double { dbRange.0 + Double(1 - y / h) * (dbRange.1 - dbRange.0) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let sorted = points.sorted { $0.x < $1.x }
            Canvas { ctx, _ in
                for f in [100.0, 1000, 10000] { ctx.fill(Path(CGRect(x: x(f, w), y: 0, width: 1, height: h)), with: .color(Noir.line)) }
                ctx.fill(Path(CGRect(x: 0, y: y(0, h), width: w, height: 1)), with: .color(Noir.hairline))
                guard let first = sorted.first else { return }
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y(first.y, h)))
                for pt in sorted { p.addLine(to: CGPoint(x: x(pt.x, w), y: y(pt.y, h))) }
                p.addLine(to: CGPoint(x: w, y: y(sorted.last?.y ?? 0, h)))
                ctx.stroke(p, with: .color(Noir.ink), lineWidth: 2)
                for (i, pt) in points.enumerated() {
                    let r = CGRect(x: x(pt.x, w) - 6, y: y(pt.y, h) - 6, width: 12, height: 12)
                    ctx.fill(Path(ellipseIn: r), with: .color(i == selected ? Noir.ink : Noir.card))
                    ctx.stroke(Path(ellipseIn: r), with: .color(Noir.ink), lineWidth: 1.5)
                }
            }
            .background(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous).fill(Color.black))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if dragging == nil {
                    if let i = points.firstIndex(where: { hypot(x($0.x, w) - g.startLocation.x, y($0.y, h) - g.startLocation.y) < 12 }) {
                        dragging = i
                    } else {
                        points.append(CurvePoint(x: hz(g.startLocation.x, w), y: db(g.startLocation.y, h)))
                        dragging = points.count - 1
                    }
                    selected = dragging
                }
                if let i = dragging, points.indices.contains(i) {
                    points[i] = CurvePoint(x: min(max(hz(g.location.x, w), hzRange.0), hzRange.1), y: min(max(db(g.location.y, h), dbRange.0), dbRange.1))
                }
            }.onEnded { _ in dragging = nil })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { e in
                points.removeAll { hypot(x($0.x, w) - e.location.x, y($0.y, h) - e.location.y) < 12 }
                selected = nil
            })
        }
        .noirFocusRing(RoundedRectangle(cornerRadius: Noir.radiusCard, style: .continuous), isFocused: focused)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        // [ and ] choose a point; Tab moves on to the next control (S-35).
        .onKeyPress(characters: CharacterSet(charactersIn: "[]")) { press in
            guard !points.isEmpty else { return .ignored }
            let step = press.characters == "]" ? 1 : -1
            selected = (((selected ?? (step > 0 ? -1 : points.count)) + step) % points.count + points.count) % points.count
            return .handled
        }
        .onKeyPress(.upArrow) { move(dHz: 1, dDB: 1, vertical: true) }
        .onKeyPress(.downArrow) { move(dHz: 1, dDB: -1, vertical: true) }
        .onKeyPress(.rightArrow) { move(dHz: 1.06, dDB: 0, vertical: false) }
        .onKeyPress(.leftArrow) { move(dHz: 1 / 1.06, dDB: 0, vertical: false) }
        .onKeyPress(.delete) {
            guard let i = selected, points.indices.contains(i) else { return .ignored }
            points.remove(at: i)
            selected = nil
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(points.count) points"))
    }

    private func move(dHz: Double, dDB: Double, vertical: Bool) -> KeyPress.Result {
        guard let i = selected, points.indices.contains(i) else { return .ignored }
        let p = points[i]
        points[i] = CurvePoint(x: vertical ? p.x : min(max(p.x * dHz, hzRange.0), hzRange.1), y: min(max(p.y + dDB, dbRange.0), dbRange.1))
        return .handled
    }
}
