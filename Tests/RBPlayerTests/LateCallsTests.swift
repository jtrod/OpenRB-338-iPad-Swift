// the render calls that take longer than their frames
// last at 44.1 kHz are counted in the snapshot (`lateCalls`). Not a Rust test: the Rust app
// counts its overruns in its own render function.

import Testing
@testable import RBEngine
@testable import RBPlayer
import RBTestKit

/// A test clock: each reading is the last one plus `fakeStep` ticks.
nonisolated(unsafe) private var fakeNow: UInt64 = 0
nonisolated(unsafe) private var fakeStep: UInt64 = 0

private func fakeClock() -> UInt64 {
    fakeNow &+= fakeStep
    return fakeNow
}

@Suite(.serialized) struct LateCallsTests {
    @Test func aSlowRenderCallCountsOne() throws {
        let (p, a) = Player.make(Tables(), kit)
        a.clock = fakeClock
        var out = [Int16](repeating: 0, count: 2 * 512)
        // no time passes: not late
        fakeStep = 0
        a.renderI16(&out)
        a.renderI16(&out)
        // one call reads the clock twice: a step of 20 ms is late for 512 frames (11.6 ms)
        let ticksPerMs = 1_000_000 * a.timebase.denom / a.timebase.numer
        fakeStep = 20 * ticksPerMs
        a.renderI16(&out)
        // 5 ms is not late
        fakeStep = 5 * ticksPerMs
        a.renderI16(&out)
        // the count reaches the snapshot at the next engine call
        fakeStep = 0
        var left = 2 * a.callFrames
        while left > 0 {
            a.renderI16(&out)
            left -= 512
        }
        #expect(a.lateCalls == 1)
        #expect(a.lastSnapshot.lateCalls == 1)
        #expect(p.snapshot().lateCalls == 1)
    }
}
