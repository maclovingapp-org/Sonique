import SoniqueCore
import SwiftUI

/// A track header: a full-width row with a hairline under it. A narrow column at the left has the track's number
/// and its disclosure chevron; the track's coloured icon is at the right (or beside the name in a narrow column).
/// Row 1 (always): the name and a ⋯ menu. Row 2 (64 pt and taller): the M, S, R and FX keys, then the volume
/// with the level inside it when there is room. Row 3 (96 pt and taller): the volume if it did not fit above, the
/// pan knob, and Mono or Stereo. The selected row is lighter.
struct TrackHeaderView: View {
    @Bindable var model: DocumentModel
    let track: Track
    let isSelected: Bool
    var height: CGFloat = 104
    @State private var isRenaming = false
    @State private var draftName = ""
    @State private var showColors = false
    @FocusState private var nameFocused: Bool

    /// From this column width the icon gets its own column and the volume sits beside the keys.
    static let wideWidth: Double = 280
    static let numberWidth: CGFloat = 30

    private var wide: Bool { model.timeline.headerColumnWidth >= Self.wideWidth }
    private var showsKeys: Bool { !track.isCollapsed && height >= 64 }
    private var showsThirdRow: Bool { !track.isCollapsed && height >= 94 }
    private var meterSource: (any MeterSource)? { model.meterSource }

    var body: some View {
        let top: CGFloat = track.isCollapsed || height < 64 ? 0 : 7
        return HStack(alignment: top == 0 ? .center : .top, spacing: 0) {
            numberColumn.padding(.top, top)
            Rectangle().fill(Noir.line).frame(width: 1)
            VStack(alignment: .leading, spacing: 6) {
                titleRow
                if showsKeys && track.kind == .audio { keyRow }
                if showsThirdRow && track.kind == .audio { thirdRow }
                if showsKeys && track.kind == .time { TimeTrackControls(model: model, track: track) }
            }
            .padding(.top, top)
            .padding(.leading, 10)
            .padding(.trailing, wide ? 4 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            if wide {
                iconKey(width: 34, height: track.isCollapsed ? 20 : 26)
                    .padding(.top, top)
                    .padding(.trailing, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: top == 0 ? .leading : .topLeading)
        .clipped()
        .background(isSelected ? Noir.cardSelected : Noir.tray)
        .overlay(alignment: .bottom) { Rectangle().fill(Noir.line).frame(height: 1) }
        .overlay { if isSelected && Noir.theme.increaseContrast { Rectangle().strokeBorder(Noir.ink, lineWidth: 1.5) } }
        .environment(\.noirSurface, isSelected ? .selected : .card)
        .contentShape(Rectangle())
        .onTapGesture { handleTap() }
        .contextMenu { if !model.blocksEditing { TrackMenu(model: model, track: track) } }
        .onChange(of: model.colorPickerTrackID) { _, id in if id == track.id { showColors = true; model.colorPickerTrackID = nil } }
        .onChange(of: model.renamingTrackID) { _, id in if id == track.id { beginRename(); model.renamingTrackID = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(track.name), \(kindDescription) track"))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityAction(named: "Select Track") {
            model.selectTrackOnly(track.id, extend: false)
            model.trackAnchorID = track.id
        }
    }

    private var kindDescription: String {
        switch track.kind {
        case .audio: (track.channelCount == 2 ? "stereo" : "mono") + " audio"
        case .label: "marker"
        case .time: "time"
        }
    }

    /// Clicking the card's empty area selects the track; ⇧-click selects a range from the last plainly
    /// clicked track (T-24). The keyboard then goes back to the lanes (T-18).
    private func handleTap() {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor = model.trackAnchorID ?? model.selection.trackIDs.first,
           let a = model.project.trackIndex(id: anchor), let b = model.project.trackIndex(id: track.id) {
            let ids = model.project.tracks[min(a, b)...max(a, b)].map(\.id)
            model.select { _, s in s.trackIDs = Set(ids) }
        } else {
            model.selectTrackOnly(track.id, extend: flags.contains(.command))
            if !flags.contains(.command) { model.trackAnchorID = track.id }
        }
        model.focusLanes()
    }

    // MARK: Columns

    /// The disclosure chevron over the track's number.
    private var numberColumn: some View {
        VStack(spacing: 2) {
            Button {
                model.setTrackFlag(track.id) { $0.isCollapsed.toggle() }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(track.isCollapsed ? 0 : 90))
                    .foregroundStyle(Noir.ink2)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(track.isCollapsed ? "Expand track" : "Collapse track")
            .accessibilityLabel(track.isCollapsed ? "Expand track" : "Collapse track")
            if !track.isCollapsed, height >= 56, let i = model.project.trackIndex(id: track.id) {
                Text("\(i + 1)").font(Noir.label(12, .regular)).foregroundStyle(Noir.ink3)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: Self.numberWidth)
    }

    /// The track's icon; click it to choose the track's colour.
    private func iconKey(width: CGFloat, height: CGFloat) -> some View {
        Button { showColors = true } label: {
            TrackIcon(track: track, width: width, height: height)
                .frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showColors, arrowEdge: .bottom) { TrackColorGrid(model: model, track: track) { showColors = false } }
        .help("Track color")
        .accessibilityLabel("Track color, \(track.color.displayName)")
    }

    // MARK: Rows

    private var titleRow: some View {
        HStack(spacing: 6) {
            if !wide { iconKey(width: 24, height: 18) }
            if isRenaming {
                TextField("Track name", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($nameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { isRenaming = false }
                    .onChange(of: nameFocused) { _, f in if !f { commitRename() } }
            } else {
                Text(track.name)
                    .font(.system(size: 14))
                    .foregroundStyle(Noir.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .onTapGesture(count: 2) { beginRename() }
                    .help(track.name)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 2)
            if track.isLocked {
                // The lock is a key: click to unlock (T-34).
                Button { model.setTrackFlag(track.id) { $0.isLocked = false } } label: {
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(Noir.ink2).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Locked. Click to unlock.")
                .accessibilityLabel("Locked. Unlock")
            }
            if track.syncLockGroup != nil { Image(systemName: "link").font(.system(size: 10)).foregroundStyle(Noir.ink2).help("Kept in sync").accessibilityLabel("Kept in sync") }
            if track.kind == .label {
                // Add Marker at the playhead (or over the time selection) on this track (T-44).
                Button {
                    let sel = model.selection
                    let t = model.playheadTime
                    model.edit(CommandRegistry.title("edit.addLabelAtPlayback")) { p, s in
                        var target = s
                        target.trackIDs = [track.id]
                        model.editingLabelID = Edit.addLabel(&p, &target, start: sel.isCursor ? t : sel.start, end: sel.isCursor ? nil : sel.end)
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Noir.ink2)
                        .frame(width: 24, height: 24).background(Noir.keyShape.fill(isSelected ? Noir.keyOnSelected : Noir.key)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.blocksEditing || track.isLocked)
                .help(ConsoleShortcuts.help(CommandRegistry.title("edit.addLabelAtPlayback"), "edit.addLabelAtPlayback"))
                .accessibilityLabel(CommandRegistry.title("edit.addLabelAtPlayback"))
            }
            Menu {
                TrackMenu(model: model, track: track)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(Noir.ink2)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(model.blocksEditing)
            .help(model.editingBlockedReason ?? "Track options")
            .accessibilityLabel("Track options")
        }
        .frame(height: 22)
    }

    /// Header controls act on their own track and never move the selection (T-27, P-15).
    private var keyRow: some View {
        HStack(spacing: 2) {
            NoirTrackKey(.mute, label: "Mute this track", isOn: flag(\.isMuted), width: 29)
            NoirTrackKey(.solo, label: "Solo: hear only this track", isOn: Binding(get: { track.isSoloed }, set: { _ in model.toggleSolo(track.id) }), width: 29)
            // R is the same action as the console's record-target menu (§1.3, T-19).
            NoirTrackKey(.arm, label: "Record goes to this track", isOn: Binding(get: { track.isArmed }, set: { on in
                if on { model.setRecordTarget(track.id) } else { model.setTrackFlag(track.id) { $0.isArmed = false } }
            }), width: 29)
            FXBadge(model: model, target: .track(track.id)).padding(.leading, 4)
            if wide { volume.padding(.leading, 8) } else { Spacer(minLength: 0) }
        }
        .frame(height: 24)
    }

    private var thirdRow: some View {
        HStack(spacing: 8) {
            if !wide { volume }
            panKnob(showsLabel: wide)
            if wide {
                Spacer(minLength: 0)
                format
            }
        }
        .frame(height: 24)
    }

    /// Mono or stereo (T-29).
    @ViewBuilder private var format: some View {
        if track.channelCount > 0 {
            Text(track.channelCount == 2 ? "Stereo" : (track.channelCount == 1 ? "Mono" : "\(track.channelCount) channels"))
                .font(Noir.label(11, .regular)).foregroundStyle(Noir.ink2)
                .lineLimit(1).fixedSize()
        }
    }

    private var volume: some View {
        VolumeSlider(value: Binding(get: { track.gainDB }, set: { v in
            model.updateTrack(track.id, name: "Change Volume", coalesce: true) { $0.gainDB = (v * 2).rounded() / 2 }
        }), label: "Volume of \(track.name)", isActive: meterSource?.isActive ?? false, showsLevel: model.settings.prefs.interface.showTrackMeters) { [weak model, track] in
            guard let src = model?.meterSource else { return .silent }
            return track.isArmed || track.isMonitoring ? src.inputLevels(track: track.id) : src.levels(track: track.id)
        }
        .frame(height: 24)
        .frame(minWidth: 56)
        .overlay(alignment: .trailing) {
            ClipLight(isActive: meterSource?.isActive ?? false, isClipped: { [weak model, track] in model?.meterSource?.levels(track: track.id).clipped ?? false }) {
                model.meterSource?.resetClip(track: track.id)
            }
        }
        .help("Volume of \(track.name): \(TransportZone.db(track.gainDB)). Drag or scroll to change; double-click resets.")
        .consoleHint("\(track.name) volume · \(TransportZone.db(track.gainDB))", model.hints)
        .disabled(model.blocksEditing)
    }

    private func panKnob(showsLabel: Bool) -> some View {
        NoirKnob("Pan", showsLabel: showsLabel, value: Binding(get: { track.pan }, set: { v in
            model.updateTrack(track.id, name: "Change Pan", coalesce: true) { $0.pan = abs(v) < 0.04 ? 0 : v }
        }), in: -1...1, diameter: 24, defaultValue: 0,
        format: { v in Self.pan(v) },
        parse: { text in
            let t = text.uppercased()
            if t == "C" || t.hasPrefix("CENT") { return 0 }
            guard let n = Double(t.filter { "0123456789.".contains($0) }) else { return nil }
            return (t.contains("L") || t.hasPrefix("-") ? -n : n) / 100
        })
        .help("Pan of \(track.name): \(Self.pan(track.pan)). Drag or scroll to change; double-click resets to Center.")
        .disabled(model.blocksEditing)
    }

    /// "Center", "30 L", "30 R" (T-28).
    static func pan(_ v: Double) -> String {
        let n = Int((abs(v) * 100).rounded())
        return n == 0 ? "Center" : "\(n) \(v < 0 ? "L" : "R")"
    }

    private func flag(_ kp: WritableKeyPath<Track, Bool>) -> Binding<Bool> {
        Binding(get: { track[keyPath: kp] }, set: { v in model.setTrackFlag(track.id) { $0[keyPath: kp] = v } })
    }

    private func beginRename() {
        draftName = track.name
        isRenaming = true
        nameFocused = true
    }

    private func commitRename() {
        guard isRenaming else { return }
        isRenaming = false
        let n = draftName.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != track.name else { return }
        model.updateTrack(track.id, name: "Rename Track") { $0.name = n }
    }
}

/// A red dot at the end of the volume when the track clipped. Click it to clear.
private struct ClipLight: View {
    let isActive: Bool
    let isClipped: @MainActor () -> Bool
    let clear: () -> Void

    var body: some View {
        if isActive {
            TimelineView(.animation(minimumInterval: 0.1)) { _ in light }
        } else {
            light
        }
    }

    @ViewBuilder private var light: some View {
        if isClipped() {
            Button(action: clear) {
                Circle().fill(Noir.record).frame(width: 8, height: 8).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("This track clipped. Click to clear.")
            .accessibilityLabel("Clear clip light")
        }
    }
}

/// The track colour swatches (the header's icon).
struct TrackColorGrid: View {
    @Bindable var model: DocumentModel
    let track: Track
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Track Color").noirCaption()
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 6), count: 6), spacing: 6) {
                ForEach(TrackColor.allCases, id: \.self) { c in
                    Button {
                        model.updateTrack(track.id, name: "Change Track Color") { $0.color = c }
                        done()
                    } label: {
                        RoundedRectangle(cornerRadius: Noir.radiusTag, style: .continuous).fill(SoniquePalette.color(c)).frame(width: 22, height: 22)
                            .overlay(RoundedRectangle(cornerRadius: Noir.radiusKey, style: .continuous).strokeBorder(Noir.ink, lineWidth: track.color == c ? 2 : 0).padding(-3))
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(c.displayName)
                    .accessibilityLabel(c.displayName)
                    .accessibilityAddTraits(track.color == c ? [.isSelected] : [])
                }
            }
        }
        .padding(14)
        .background(Noir.sheet)
        .noirScreen()
    }
}

/// Time track speed range and interpolation.
struct TimeTrackControls: View {
    @Bindable var model: DocumentModel
    let track: Track

    var body: some View {
        HStack(spacing: 8) {
            NoirPicker("Interpolation", selection: Binding(get: { track.timeEnvelope.interpolation }, set: { v in
                model.updateTrack(track.id, name: "Time Track Interpolation") { $0.timeEnvelope.interpolation = v }
            })) {
                Text("Linear").tag(Envelope.Interpolation.linear)
                Text("Logarithmic").tag(Envelope.Interpolation.logarithmic)
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Text("\(Int(track.timeEnvelope.minValue))–\(Int(track.timeEnvelope.maxValue)) %")
                .noirCaption()
        }
    }
}
