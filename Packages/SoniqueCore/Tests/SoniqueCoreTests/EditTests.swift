import Foundation
import Testing
@testable import SoniqueCore

/// Test fixture: a store and helpers to build and render simple projects.
struct Fixture {
    let store: BlockStore
    let rate = 1000.0

    init() throws { store = try BlockStore.temporary() }

    /// A clip whose sample values encode their source index (value = offset + i/1e6).
    func clip(_ start: Double, seconds: Double, offset: Float = 0.1, channels: Int = 1) throws -> Clip {
        let n = Int(seconds * rate)
        let data = (0..<n).map { offset + Float($0) * 1e-6 }
        let seq = try store.writeSequence(data)
        return Clip(name: "c", start: start, sampleRate: rate, channels: Array(repeating: seq, count: channels))
    }

    /// Renders a track to timeline samples (topmost clip wins, no gain), for comparisons.
    func render(_ t: Track, from: Double = 0, seconds: Double) throws -> [Float] {
        let n = Int((seconds * rate).rounded())
        var out = [Float](repeating: 0, count: n)
        for c in t.clips {
            let reader = SequenceReader(store: store, sequence: c.channels[0])
            let f0 = Int(((c.start - from) * rate).rounded())
            let len = Int(c.visibleSourceLength)
            let data = try reader.read(from: c.trimStart, count: len)
            for i in 0..<len where f0 + i >= 0 && f0 + i < n { out[f0 + i] = data[i] }
        }
        return out
    }
}

@Suite struct EditTests {
    @Test func deleteInsideClipClosesGap() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1)])
        p.tracks[0].clips = [try f.clip(1, seconds: 4)]
        let before = try f.render(p.tracks[0], seconds: 6)
        var s = Selection(start: 2, end: 3, trackIDs: [p.tracks[0].id])
        try Edit.delete(&p, &s, behavior: EditBehavior())
        #expect(p.tracks[0].clips.count == 1)
        #expect(abs(p.tracks[0].clips[0].duration - 3) < 1e-9)
        let after = try f.render(p.tracks[0], seconds: 6)
        #expect(Array(after[1000..<2000]) == Array(before[1000..<2000]))
        #expect(Array(after[2000..<4000]) == Array(before[3000..<5000]))
        #expect(s.isCursor && s.start == 2)
    }

    @Test func rippleModesMoveLaterClips() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1)])
        p.tracks[0].clips = [try f.clip(0, seconds: 2), try f.clip(5, seconds: 1, offset: 0.3)]
        var q = p
        var s = Selection(start: 1, end: 1.5, trackIDs: [p.tracks[0].id])
        var s2 = s
        try Edit.delete(&p, &s, behavior: EditBehavior.v111)
        #expect(p.tracks[0].clips[1].start == 5)
        var b = EditBehavior()
        b.ripple = .track
        try Edit.delete(&q, &s2, behavior: b)
        #expect(abs(q.tracks[0].clips[1].start - 4.5) < 1e-9)
    }

    @Test func cutPasteRoundTrip() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1)])
        p.tracks[0].clips = [try f.clip(0, seconds: 5)]
        let before = try f.render(p.tracks[0], seconds: 5)
        var s = Selection(start: 1, end: 2, trackIDs: [p.tracks[0].id])
        let cb = try Edit.cut(&p, &s, behavior: EditBehavior())
        try Edit.paste(&p, &s, clipboard: cb, behavior: EditBehavior())
        let after = try f.render(p.tracks[0], seconds: 5)
        #expect(after == before)
        #expect(s.start == 1 && s.end == 2)
    }

    @Test func splitThenJoinIsIdentity() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1)])
        p.tracks[0].clips = [try f.clip(0.5, seconds: 3)]
        let before = try f.render(p.tracks[0], seconds: 4)
        let s = Selection(start: 1, end: 2, trackIDs: [p.tracks[0].id])
        Edit.split(&p, s, behavior: EditBehavior())
        #expect(p.tracks[0].clips.count == 3)
        #expect(try f.render(p.tracks[0], seconds: 4) == before)
        var all = s
        all.setRange(0, 4)
        try Edit.join(&p, all, behavior: EditBehavior())
        #expect(p.tracks[0].clips.count == 1)
        #expect(try f.render(p.tracks[0], seconds: 4) == before)
    }

    @Test func joinFillsGapsWithSilence() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1)])
        p.tracks[0].clips = [try f.clip(0, seconds: 1), try f.clip(2, seconds: 1, offset: 0.5)]
        let before = try f.render(p.tracks[0], seconds: 3)
        try Edit.join(&p, Selection(start: 0, end: 3, trackIDs: [p.tracks[0].id]), behavior: EditBehavior())
        #expect(p.tracks[0].clips.count == 1)
        #expect(abs(p.tracks[0].clips[0].duration - 3) < 1e-9)
        #expect(try f.render(p.tracks[0], seconds: 3) == before)
    }

    @Test func silenceAndTrim() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1)])
        p.tracks[0].clips = [try f.clip(0, seconds: 3)]
        let s = Selection(start: 1, end: 2, trackIDs: [p.tracks[0].id])
        try Edit.silence(&p, s, behavior: EditBehavior())
        let out = try f.render(p.tracks[0], seconds: 3)
        #expect(out[1500] == 0 && out[500] != 0 && out[2500] != 0)
        try Edit.trimToSelection(&p, s, behavior: EditBehavior())
        #expect(p.tracks[0].clips[0].start == 1 && abs(p.tracks[0].clips[0].duration - 1) < 1e-9)
        // Trimmed audio is recoverable by extending the clip back.
        Edit.updateClip(&p, id: p.tracks[0].clips[0].id) { Edit.trimClipStart(&$0, to: 0) }
        #expect(p.tracks[0].clips[0].start == 0)
        #expect(try f.render(p.tracks[0], seconds: 1)[500] != 0)
    }

    @Test func splitDeleteLeavesGap() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1)])
        p.tracks[0].clips = [try f.clip(0, seconds: 3)]
        var s = Selection(start: 1, end: 2, trackIDs: [p.tracks[0].id])
        try Edit.splitDelete(&p, &s, behavior: EditBehavior())
        let clips = p.tracks[0].sortedClips
        #expect(clips.count == 2)
        #expect(abs(clips[1].start - 2) < 1e-9)
    }

    @Test func pasteCreatesTracksAndAdaptsChannels() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "Stereo", channels: 2), .audio(name: "Mono", channels: 1)])
        p.tracks[0].clips = [try f.clip(0, seconds: 2, channels: 2)]
        p.tracks[1].clips = [try f.clip(0, seconds: 2)]
        var s = Selection(start: 0, end: 1, trackIDs: [p.tracks[0].id, p.tracks[1].id])
        let cb = try Edit.copy(p, s)
        #expect(cb.items.count == 2)
        // Paste into one mono track: second item creates a new track.
        s = Selection(start: 5, end: 5, trackIDs: [p.tracks[1].id])
        try Edit.paste(&p, &s, clipboard: cb, behavior: EditBehavior())
        #expect(p.tracks.count == 3)
        #expect(p.tracks[1].clips.allSatisfy { $0.channelCount == 1 })
    }

    @Test func labelsFollowRippleDelete() throws {
        var p = Project(sampleRate: 1000, tracks: [.labels()])
        p.tracks[0].labels = [Label(start: 0.5, text: "a"), Label(start: 1, end: 3, text: "b"), Label(start: 5, text: "c")]
        var s = Selection(start: 2, end: 4, trackIDs: [p.tracks[0].id])
        var b = EditBehavior()
        b.ripple = .track
        try Edit.delete(&p, &s, behavior: b)
        let l = p.tracks[0].labels
        #expect(l.count == 3)
        #expect(l[1].start == 1 && l[1].end == 2)
        #expect(l[2].start == 3)
    }

    @Test func stereoSplitAndMakeStereoRoundTrip() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "S", channels: 2)])
        var c = try f.clip(1, seconds: 2)
        c.channels = [c.channels[0], try f.store.writeSequence((0..<2000).map { Float($0) * -1e-6 - 0.2 })]
        p.tracks[0].clips = [c]
        try Edit.splitStereo(&p, id: p.tracks[0].id, panned: true)
        #expect(p.tracks.count == 2 && p.tracks[0].pan == -1)
        try Edit.makeStereo(&p, leftID: p.tracks[0].id, rightID: p.tracks[1].id)
        #expect(p.tracks.count == 1 && p.tracks[0].channelCount == 2)
        let r = SequenceReader(store: f.store, sequence: p.tracks[0].clips[0].channels[1])
        #expect(try r.read(from: 10, count: 1)[0] == -0.2 - 10e-6)
    }

    @Test func alignTogether() throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1), .audio(name: "B", channels: 1)])
        p.tracks[0].clips = [try f.clip(1, seconds: 1)]
        p.tracks[1].clips = [try f.clip(3, seconds: 1)]
        var s = Selection(start: 0, end: 0, trackIDs: Set(p.tracks.map(\.id)))
        Edit.align(&p, &s, .together, moveSelection: false)
        #expect(p.tracks[1].startTime == 1)
        Edit.align(&p, &s, .endToEnd, moveSelection: false)
        #expect(p.tracks[1].startTime == 2)
    }

    @Test func silenceDetectionFindsGap() throws {
        let f = try Fixture()
        var data = [Float](repeating: 0.5, count: 5000)
        for i in 2000..<3000 { data[i] = 0 }
        let seq = try f.store.writeSequence(data)
        let c = Clip(name: "x", start: 0, sampleRate: f.rate, channels: [seq])
        let r = SilenceDetection.silentRanges(in: c, store: f.store, thresholdDB: -40, minDuration: 0.5)
        #expect(r.count == 1)
        #expect(abs((r.first?.start ?? 0) - 2) < 0.3 && abs((r.first?.end ?? 0) - 3) < 0.3)
    }
}

@Suite struct ClipRenderTests {
    func sine(_ hz: Double, rate: Double, seconds: Double) -> [Float] {
        (0..<Int(rate * seconds)).map { Float(0.5 * sin(2 * .pi * hz * Double($0) / rate)) }
    }

    func zeroCrossingHz(_ x: [Float], rate: Double) -> Double {
        var n = 0
        for i in 1..<x.count where (x[i - 1] < 0) != (x[i] < 0) { n += 1 }
        return Double(n) / 2 / (Double(x.count) / rate)
    }

    @Test func speedDoublesPitchAndHalvesLength() throws {
        let store = try BlockStore.temporary()
        var clip = Clip(name: "s", start: 0, sampleRate: 48_000, channels: [try store.writeSequence(sine(440, rate: 48_000, seconds: 2))])
        clip.speed = 2
        let cache = try ClipRenderer.render(clip, projectRate: 48_000, store: store)
        #expect(cache.channels[0].length == 48_000)
        let out = try SequenceReader(store: store, sequence: cache.channels[0]).readAll()
        #expect(abs(zeroCrossingHz(Array(out[2000..<46_000]), rate: 48_000) - 880) < 10)
        clip.renderCache = cache
        #expect(clip.hasValidCache(projectRate: 48_000))
    }

    @Test func stretchKeepsPitchAndDoublesLength() throws {
        let store = try BlockStore.temporary()
        var clip = Clip(name: "s", start: 0, sampleRate: 44_100, channels: [try store.writeSequence(sine(300, rate: 44_100, seconds: 1))])
        clip.stretch = 2
        let cache = try ClipRenderer.render(clip, projectRate: 48_000, store: store)
        #expect(cache.channels[0].length == ClipRenderer.expectedFrames(clip, projectRate: 48_000))
        #expect(abs(Double(cache.channels[0].length) - 96_000) < 2)
        let out = try SequenceReader(store: store, sequence: cache.channels[0]).readAll()
        #expect(abs(zeroCrossingHz(Array(out[10_000..<86_000]), rate: 48_000) - 300) < 6)
    }
}

extension EditBehavior {
    /// The defaults of 1.1.1 (clip ripple, no sync), which existing users keep.
    static var v111: EditBehavior {
        var b = EditBehavior()
        b.ripple = .clip
        b.syncLock = false
        return b
    }
}

@Suite struct DeleteDefaultsTests {
    /// New installs: Delete removes the stretch of time from every track, so nothing drifts (UX rebuild §1.6).
    @Test func deleteRemovesTimeFromEveryTrackByDefault() throws {
        let f = try Fixture()
        var a = Track.audio(name: "Host", channels: 1)
        a.clips = [try f.clip(0, seconds: 4)]
        var b = Track.audio(name: "Guest", channels: 1)
        b.clips = [try f.clip(0, seconds: 2), try f.clip(3, seconds: 1)]
        var p = Project(sampleRate: f.rate, tracks: [a, b])
        var s = Selection(start: 1, end: 1.5, trackIDs: [a.id])
        try Edit.delete(&p, &s, behavior: EditBehavior())
        #expect(abs(p.tracks[0].endTime - 3.5) < 1e-9)
        #expect(p.tracks[1].clips.contains { abs($0.start - 2.5) < 1e-9 }, "Guest's later clip moved earlier too")
    }

    /// With groups made, only the group moves together.
    @Test func groupsLimitWhatMoves() throws {
        let f = try Fixture()
        var a = Track.audio(name: "Host", channels: 1)
        a.clips = [try f.clip(0, seconds: 4)]
        a.syncLockGroup = UUID()
        var b = Track.audio(name: "Music", channels: 1)
        b.clips = [try f.clip(3, seconds: 1)]
        var p = Project(sampleRate: f.rate, tracks: [a, b])
        var s = Selection(start: 1, end: 1.5, trackIDs: [a.id])
        try Edit.delete(&p, &s, behavior: EditBehavior())
        #expect(p.tracks[1].clips[0].start == 3)
    }
}
