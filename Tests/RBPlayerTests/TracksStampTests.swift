// `Player.tracksStamp`, the accessor the panel's link reads each
// frame before it copies the tracks.

import Testing
import RBEngine
@testable import RBPlayer
import RBTestKit

@Suite struct TracksStampTests {
    @Test func theStampIsTheTracksGenerationAndRevision() throws {
        let (p, a) = Player.make(Tables(), kit)
        var out = [Int16](repeating: 0, count: 2 * a.callFrames)
        a.renderI16(&out)
        let s0 = p.tracksStamp()
        #expect(s0.generation == p.tracks().generation && s0.revision == p.tracks().revision)
        // a new song: the generation moves, and the stamp with it
        _ = p.send(.load(p.buildNew(samples: kit)))
        a.renderI16(&out)
        let s1 = p.tracksStamp()
        #expect(s1.generation == p.tracks().generation && s1.revision == p.tracks().revision)
        #expect(s1.generation != s0.generation)
    }
}
