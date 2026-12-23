import Foundation
import Testing
@testable import SoniqueCore

@MainActor
@Suite struct UndoPropertyTests {
    /// Random command sequences, then undo everything → original; redo everything → final.
    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8])
    func randomEditsUndoToOriginal(seed: UInt64) throws {
        let f = try Fixture()
        var p = Project(sampleRate: f.rate, tracks: [.audio(name: "A", channels: 1), .audio(name: "B", channels: 2), .labels()])
        p.tracks[0].clips = [try f.clip(0, seconds: 4), try f.clip(6, seconds: 2, offset: 0.4)]
        p.tracks[1].clips = [try f.clip(1, seconds: 5, channels: 2)]
        p.tracks[2].labels = [Label(start: 1, end: 2, text: "x")]
        let store = ProjectStore(project: p, blocks: f.store)
        let original = store.project
        var rng = SystemRandomNumberGenerator()
        var lcg = seed
        func next(_ n: Int) -> Int {
            lcg = lcg &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            _ = rng
            return Int((lcg >> 33) % UInt64(max(n, 1)))
        }
        var clipboard: Clipboard?
        for _ in 0..<40 {
            let a = Double(next(80)) / 10, b = a + Double(next(30) + 1) / 10
            let tracks = Set(store.project.tracks.shuffled(using: &rng).prefix(next(3) + 1).map(\.id))
            store.selection = Selection(start: a, end: b, trackIDs: tracks)
            var behavior = EditBehavior()
            behavior.ripple = next(2) == 0 ? .clip : .track
            let before = store.project
            do {
                switch next(10) {
                case 0: try store.perform("Delete") { try Edit.delete(&$0, &$1, behavior: behavior) }
                case 1: clipboard = try store.perform("Cut") { try Edit.cut(&$0, &$1, behavior: behavior) }
                case 2: if let c = clipboard { try store.perform("Paste") { try Edit.paste(&$0, &$1, clipboard: c, behavior: behavior) } }
                case 3: store.perform("Split") { Edit.split(&$0, $1, behavior: behavior) }
                case 4: try store.perform("Join") { try Edit.join(&$0, $1, behavior: behavior) }
                case 5: try store.perform("Silence") { try Edit.silence(&$0, $1, behavior: behavior) }
                case 6: try store.perform("Split Delete") { try Edit.splitDelete(&$0, &$1, behavior: behavior) }
                case 7: try store.perform("Duplicate") { try Edit.duplicate(&$0, &$1, behavior: behavior) }
                case 8: store.perform("Add Label") { Edit.addLabel(&$0, &$1, start: a, end: b, text: "L") }
                default: store.perform("Move") { p, _ in Edit.moveClips(&p, ids: Set(p.tracks.flatMap(\.clips).prefix(1).map(\.id)), by: 0.25) }
                }
            } catch {
                #expect(store.project == before, "failed op must not mutate")
                continue
            }
        }
        let final = store.project
        while store.canUndo { store.undo() }
        #expect(store.project.tracks == original.tracks)
        while store.canRedo { store.redo() }
        #expect(store.project.tracks == final.tracks)
        #expect(store.history.entries.count > 1)
        // Every block reachable from history is still readable after GC.
        store.discardUndoHistory(keeping: 0)
        for t in store.project.tracks {
            for c in t.clips {
                for ch in c.channels { _ = try SequenceReader(store: f.store, sequence: ch).read(from: 0, count: Int(min(ch.length, 10))) }
            }
        }
    }
}
