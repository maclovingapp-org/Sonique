import SoniqueCore
import SwiftUI

/// The console (UX rebuild §1.2): the overview strip and one deck row of three zones: the LCD, the six edit keys
/// over the status line, and the transport. Every part sits at its `ConsoleMetrics` frame. VoiceOver reads the
/// deck in order: LCD, edit keys, status, Play, Record, Loop, Master.
struct ConsoleView: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics

    var body: some View {
        ZStack(alignment: .topLeading) {
            OverviewStrip(model: model, m: m)
                .place(m.strip)
            ConsoleLCD(model: model, m: m)
                .place(m.lcd)
                .accessibilitySortPriority(4)
            EditKeys(model: model, m: m)
                .accessibilitySortPriority(3)
            StatusLine(model: model, m: m)
                .place(m.statusLine)
                .accessibilitySortPriority(2)
            TransportZone(model: model, m: m)
                .accessibilitySortPriority(1)
        }
        .frame(width: m.contentWidth, height: m.contentHeight, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .environment(\.noirSurface, .body)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recorder")
    }
}

// MARK: Zone 1: the LCD

/// One glass LCD, three lines: the state and the record target; the playhead time and the project length;
/// the selection in words (§1.2).
struct ConsoleLCD: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics
    @State private var typing = false
    @State private var typed = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let s = m.s
        NoirLCD(radius: Noir.radiusPanel * s, padding: EdgeInsets(top: 8 * s, leading: 12 * s, bottom: 8 * s, trailing: 12 * s)) {
            VStack(alignment: .leading, spacing: 2 * s) {
                stateLine
                TimelineView(.animation(minimumInterval: 1 / 20, paused: !model.isPlaying)) { _ in timeLine }
                selectionLine
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .contextMenu {
            Picker("Time Format", selection: Bindable(model.timeline).timeFormat) {
                ForEach(TimeFormat.allCases) { Text($0.rawValue).tag($0) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Display")
        .accessibilityIdentifier("deck.lcd")
    }

    // Line 1: state dot and word; the High load chip; the record target chip.
    private var stateLine: some View {
        let s = m.s
        let word = Self.stateWord(model)
        return HStack(spacing: 6 * s) {
            Circle().fill(word == "RECORDING" || word.hasPrefix("COUNT-IN") ? Noir.record : (word == "PLAYING" ? Noir.ok : Noir.lcdDim))
                .frame(width: 6 * s, height: 6 * s)
                .accessibilityHidden(true)
            Text(word.capitalized).font(Noir.label(m.font(13)))
                .accessibilityLabel(Text(word.capitalized))
                .accessibilityIdentifier("deck.state")
            if model.engineLoad.cpu > 0.8 {
                Text("High load").font(Noir.label(m.font(10), .semibold)).foregroundStyle(Noir.keyOnInk)
                    .padding(.horizontal, 5 * s).background(Noir.tagShape.fill(Noir.warn))
                    .help("Audio processing is near its limit. Help › Save a Diagnostics Report… has the numbers.")
            }
            Spacer(minLength: 4)
            RecordTargetChip(model: model, m: m)
        }
        .lineLimit(1)
    }

    // Line 2: the playhead time, large; the project length (or the time recorded) at the right, dim.
    private var timeLine: some View {
        let ctx = model.timeContext
        let tc = model.timeline.timeFormat.format(model.playheadTime, context: ctx)
        // The project length; while recording, the time recorded (§1.2).
        let right = model.isRecording ? "Rec " + model.recordingElapsedText : (m.lcd.width < 290 * m.s ? "" : "/ ") + OverviewStrip.clock(model.project.duration)
        return HStack(alignment: .firstTextBaseline, spacing: 6 * m.s) {
            if typing {
                TextField("Time", text: $typed)
                    .textFieldStyle(.plain)
                    .font(Noir.label(m.font(22)).monospacedDigit())
                    .focused($fieldFocused)
                    .onAppear { typed = tc; fieldFocused = true }
                    .onSubmit { commitTyped() }
                    .onExitCommand { typing = false; model.focusLanes() }
                    .accessibilityLabel("Go to time")
            } else {
                Button { typing = true } label: {
                    Text(tc).font(Noir.label(Self.timeFontSize(tc, right: right, m: m), .medium).monospacedDigit())
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Click to type a time to go to")
                .accessibilityLabel("Playhead")
                .accessibilityValue(Text(MainTime.spoken(model.playheadTime)))
                .accessibilityHint("Click to type a time to go to")
                .accessibilityIdentifier("deck.time")
            }
            Spacer(minLength: 2)
            Text(right).font(Noir.label(m.font(11)).monospacedDigit()).foregroundStyle(Noir.lcdDim).lineLimit(1).fixedSize()
                .accessibilityLabel(model.isRecording ? "Time recorded" : "Project length")
        }
    }

    // Line 3: the selection in words; clicking it opens the Inspector at its Selection section.
    private var selectionLine: some View {
        Button { model.panels.show(.inspector) } label: {
            Text(Self.selectionWords(model)).font(Noir.label(Self.fitting(Self.selectionWords(model), max: 12, min: 9.5, in: m.lcd.width - 40 * m.s, m: m)))
                .foregroundStyle(Noir.lcdDim)
                .lineLimit(1).truncationMode(.middle)
        }
        .buttonStyle(.plain)
        .help("Click to see and type the exact times in the Inspector")
        .accessibilityLabel(Text(Self.selectionWords(model)))
        .accessibilityIdentifier("deck.selection")
    }

    private func commitTyped() {
        typing = false
        if let t = MainTime.parse(typed, format: model.timeline.timeFormat, context: model.timeContext) {
            model.setPlayhead(t)
        } else {
            model.toast("Type a time like 1:23.4 or 83.4", style: .warning)
        }
        model.focusLanes()
    }

    /// The playhead time's size: 34 pt, shrinking to fit beside the project length, never under 22 (§1.2).
    static func timeFontSize(_ tc: String, right: String, m: ConsoleMetrics) -> CGFloat {
        let room = m.lcd.width - 40 * m.s - CGFloat(right.count) * m.font(11) * 0.62 - 10 * m.s
        return min(max(room / (CGFloat(tc.count) * 0.61), 22 * m.s), 34 * m.s)
    }

    /// A size between `min` and `max` that fits `text` into `width`.
    static func fitting(_ text: String, max hi: CGFloat, min lo: CGFloat, in width: CGFloat, m: ConsoleMetrics) -> CGFloat {
        Swift.min(Swift.max(width / (CGFloat(text.count) * 0.61), lo * m.s), hi * m.s)
    }

    /// STOPPED, PLAYING, PAUSED, RECORDING or COUNT-IN 3.
    static func stateWord(_ model: DocumentModel) -> String {
        #if DEBUG
        if model.debugForceRecordingLook { return "RECORDING" }
        #endif
        return model.transportStateWord
    }

    /// No selection, 0:07.4 selected · 0:31.2 → 0:38.6, 2 clips selected, Marker “Intro”.
    static func selectionWords(_ model: DocumentModel) -> String {
        let sel = model.selection
        if !sel.clipIDs.isEmpty {
            let n = Edit.expandGroups(model.project, ids: sel.clipIDs).count
            return n == 1 ? "1 clip selected" : "\(n) clips selected"
        }
        if !sel.labelIDs.isEmpty {
            if sel.labelIDs.count == 1, let id = sel.labelIDs.first, let (ti, li) = model.project.locate(label: id) {
                let text = model.project.tracks[ti].labels[li].text
                return text.isEmpty ? "1 marker selected" : "Marker “\(text)”"
            }
            return "\(sel.labelIDs.count) markers selected"
        }
        if sel.isCursor { return "No selection" }
        return "\(OverviewStrip.clock(sel.duration, step: 0.1)) selected · \(OverviewStrip.clock(sel.start, step: 0.1)) → \(OverviewStrip.clock(sel.end, step: 0.1))"
    }
}

/// The record target chip on the LCD's first line: Rec → Host, Rec → New Track, or (amber) why recording
/// can't happen. Its menu lists every audio track, New Track and Audio Setup… (§1.2, D-25).
struct RecordTargetChip: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics

    static func text(_ model: DocumentModel) -> String {
        if let reason = model.recordDisabledReason { return InputKey.shortReason(reason) }
        return "Rec → " + (model.recordTargetName ?? "New Track")
    }

    var body: some View {
        let blocked = model.recordDisabledReason != nil
        Menu {
            if blocked {
                Button(CommandRegistry.title("transport.audioSetup")) { model.showAudioSetup = true }
            } else {
                ForEach(model.project.audioTracks) { t in
                    Button { model.setRecordTarget(t.id) } label: {
                        if model.recordTargets.map(\.id) == [t.id] { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
                    }
                    .disabled(t.isLocked)
                }
                Button("New Track") {
                    model.store.updateWithoutUndo(marksDocument: false) { p in for i in p.tracks.indices { p.tracks[i].isArmed = false } }
                    model.select { _, s in s.trackIDs = [] }
                    if model.recordTargetName != nil { model.addTrack(.audio) }
                }
                NoirMenuSeparator()
                Button(CommandRegistry.title("transport.audioSetup")) { model.showAudioSetup = true }
            }
        } label: {
            Text(Self.text(model)).font(Noir.label(m.font(10.5), .semibold))
                .foregroundStyle(blocked ? Noir.keyOnInk : Noir.lcdInk)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 6 * m.s)
                .background(Noir.tagShape.fill(blocked ? AnyShapeStyle(Noir.warn) : AnyShapeStyle(Color.white.opacity(0.10))))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(model.recordDisabledReason ?? "Where the next recording goes. Click to choose.")
        .accessibilityLabel(Text(blocked ? "Recording unavailable: \(model.recordDisabledReason ?? "")" : "Records to \(model.recordTargetName ?? "a new track")"))
        .accessibilityIdentifier("deck.recordTarget")
    }
}

/// Times for the LCD: spoken form and typed input.
enum MainTime {
    static func spoken(_ t: Double) -> String {
        let total = Int(t)
        let h = total / 3600, mm = (total % 3600) / 60, ss = total % 60
        let tenths = Int((t - Double(total)) * 10)
        if h > 0 { return "\(h) hours \(mm) minutes \(ss) seconds" }
        return "\(mm) minutes \(ss).\(tenths) seconds"
    }

    /// Parses "1:23.4", "83.4", "1:02:03" or the current format.
    static func parse(_ text: String, format: TimeFormat, context: TimeContext) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if !t.contains(":"), let v = format.parse(t, context: context) { return max(0, v) }
        let parts = t.split(separator: ":").map(String.init)
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var total = 0.0
        for p in parts {
            guard let v = Double(p) else { return nil }
            total = total * 60 + v
        }
        return max(0, total)
    }
}

// MARK: Zone 2: the edit keys and the status line

/// The six edit keys, always all six (§1.2): Split, Delete ▾, Trim, Fade In, Fade Out, Effects…. One row when
/// the zone is at least 482 pt wide, else two rows of three. A key that can't act is drawn at 45% and the status
/// line gives the reason from the registry on hover.
struct EditKeys: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics
    @State private var showPicker = false

    /// The keys in order, with the command each runs (nil: the Effects picker).
    static let keys: [(id: String, command: CommandID?)] = [
        ("split", "edit.split"), ("delete", "edit.delete"), ("trim", "edit.trim"),
        ("fadeIn", "fx.sonique.fadeIn"), ("fadeOut", "fx.sonique.fadeOut"), ("effects", nil),
    ]

    var body: some View {
        let radius = Noir.radiusCard * m.s
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Noir.tray)
                .place(m.keyTray)
            ForEach(Array(Self.keys.enumerated()), id: \.offset) { i, k in
                key(k.id, k.command).place(m.editKeys[i])
            }
        }
        .frame(width: m.contentWidth, height: m.contentHeight, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Edit keys")
    }

    @ViewBuilder private func key(_ name: String, _ id: CommandID?) -> some View {
        let font = m.font(m.keysOnOneRow ? 12.5 : 12)
        if id != nil, name == "delete" {
            DeleteKey(model: model, m: m, font: font)
        } else if let id {
            CommandKey(id: id, model: model) { p in
                Text(p.shortTitle).font(Noir.label(font))
            }
            .buttonStyle(DeckPillStyle())
            .accessibilityIdentifier("deck.\(name)")
        } else {
            let enabled = model.hasAudioContent && !model.blocksEditing
            let reason = model.editingBlockedReason ?? (model.hasAudioContent ? nil : "Add some audio first")
            Button { showPicker = true } label: {
                Text("Effects…").font(Noir.label(font))
            }
            .buttonStyle(DeckPillStyle(isOn: showPicker))
            .popover(isPresented: $showPicker, arrowEdge: .top) { EffectPicker(model: model) { showPicker = false } }
            .disabled(!enabled)
            .help(reason ?? "Choose an effect for the selection")
            .consoleHint(reason ?? "Effects… · choose an effect for the selection", model.hints)
            .accessibilityLabel("Effects")
            .accessibilityIdentifier("deck.effects")
        }
    }
}

/// Delete ▾: the main part deletes; the chevron opens Silence Selection, Delete and Leave Gap, Delete on All
/// Tracks and the "Keep All Tracks in Sync" check mark (§1.2, §1.6).
struct DeleteKey: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics
    let font: CGFloat

    var body: some View {
        let p = CommandPresentation("edit.delete", document: model)
        HStack(spacing: 0) {
            Button { AppController.shared.run("edit.delete", document: model) } label: {
                Text(p?.shortTitle ?? "").font(Noir.label(font))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(!(p?.isEnabled ?? false))
            .help(p?.tooltip ?? "")
            .consoleHint(p?.statusText ?? "", model.hints)
            .accessibilityLabel(p?.title ?? "")
            .accessibilityIdentifier("deck.delete")
            Rectangle().fill(Noir.line).frame(width: 1).padding(.vertical, 6)
            CommandMenuButton(title: "Delete options", nodes: { DeckMenus.deleteOptions }) {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Noir.ink)
                    .frame(width: 22, height: 24).contentShape(Rectangle())
            }
            .frame(width: 22)
            .help("More ways to remove audio")
            .accessibilityLabel("Delete options")
            .accessibilityIdentifier("deck.deleteOptions")
        }
        .foregroundStyle(Noir.ink)
        .background(Noir.keyShape.fill(Noir.key))
        .opacity(p?.isEnabled ?? false ? 1 : 0.45)
        .contentShape(Noir.keyShape)
    }
}

/// The status line under the keys: the only guidance text in the editor chrome (§1.8).
struct StatusLine: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics

    var body: some View {
        let text = model.hints.current ?? model.statusGuidance(compact: m.statusLine.width < 420)
        Text(text)
            .font(.system(size: max(11.5 * m.s, 10)))
            .foregroundStyle(model.hints.blocked != nil ? Noir.warn : Noir.ink2)
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 10 * m.s)
            .help(text)
            .accessibilityElement()
            .accessibilityLabel("Status")
            .accessibilityValue(Text(text))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("deck.status")
    }
}

// MARK: Zone 3: transport

/// Large Play/Pause and Record keys in one tray, the Loop switch, the output meters and the Master knob (§1.2).
struct TransportZone: View {
    @Bindable var model: DocumentModel
    let m: ConsoleMetrics

    private var recordingLook: Bool {
        #if DEBUG
        if model.debugForceRecordingLook { return true }
        #endif
        return model.isRecording
    }

    var body: some View {
        let s = m.s
        let label = m.font(10.5)
        ZStack(alignment: .topLeading) {
            let pair = m.playKey.union(m.recordKey).insetBy(dx: -3 * s, dy: -3 * s)
            RoundedRectangle(cornerRadius: Noir.radiusCard * s, style: .continuous).fill(Noir.keyTray).place(pair)
            let play = CommandPresentation("transport.playStop", document: model)
            let playing = model.isPlaying && !recordingLook
            Button { model.togglePlayPause() } label: { PlayPauseGlyph(playing: playing, size: 22 * s) }
                .buttonStyle(NoirTransportKeyStyle(.play, isActive: playing, width: m.playKey.width, height: m.playKey.height))
                .place(m.playKey)
                .coachTarget(.play, in: model)
                .disabled(!(play?.isEnabled ?? false))
                .help(play?.tooltip ?? "")
                .consoleHint(play?.statusText ?? "", model.hints)
                .accessibilityLabel(model.isPlaying ? CommandRegistry.title("transport.pause") : "Play")
                .accessibilityIdentifier("deck.play")
            Button { model.record() } label: { RecordGlyph(size: 20 * s, active: recordingLook) }
                .buttonStyle(NoirTransportKeyStyle(.record, isActive: recordingLook, width: m.recordKey.width, height: m.recordKey.height))
                .place(m.recordKey)
                .disabled((model.recordDisabledReason != nil || model.hud != nil || model.sheet != nil) && !model.isRecording)
                .help(model.recordDisabledReason ?? ConsoleShortcuts.help(recordingLook ? "Stop recording" : "Record", "transport.record"))
                .consoleHint(model.recordDisabledReason ?? ConsoleShortcuts.hint(recordingLook ? "Stop recording" : "Record", "transport.record"), model.hints)
                .accessibilityLabel(recordingLook ? "Stop recording" : "Record")
                .accessibilityHint(model.recordDisabledReason ?? "")
                .accessibilityIdentifier("deck.record")
            caption(playing ? CommandRegistry.title("transport.pause") : "Play", cap: ConsoleShortcuts.cap("transport.playStop"), under: m.playKey, font: label)
            caption(recordingLook ? CommandRegistry.title("transport.stop") : "Record", cap: ConsoleShortcuts.cap("transport.record"), under: m.recordKey, font: label, filled: true)
            Toggle("Loop", isOn: Binding(get: { model.project.isLooping }, set: { _ in model.toggleLooping() }))
                .toggleStyle(NoirSwitchStyle())
                .labelsHidden()
                .place(m.loopSwitch)
                .help(ConsoleShortcuts.help(model.project.isLooping ? "Loop is on" : "Loop", "transport.loop"))
                .consoleHint(ConsoleShortcuts.hint("Loop", "transport.loop"), model.hints)
                .accessibilityLabel("Loop")
                .accessibilityIdentifier("deck.loop")
            caption("Loop", cap: nil, under: m.loopSwitch, font: label)
            OutputMeters(model: model, m: m, size: m.meters.size).place(m.meters)
            masterKnob
            caption("Master", cap: nil, under: m.masterKnob, font: label)
            Text(Self.db(model.project.masterGainDB)).font(Noir.label(m.font(10))).foregroundStyle(Noir.ink2).fixedSize()
                .position(x: m.masterKnob.midX, y: m.transportLabelY + 13 * m.s)
                .accessibilityHidden(true)
        }
        .frame(width: m.contentWidth, height: m.contentHeight, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transport")
    }

    private var masterKnob: some View {
        var knob = NoirKnob("Master", showsLabel: false, value: Binding(get: { model.project.masterGainDB }, set: { v in
                model.edit("Master Volume", coalesce: true) { p, _ in p.masterGainDB = (v * 2).rounded() / 2 }
            }), in: -24...12, diameter: m.masterKnob.width, defaultValue: 0, format: { Self.db($0) })
        knob.showsValue = false
        return knob
                .place(m.masterKnob)
                .accessibilityLabel("Master")
                .accessibilityValue(Text(Self.db(model.project.masterGainDB)))
                .help("Master volume: \(Self.db(model.project.masterGainDB)). Double-click resets to 0 dB.")
                .consoleHint("Master volume · \(Self.db(model.project.masterGainDB))", model.hints)
                .accessibilityIdentifier("deck.master")
    }

    /// "0 dB", "−6 dB".
    static func db(_ v: Double) -> String {
        let r = (v * 2).rounded() / 2
        if r == 0 { return "0 dB" }
        return (r < 0 ? "−" : "+") + String(format: r.truncatingRemainder(dividingBy: 1) == 0 ? "%.0f dB" : "%.1f dB", abs(r))
    }

    private func caption(_ text: String, cap: String?, under r: CGRect, font: CGFloat, filled: Bool = false) -> some View {
        HStack(spacing: 4 * m.s) {
            Text(text).font(Noir.label(font)).foregroundStyle(Noir.ink2).fixedSize()
            if let cap { NoirKeyHint(cap, filled: filled, scale: m.s * 0.85) }
        }
        .position(x: r.midX, y: m.transportLabelY)
        .accessibilityHidden(true)
    }
}
