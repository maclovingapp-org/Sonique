import AppKit
import SoniqueCore

extension CommandRegistry {
    func registerTracksCommands() {
        let c = "Tracks"
        doc("tracks.addMono", "Audio Track", "Tracks ▸ Add Track", image: "plus.rectangle") { $0.addTrack(.audio, channels: 1) }
        doc("tracks.addStereo", "Stereo Audio Track", "Tracks ▸ Add Track", image: "plus.rectangle.on.rectangle") { $0.addTrack(.audio, channels: 2) }
        doc("tracks.addLabel", "Marker Track", "Tracks ▸ Add Track", image: "flag") { $0.addTrack(.label) }
        doc("tracks.addTime", "Time Track", "Tracks ▸ Add Track ▸ Advanced", image: "timer", enabled: { $0.project.timeTrack == nil }) { $0.addTrack(.time) }
        doc("tracks.duplicate", "Duplicate Track", c, enabled: { !$0.selectedTrackIDs.isEmpty }, reason: { _ in "Select a track first" }) { $0.duplicateSelectedTracks() }
        doc("tracks.remove", "Remove Track…", c, image: "trash", enabled: { !$0.selectedTrackIDs.isEmpty }, reason: { _ in "Select a track first" }) { d in
            d.removeTracks(d.selectedTrackIDs)
        }
        doc("tracks.muteAll", "Mute All Tracks", c, image: "speaker.slash") { $0.muteAll(true) }
        doc("tracks.unmuteAll", "Unmute All Tracks", c, image: "speaker.wave.2") { $0.muteAll(false) }
        doc("tracks.muteSelected", "Mute or Unmute Selected Tracks", c, enabled: { !$0.selectedAudioTracks.isEmpty }) { d in
            for t in d.selectedAudioTracks { d.setTrackFlag(t.id) { $0.isMuted.toggle() } }
        }
        doc("tracks.soloSelected", "Solo or Unsolo Selected Tracks", c, enabled: { !$0.selectedAudioTracks.isEmpty }) { d in
            for t in d.selectedAudioTracks { d.toggleSolo(t.id) }
        }
        doc("tracks.moveUp", "Move Track Up", c, enabled: { !$0.selectedTrackIDs.isEmpty }) { $0.moveSelectedTracks(.up) }
        doc("tracks.moveDown", "Move Track Down", c, enabled: { !$0.selectedTrackIDs.isEmpty }) { $0.moveSelectedTracks(.down) }
        doc("tracks.moveTop", "Move Track to Top", c, enabled: { !$0.selectedTrackIDs.isEmpty }) { $0.moveSelectedTracks(.top) }
        doc("tracks.moveBottom", "Move Track to Bottom", c, enabled: { !$0.selectedTrackIDs.isEmpty }) { $0.moveSelectedTracks(.bottom) }
        doc("tracks.resample", "Resample…", "Tracks ▸ Advanced", enabled: { !$0.selectedAudioTracks.isEmpty }) { $0.sheet = .resample }
        doc("tracks.mixAndRender", "Mix Tracks Together", c, enabled: { !$0.selectedAudioTracks.isEmpty }) { $0.mixAndRender(toNewTrack: false) }
        doc("tracks.mixAndRenderNew", "Mix Tracks into a New Track", c, enabled: { !$0.selectedAudioTracks.isEmpty }) { $0.mixAndRender(toNewTrack: true) }
        doc("tracks.mixStereoToMono", "Mix Stereo Down to Mono", c, enabled: { $0.selectedAudioTracks.contains { $0.channelCount == 2 } }) { $0.mixStereoToMono() }
        doc("tracks.splitStereoMono", "Split Stereo to Mono", c, enabled: { $0.selectedAudioTracks.contains { $0.channelCount == 2 } }) { $0.splitStereo(panned: false) }
        doc("tracks.splitStereo", "Split Stereo into Left and Right", c, enabled: { $0.selectedAudioTracks.contains { $0.channelCount == 2 } }) { $0.splitStereo(panned: true) }
        doc("tracks.makeStereo", "Make Stereo Track", c, enabled: { $0.selectedAudioTracks.filter { $0.channelCount == 1 }.count == 2 }) { $0.makeStereoTrack() }
        doc("tracks.swapChannels", "Swap Stereo Channels", c, enabled: { $0.selectedAudioTracks.contains { $0.channelCount == 2 } }) { $0.swapChannels() }
        app("tracks.alignMoveSelection", "Move Selection with Tracks", "Tracks ▸ Align", checked: { $0.app.settings.prefs.behaviors.alignMovesSelection }) {
            $0.app.settings.prefs.behaviors.alignMovesSelection.toggle()
        }
        for mode in Edit.Alignment.allCases {
            doc(CommandID("tracks.align.\(mode)"), mode.menuTitle, mode == .endToEnd ? "Tracks ▸ Combine" : "Tracks ▸ Align", enabled: { !$0.selectedTrackIDs.isEmpty }) { d in
                d.align(mode, moveSelection: d.settings.prefs.behaviors.alignMovesSelection)
            }
        }
        doc("tracks.sortByTime", "Sort Tracks by Start Time", c) { $0.sortTracks(.startTime) }
        doc("tracks.sortByName", "Sort Tracks by Name", c) { $0.sortTracks(.name) }
        app("tracks.syncLock", "Keep All Tracks in Sync", "Tracks ▸ Keep All Tracks in Sync", image: "link", checked: { $0.app.settings.prefs.behaviors.edit.syncLock }) {
            $0.app.settings.prefs.behaviors.edit.syncLock.toggle()
        }
        doc("tracks.syncLockGroup", "Keep Selected Tracks in Sync", "Tracks ▸ Keep All Tracks in Sync", enabled: { $0.selectedTrackIDs.count > 1 }) { $0.setSyncLockSelected(true) }
        doc("tracks.syncLockUngroup", "Stop Keeping Selected Tracks in Sync", "Tracks ▸ Keep All Tracks in Sync", enabled: { !$0.selectedTrackIDs.isEmpty }) { $0.setSyncLockSelected(false) }
        app("tracks.rippleTrack", "Deleting Moves Later Clips on the Track", "Tracks ▸ Keep All Tracks in Sync", checked: { $0.app.settings.prefs.behaviors.edit.ripple == .track }) { ctx in
            ctx.app.settings.prefs.behaviors.edit.ripple = ctx.app.settings.prefs.behaviors.edit.ripple == .track ? .clip : .track
        }
        // The Color submenu already lists every color; this item colors every track differently (S-23).
        doc("tracks.colorChoose", "Give Every Track a Different Color", "Tracks ▸ Color", image: "paintpalette", enabled: { $0.project.tracks.count > 1 }) { d in
            d.edit("Color Tracks") { p, _ in
                let palette = TrackColor.allCases
                for (n, i) in p.tracks.indices.enumerated() { p.tracks[i].color = palette[n % palette.count] }
            }
        }
        for color in TrackColor.allCases {
            doc(CommandID("tracks.color.\(color.rawValue)"), color.displayName, "Tracks ▸ Color", enabled: { !$0.selectedTrackIDs.isEmpty }) { d in
                let ids = d.selectedTrackIDs
                d.edit("Change Track Color") { p, _ in for i in p.tracks.indices where ids.contains(p.tracks[i].id) { p.tracks[i].color = color } }
            }
        }
        doc("tracks.effectsRack", "Show Track Effects", c, image: "slider.horizontal.3") { d in d.panels.show(.effectsRack) }
        doc("tracks.transcribe", "Transcribe…", c, image: "text.bubble", enabled: { !$0.selectedAudioTracks.isEmpty || $0.hasAudioTracks }) { $0.sheet = .transcribe }
        doc("tracks.setTempo", "Tempo and Time Signature…", "Tracks ▸ Advanced", image: "metronome") { $0.sheet = .tempo }
        doc("tracks.projectRate", "Project Sample Rate…", "Tracks ▸ Advanced") { $0.sheet = .projectRate }
    }
}

extension Edit.Alignment {
    /// Menu titles in plain words ("cursor" is "playhead" in the interface).
    var menuTitle: String {
        switch self {
        case .endToEnd: "Arrange Tracks End to End"
        case .startToCursor: "Start to Playhead or Selection Start"
        case .endToCursor: "End to Playhead or Selection Start"
        default: rawValue
        }
    }
}
