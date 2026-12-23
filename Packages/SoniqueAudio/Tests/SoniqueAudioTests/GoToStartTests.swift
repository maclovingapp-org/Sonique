import Foundation
import Testing
@testable import SoniqueAudio

/// Go to start (the strip's left lens, Home) while playing keeps playing from the start. The transport
/// state is set directly, so no audio output is started.
@MainActor
struct GoToStartTests {
    @Test func seekingToTheStartWhilePlayingKeepsPlaying() throws {
        let engine = AudioEngine(effectFactory: TestEffects.factory, observeHardware: false)
        engine.setProject(Fixture.project([Fixture.track("A")]), store: try Fixture.store())
        engine.setTransport(.playing)
        while engine.core.commands.pop() != nil {}
        engine.seek(to: 0)
        #expect(engine.transportState == .playing)
        let cmd = try #require(engine.core.commands.pop())
        #expect(cmd.kind == .seek)
        #expect(cmd.sample == 0)
        engine.setTransport(.stopped)
    }

    @Test func seekingWhileStoppedMovesTheCursor() {
        let engine = AudioEngine(effectFactory: TestEffects.factory, observeHardware: false)
        engine.cursor = 12
        engine.seek(to: 0)
        #expect(engine.transportState == .stopped)
        #expect(engine.cursor == 0)
    }
}
