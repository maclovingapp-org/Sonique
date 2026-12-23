import Foundation
import Testing
@testable import SoniqueCore

@Suite struct EditProtectionTests {
    @Test func trackLockProtectsAudioAcrossEditingCommands() throws {
        let f = try Fixture()
        var track = Track.audio(name: "Locked", channels: 1)
        track.clips = [try f.clip(0, seconds: 2), try f.clip(3, seconds: 1)]
        track.isLocked = true
        var p = Project(sampleRate: f.rate, tracks: [track])
        var s = Selection(start: 0.5, end: 3.5, trackIDs: [track.id])
        let b = EditBehavior()
        Edit.split(&p, s, behavior: b)
        try Edit.join(&p, s, behavior: b)
        #expect(throws: EditError.noAudioInSelection) { try Edit.silence(&p, s, behavior: b) }
        try Edit.trimToSelection(&p, s, behavior: b)
        Edit.insertTime(&p, at: 1, duration: 2, trackIndices: [0])
        Edit.moveClips(&p, ids: Set(track.clips.map(\.id)), by: 2)
        Edit.updateClip(&p, id: track.clips[0].id) { $0.gainDB = -12 }
        try Edit.rippleDeleteAllTracks(&p, &s)
        Edit.removeTracks(&p, ids: [track.id])
        #expect(p.tracks == [track])
        p.tracks[0].isLocked = false
        s.setRange(0.5, 1)
        Edit.split(&p, s, behavior: b)
        #expect(p.tracks[0].clips.count == 4)
    }

    @Test func clipLockKeepsLaterClipsInPlaceDuringRippleEdits() throws {
        let f = try Fixture()
        var t = Track.audio(name: "Audio", channels: 1)
        var locked = try f.clip(3, seconds: 1)
        locked.isLocked = true
        t.clips = [try f.clip(0, seconds: 2), locked]
        var p = Project(sampleRate: f.rate, tracks: [t])
        Edit.deleteRange(&p, range: TimeRange(0.5, 1), trackIndices: [0], ripple: .track)
        Edit.insertTime(&p, at: 0.5, duration: 2, trackIndices: [0])
        Edit.updateClip(&p, id: locked.id) { $0.start = 9 }
        #expect(p.tracks[0].clips.first(where: { $0.id == locked.id }) == locked)
        Edit.updateClip(&p, id: locked.id) { $0.isLocked = false }
        Edit.moveClips(&p, ids: [locked.id], by: 1)
        #expect(p.tracks[0].clips.first(where: { $0.id == locked.id })?.start == 4)
    }

    @Test(arguments: [true, false]) func pastePreservesLockedDestinationsAndStereoChannels(locked: Bool) throws {
        let f = try Fixture()
        var source = Track.audio(name: "Stereo", channels: 2)
        source.clips = [try f.clip(0, seconds: 1, channels: 2)]
        let sourceProject = Project(sampleRate: f.rate, tracks: [source])
        let clipboard = try Edit.copy(sourceProject, Selection(start: 0, end: 1, trackIDs: [source.id]))
        var destination = Track.audio(name: "Existing mono", channels: 1)
        destination.clips = [try f.clip(0, seconds: 2)]
        destination.isLocked = locked
        var p = Project(sampleRate: f.rate, tracks: [destination])
        var selection = Selection(start: 0, end: 1, trackIDs: [destination.id])
        try Edit.paste(&p, &selection, clipboard: clipboard, behavior: EditBehavior.v111)
        #expect(p.tracks.count == 2)
        #expect(p.tracks[0] == destination)
        #expect(p.tracks[1].channelCount == 2)
        #expect(p.tracks[1].clips[0].channels == source.clips[0].channels)
        #expect(selection.trackIDs == [p.tracks[1].id])
    }

    @Test func clipMovesRespectLocksAndWidenMonoDestinationsWithoutLosingChannels() throws {
        let f = try Fixture()
        var source = Track.audio(name: "Stereo", channels: 2)
        source.clips = [try f.clip(0, seconds: 2, channels: 2), try f.clip(1, seconds: 1, channels: 2)]
        var destination = Track.audio(name: "Destination", channels: 2)
        destination.isLocked = true
        var p = Project(sampleRate: f.rate, tracks: [source, destination])
        Edit.moveClips(&p, ids: [source.clips[0].id], by: 1, trackOffset: 1)
        #expect(p.tracks[0] == source && p.tracks[1] == destination)
        p.tracks[1].isLocked = false
        p.tracks[1].channelCount = 1
        Edit.moveClips(&p, ids: [source.clips[0].id], by: 1, trackOffset: 1)
        #expect(p.tracks[0].clips == [source.clips[1]])
        #expect(p.tracks[1].channelCount == 2)
        #expect(p.tracks[1].clips[0].channels == source.clips[0].channels)
        #expect(p.tracks[1].clips[0].start == 1)
    }

    @Test func pastingSeveralSyncedTracksInsertsTimeOnlyOnce() throws {
        let f = try Fixture()
        let group = UUID()
        var a = Track.audio(name: "A", channels: 1)
        var b = Track.audio(name: "B", channels: 1)
        a.clips = [try f.clip(0, seconds: 4)]
        b.clips = [try f.clip(0, seconds: 4, offset: 0.2)]
        a.syncLockGroup = group; b.syncLockGroup = group
        var p = Project(sampleRate: f.rate, tracks: [a, b])
        let ids: Set<TrackID> = [a.id, b.id]
        let clipboard = try Edit.copy(p, Selection(start: 0, end: 1, trackIDs: ids))
        var selection = Selection(start: 2, end: 2.5, trackIDs: ids)
        var behavior = EditBehavior()
        behavior.syncLock = true; behavior.pasteInserts = true
        try Edit.paste(&p, &selection, clipboard: clipboard, behavior: behavior)
        #expect(p.tracks.allSatisfy { abs($0.endTime - 4.5) < 0.0001 })
        for t in p.tracks {
            #expect(t.clips.contains { $0.start == 2 && $0.duration == 1 })
        }
    }

    /// The clip context menu's Delete, Duplicate and the Delete key on a clip selection go through these
    /// lock-aware edits (T-04): a locked clip, or any clip on a locked track, is never changed.
    @Test func objectEditsRespectClipAndTrackLocks() throws {
        let f = try Fixture()
        var a = Track.audio(name: "A", channels: 1)
        var lockedClip = try f.clip(0, seconds: 1)
        lockedClip.isLocked = true
        let free = try f.clip(2, seconds: 1)
        a.clips = [lockedClip, free]
        var b = Track.audio(name: "B", channels: 1)
        b.clips = [try f.clip(0, seconds: 1)]
        b.isLocked = true
        var p = Project(sampleRate: f.rate, tracks: [a, b])
        let all: Set<ClipID> = [lockedClip.id, free.id, b.clips[0].id]
        #expect(Edit.editableClipIDs(p, all) == [free.id])
        let copies = Edit.duplicateClips(&p, ids: all, pushLater: true)
        #expect(copies.count == 1)
        #expect(p.tracks[0].clips.contains { $0.start == 3 && $0.duration == 1 })
        #expect(p.tracks[1] == b)
        #expect(Edit.deleteClips(&p, ids: all) == 1)
        #expect(p.tracks[0].clips.contains { $0.id == lockedClip.id })
        #expect(p.tracks[1] == b)
    }

    /// Deleting selected clips removes those clips only, never the time between them (T-01).
    @Test func deletingClipsNeverRemovesTimeBetweenThem() throws {
        let f = try Fixture()
        var a = Track.audio(name: "A", channels: 1)
        a.clips = [try f.clip(0, seconds: 1), try f.clip(1.5, seconds: 1), try f.clip(3, seconds: 1)]
        var p = Project(sampleRate: f.rate, tracks: [a])
        Edit.deleteClips(&p, ids: [a.clips[0].id, a.clips[2].id])
        #expect(p.tracks[0].clips == [a.clips[1]])
        let c = try Edit.copyClips(Project(sampleRate: f.rate, tracks: [a]), ids: [a.clips[1].id, a.clips[2].id])
        #expect(c.items.count == 1 && c.items[0].clips.map(\.start) == [0, 1.5])
        #expect(abs(c.duration - 2.5) < 1e-9)
    }

    /// The Trim tool trims only clips its range touches; other clips stay whole (T-05).
    @Test func trimToolLeavesUntouchedClipsAlone() throws {
        let f = try Fixture()
        var a = Track.audio(name: "A", channels: 1)
        var locked = try f.clip(5, seconds: 1)
        locked.isLocked = true
        a.clips = [try f.clip(0, seconds: 2), try f.clip(3, seconds: 1), locked]
        var p = Project(sampleRate: f.rate, tracks: [a])
        #expect(Edit.trimClipsTouching(&p, range: TimeRange(0.5, 1.5), trackIDs: [a.id]) == 1)
        #expect(p.tracks[0].clips.count == 3)
        #expect(p.tracks[0].clips.contains { $0.start == 0.5 && abs($0.duration - 1) < 1e-9 })
        #expect(p.tracks[0].clips.contains { $0.start == 3 && $0.duration == 1 })
        #expect(p.tracks[0].clips.contains { $0 == locked })
        #expect(Edit.trimClipsTouching(&p, range: TimeRange(0.5, 0.5), trackIDs: [a.id]) == 0)
    }
}
