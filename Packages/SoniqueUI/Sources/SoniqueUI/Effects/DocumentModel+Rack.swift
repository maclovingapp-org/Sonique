import Foundation
import SoniqueAudio
import SoniqueCore
import SoniqueDSP

extension DocumentModel {
    /// Rack the effects panel shows: the first selected audio track, else master.
    public var defaultRackTarget: RackTarget {
        if let t = selectedAudioTracks.first { return .track(t.id) }
        return .master
    }

    /// The chain Track Effects shows (P-20, P-21): the chosen one while it is pinned or the selection has not
    /// changed since, and only while that track still exists; else the selected track's, else the whole mix.
    public var currentRackTarget: RackTarget {
        if let t = rackTarget, rackTargetIsValid(t), rackPinned || selectedTrackIDs == rackTargetChosenFor { return t }
        return defaultRackTarget
    }

    func rackTargetIsValid(_ t: RackTarget) -> Bool {
        switch t {
        case let .track(id): project.track(id: id)?.kind == .audio
        case .master: true
        }
    }

    /// The name of a chain in everyday words: the track's name, or "Master" (the glossary, P-24).
    public func rackTargetName(_ t: RackTarget) -> String {
        switch t {
        case let .track(id): project.track(id: id)?.name ?? "Track"
        case .master: "Master"
        }
    }

    /// An FX key on a track header or a mixer strip: shows that chain without changing the selection (P-15).
    public func showTrackEffects(_ t: RackTarget) {
        rackTarget = t
        panels.show(.effectsRack)
    }

    /// Turns a whole chain off or on, as an undo step (P-23).
    public func setRackBypassed(_ target: RackTarget, _ bypassed: Bool) {
        edit(bypassed ? "Turn Off Track Effects" : "Turn On Track Effects") { p, _ in
            switch target {
            case let .track(id): if let i = p.trackIndex(id: id) { p.tracks[i].effectsBypassed = bypassed }
            case .master: p.masterEffectsBypassed = bypassed
            }
        }
    }

    public func rackIsBypassed(_ target: RackTarget) -> Bool {
        switch target {
        case let .track(id): project.track(id: id)?.effectsBypassed ?? false
        case .master: project.masterEffectsBypassed
        }
    }

    public func rackEffects(_ target: RackTarget) -> [EffectInstance] {
        switch target {
        case let .track(id): project.track(id: id)?.effects ?? []
        case .master: project.masterEffects
        }
    }

    func mutateRack(_ target: RackTarget, name: String, coalesce: Bool = false, _ body: @escaping (inout [EffectInstance]) -> Void) {
        edit(name, coalesce: coalesce) { p, _ in
            switch target {
            case let .track(id):
                guard let i = p.trackIndex(id: id) else { return }
                body(&p.tracks[i].effects)
            case .master:
                body(&p.masterEffects)
            }
        }
    }

    /// Adds a built-in real-time effect to the current rack target.
    public func addRackEffect(_ effectID: String, parameters: EffectParameters, target: RackTarget? = nil, openSettings: Bool = false) {
        let t = target ?? currentRackTarget
        let d = EffectRegistry.descriptor(id: effectID)
        let instance = EffectInstance(effectID: effectID, parameters: parameters)
        mutateRack(t, name: "Add \(d?.name ?? "Effect")") { $0.append(instance) }
        panels.show(.effectsRack)
        // Its settings open at once, so it can be set before playing (P-25).
        if openSettings, let d, !d.params.isEmpty, sheet == nil { editRackEffect(instance.id, in: t) }
    }

    /// Adds an Audio Unit to the rack.
    public func addRackAudioUnit(_ reference: AudioUnitReference, target: RackTarget? = nil, openSettings: Bool = false) {
        let t = target ?? currentRackTarget
        let instance = EffectInstance(effectID: EffectInstance.audioUnitEffectID, parameters: EffectParameters(), audioUnit: reference)
        mutateRack(t, name: "Add \(reference.name)") { $0.append(instance) }
        panels.show(.effectsRack)
        if openSettings, sheet == nil { editRackEffect(instance.id, in: t) }
    }

    /// Live parameter edits from an open rack effect sheet.
    public func updateRackEffectParameters(_ p: EffectParameters) {
        guard let (target, id) = editingRackEffect else { return }
        mutateRack(target, name: "Adjust Effect", coalesce: true) { list in
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].parameters = p }
        }
    }

    public func removeRackEffect(_ id: UUID, from target: RackTarget) {
        mutateRack(target, name: "Remove Effect") { $0.removeAll { $0.id == id } }
    }

    public func setRackEffect(_ id: UUID, in target: RackTarget, enabled: Bool) {
        mutateRack(target, name: enabled ? "Enable Effect" : "Bypass Effect") { list in
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].isEnabled = enabled }
        }
    }

    public func setRackEffect(_ id: UUID, in target: RackTarget, wetDry: Double) {
        mutateRack(target, name: "Effect Mix", coalesce: true) { list in
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].wetDry = min(max(wetDry, 0), 1) }
        }
    }

    public func moveRackEffects(in target: RackTarget, from: IndexSet, to: Int) {
        mutateRack(target, name: "Reorder Effects") { $0.move(fromOffsets: from, toOffset: to) }
    }

    /// "Copy chain to other tracks": replaces the selected tracks' racks with a copy of `target`'s.
    public func copyRackChain(from target: RackTarget, to trackIDs: Set<TrackID>) {
        let chain = rackEffects(target)
        edit("Copy Effect Chain") { p, _ in
            for i in p.tracks.indices where trackIDs.contains(p.tracks[i].id) && p.tracks[i].kind == .audio {
                p.tracks[i].effects = chain.map { var e = $0; e.id = UUID(); return e }
            }
        }
    }

    /// Why a track effect can't be made permanent right now, or nil (P-22, S-08). The rendered audio must
    /// sound like what is heard: the effect is on, fully mixed in and first in the chain.
    public func makePermanentUnavailableReason(_ id: UUID, in target: RackTarget) -> String? {
        guard case let .track(tid) = target, let track = project.track(id: tid) else { return "Only track effects can be made permanent" }
        let chain = track.effects
        guard let i = chain.firstIndex(where: { $0.id == id }) else { return "This effect is no longer on the track" }
        let e = chain[i]
        if track.effectsBypassed { return "Turn Track Effects on before making an effect permanent" }
        if e.isAudioUnit { return "Audio Units stay adjustable on the track" }
        if EffectRegistry.descriptor(id: e.effectID)?.isRealtimeCapable != true { return "This effect cannot run in Track Effects. Apply it to the audio instead." }
        if !e.isEnabled { return "Turn the effect on first" }
        if e.wetDry < 0.999 { return "Set the mix to 100% first, so the result sounds the same" }
        if chain[..<i].contains(where: \.isEnabled) { return "Only the first effect in the chain can be made permanent" }
        if track.channelCount > 2 { return "Mix this multichannel track to stereo first" }
        if track.isLocked { return "\(track.name) is locked. Unlock it from its … menu." }
        if track.clips.contains(where: \.isLocked) { return "Unlock every clip on this track first, so its sound stays the same" }
        if !track.clips.contains(where: { !$0.isLocked }) { return "\(track.name) has no audio to change" }
        return nil
    }

    /// Track Effects ▸ Make Permanent…: renders the effect into the whole track's audio and removes it from
    /// the track, as one undo step, only once the render has succeeded. Asks first.
    public func makeRackEffectPermanent(_ id: UUID, from target: RackTarget) {
        if let reason = makePermanentUnavailableReason(id, in: target) {
            toast(reason, style: .warning)
            return
        }
        guard case let .track(tid) = target, let track = project.track(id: tid), let e = track.effects.first(where: { $0.id == id }),
              let d = EffectRegistry.descriptor(id: e.effectID) else { return }
        let ok = confirm(UserConfirmation(
            title: "Apply \(d.name) to all of \(track.name) permanently?",
            message: "The track is rendered as one clip, including clip fades and effect decay. This effect is removed from Track Effects. You can undo this.",
            action: "Make Permanent"))
        guard ok else { return }
        // Render the actual pre-fader track bus continuously. This preserves clip shaping,
        // overlaps and processor state across clip boundaries, including decay after the last clip.
        var source = project
        guard let ti = source.trackIndex(id: tid) else { return }
        source.tracks[ti].effects = [e]
        source.tracks[ti].gainDB = 0
        source.tracks[ti].pan = track.channelCount == 1 ? -1 : 0
        var options = MixdownOptions(range: TimeRange(track.startTime, track.endTime), trackIDs: [tid],
                                     includeMasterEffects: false, applyTimeTrack: false, respectMuteSolo: false)
        options.includeMasterGain = false
        options.includeEffectTails = true
        let blocks = store.blocks, rate = project.sampleRate
        let renderer = MixdownRenderer(project: source, store: blocks, options: options, effectFactory: SoniqueEffects.factory)
        Task { @MainActor in
            do {
                let output = try await runWithProgress("Making \(d.name) permanent") { _ in
                    try renderer.renderToSequences(in: blocks)
                }
                edit("Make \(d.name) Permanent") { p, s in
                    guard p.sampleRate == rate, let i = p.trackIndex(id: tid), p.tracks[i] == track else {
                        throw EditError.invalidOperation("The track changed while the effect ran. Try again with the current track.")
                    }
                    let channels = track.channelCount == 1 ? [output[0]] : output
                    let clip = Clip(name: track.name, start: track.startTime, sampleRate: rate, channels: channels)
                    p.tracks[i].clips = [clip]
                    p.tracks[i].effects.removeAll { $0.id == id }
                    if !s.clipIDs.isDisjoint(with: Set(track.clips.map(\.id))) {
                        s.clipIDs.subtract(track.clips.map(\.id))
                        s.clipIDs.insert(clip.id)
                    }
                }
            } catch is CancellationError { toast("Make Permanent canceled.") }
            catch { present(error) }
        }
    }

    /// Kept for scripts written against 1.1.1.
    public func applyRackEffectDestructively(_ id: UUID, from target: RackTarget) { makeRackEffectPermanent(id, from: target) }

    /// Opens the parameter sheet for a rack effect.
    public func editRackEffect(_ id: UUID, in target: RackTarget) {
        guard let e = rackEffects(target).first(where: { $0.id == id }) else { return }
        editingRackEffect = (target, id)
        if e.isAudioUnit {
            sheet = .audioUnit(effectInstanceID: id)
        } else {
            sheet = .effect(id: e.effectID, mode: .editRack)
        }
    }
}
