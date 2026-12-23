import SoniqueCore
import SwiftUI

/// The transport in the middle of the control bar: Go to Start, Stop, Play, Record, Loop and the metronome in one
/// tray, then the display. Hidden while the expanded console is open, which has its own.
struct TransportCluster: View {
    @Bindable var model: DocumentModel
    let compact: Bool

    private var recordingLook: Bool {
        #if DEBUG
        if model.debugForceRecordingLook { return true }
        #endif
        return model.isRecording
    }

    private var metronomeOn: Bool { model.settings.prefs.recording.metronome }

    var body: some View {
        HStack(spacing: 8) {
            keys
            TransportDisplay(model: model, compact: compact)
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transport")
    }

    private var keys: some View {
        let width: CGFloat = compact ? 32 : 38
        let play = CommandPresentation("transport.playStop", document: model)
        let click = CommandRegistry.title("transport.metronome")
        return NoirKeyTray(spacing: 2) {
            CommandKey(id: "transport.skipStart", model: model) { _ in Image(systemName: "backward.end.fill").font(.system(size: 13)) }
                .buttonStyle(NoirTransportKeyStyle(width: width))
                .accessibilityIdentifier("strip.start")
            CommandKey(id: "transport.stop", model: model) { _ in StopGlyph(size: 12) }
                .buttonStyle(NoirTransportKeyStyle(width: width))
                .accessibilityIdentifier("deck.stop")
            Button { model.togglePlayPause() } label: { PlayPauseGlyph(playing: model.isPlaying && !recordingLook, size: 16) }
                .buttonStyle(NoirTransportKeyStyle(.play, isActive: model.isPlaying && !recordingLook, width: width))
                .disabled(!(play?.isEnabled ?? false))
                .help(play?.tooltip ?? "")
                .consoleHint(play?.statusText ?? "", model.hints)
                .accessibilityLabel(model.isPlaying ? CommandRegistry.title("transport.pause") : "Play")
                .accessibilityIdentifier("deck.play")
                .coachTarget(.play, in: model)
            Button { model.record() } label: { RecordGlyph(size: 15, active: recordingLook) }
                .buttonStyle(NoirTransportKeyStyle(.record, isActive: recordingLook, width: width))
                .disabled((model.recordDisabledReason != nil || model.blocksEditing) && !model.isRecording)
                .help(model.recordDisabledReason ?? (recordingLook ? ConsoleShortcuts.help("Stop recording", "transport.record")
                        : ConsoleShortcuts.help("Record to \(model.recordTargetName ?? "a new track")", "transport.record")))
                .consoleHint(model.recordDisabledReason ?? ConsoleShortcuts.hint(recordingLook ? "Stop recording" : "Record", "transport.record"), model.hints)
                .accessibilityLabel(recordingLook ? "Stop recording" : "Record")
                .accessibilityHint(model.recordDisabledReason ?? "")
                .accessibilityIdentifier("deck.record")
            Button { model.toggleLooping() } label: { Image(systemName: "repeat").font(.system(size: 14, weight: .semibold)) }
                .buttonStyle(NoirTransportKeyStyle(.loop, isActive: model.project.isLooping, width: width))
                .help(ConsoleShortcuts.help(model.project.isLooping ? "Loop is on" : "Loop", "transport.loop"))
                .consoleHint(ConsoleShortcuts.hint("Loop", "transport.loop"), model.hints)
                .accessibilityLabel("Loop")
                .accessibilityValue(model.project.isLooping ? "On" : "Off")
                .accessibilityIdentifier("deck.loop")
            // The same setting as Playback › Recording Options and Settings › Recording.
            Button { model.settings.prefs.recording.metronome.toggle() } label: { Image(systemName: "metronome").font(.system(size: 14, weight: .semibold)) }
                .buttonStyle(NoirTransportKeyStyle(.metronome, isActive: metronomeOn, width: width))
                .help(ConsoleShortcuts.help("\(click): \(metronomeOn ? "On" : "Off")", "transport.metronome"))
                .consoleHint(ConsoleShortcuts.hint(click, "transport.metronome"), model.hints)
                .accessibilityLabel(click)
                .accessibilityValue(metronomeOn ? "On" : "Off")
                .accessibilityIdentifier("deck.metronome")
        }
    }
}

/// The dark display: the playhead's time (click to type one), then the state over the project's length. The
/// second cell turns purple while a recording counts in, as the count-in key does in the reference.
struct TransportDisplay: View {
    @Bindable var model: DocumentModel
    let compact: Bool
    @State private var typing = false
    @State private var typed = ""
    @FocusState private var fieldFocused: Bool

    static let timeSize: CGFloat = 17

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.animation(minimumInterval: 1 / 20, paused: !model.isPlaying && !model.isRecording)) { _ in time }
            if !compact {
                Rectangle().fill(Noir.lcdGhost).frame(width: 1, height: 18).accessibilityHidden(true)
                stateCell
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Noir.trayShape.fill(Noir.lcd))
        .overlay(Noir.trayShape.strokeBorder(Noir.theme.increaseContrast ? Noir.hairline : .clear, lineWidth: 1))
        .foregroundStyle(Noir.lcdInk)
        .contextMenu {
            Picker("Time Format", selection: Bindable(model.timeline).timeFormat) {
                ForEach(TimeFormat.allCases) { Text($0.rawValue).tag($0) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Display")
    }

    /// The widest the time gets in the current format, so the display keeps its width while playing.
    private var template: String {
        let longest = max(model.project.duration, model.playheadTime)
        return String(model.timeline.timeFormat.format(longest, context: model.timeContext).map { $0.isNumber ? "0" : $0 })
    }

    @ViewBuilder private var time: some View {
        let now = model.timeline.timeFormat.format(model.playheadTime, context: model.timeContext)
        if typing {
            Text(template).font(Noir.label(Self.timeSize, .regular)).hidden()
                .overlay(alignment: .leading) {
                    TextField("Go to time", text: $typed)
                        .textFieldStyle(.plain)
                        .font(Noir.label(Self.timeSize, .regular))
                        .focused($fieldFocused)
                        .onAppear { typed = now; fieldFocused = true }
                        .onSubmit(commit)
                        .onExitCommand { typing = false; model.focusLanes() }
                        .accessibilityLabel("Go to time")
                }
        } else {
            Button { typing = true } label: {
                Text(template).font(Noir.label(Self.timeSize, .regular)).hidden()
                    .overlay(alignment: .leading) { LCDTime(text: now, size: Self.timeSize).fixedSize() }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to type a time to go to")
            .accessibilityLabel("Playhead")
            .accessibilityValue(Text(MainTime.spoken(model.playheadTime)))
            .accessibilityHint("Click to type a time to go to")
            .accessibilityIdentifier("deck.time")
        }
    }

    private var stateCell: some View {
        let word = ConsoleLCD.stateWord(model)
        let counting = word.hasPrefix("COUNT-IN")
        let tint: Color = word == "RECORDING" ? Noir.recordGlow : (word == "PLAYING" ? Noir.ok : Noir.lcdInk)
        return VStack(spacing: 0) {
            Text(word.capitalized)
                .font(Noir.label(11, .semibold))
                .foregroundStyle(counting ? Color.white : tint)
                .accessibilityIdentifier("deck.state")
            Text(model.isRecording ? model.recordingElapsedText : OverviewStrip.clock(model.project.duration))
                .font(Noir.label(10.5))
                .foregroundStyle(counting ? Color.white : Noir.lcdDim)
                .accessibilityLabel(model.isRecording ? "Time recorded" : "Project length")
        }
        .lineLimit(1)
        .frame(minWidth: 62)
        .padding(.horizontal, 2)
        .frame(height: 28)
        .background(Noir.keyShape.fill(counting ? Noir.countIn : .clear))
        .padding(.trailing, -6)
    }

    private func commit() {
        typing = false
        if let t = MainTime.parse(typed, format: model.timeline.timeFormat, context: model.timeContext) {
            model.setPlayhead(t)
        } else {
            model.toast("Type a time like 1:23.4 or 83.4", style: .warning)
        }
        model.focusLanes()
    }
}
