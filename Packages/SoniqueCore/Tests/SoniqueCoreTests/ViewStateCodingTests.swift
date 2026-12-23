import Foundation
import Testing
@testable import SoniqueCore

/// Projects saved before the view state gained new keys still open, with defaults for what is missing.
struct ViewStateCodingTests {
    @Test func olderViewStateDecodesWithDefaults() throws {
        let json = #"{"pointsPerSecond":250,"scrollTime":3,"verticalScroll":0,"timeFormat":"seconds","snap":"off","cursor":1.5,"headerWidth":244}"#
        let v = try JSONDecoder().decode(ProjectViewState.self, from: Data(json.utf8))
        #expect(v.pointsPerSecond == 250)
        #expect(v.cursor == 1.5)
        #expect(v.headerWidth == 244)
        #expect(v.loudnessTarget == -16)
    }

    @Test func loudnessTargetRoundTrips() throws {
        var v = ProjectViewState()
        v.loudnessTarget = -23
        let back = try JSONDecoder().decode(ProjectViewState.self, from: JSONEncoder().encode(v))
        #expect(back == v)
    }
}
