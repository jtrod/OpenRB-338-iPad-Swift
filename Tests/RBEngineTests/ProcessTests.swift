// the tests of crates/orb-engine/src/process.rs. "Clones" in Rust are
// references to one object here.

import Testing
@testable import RBEngine
import RBTestKit

@Suite struct ProcessTests {
    @Test func clonesShareTheCounters() {
        let a = ProcessState()
        let b = a
        #expect(a.drumCounters == DrumCounters())
        let c = DrumCounters(snare808: 31, snare909: 2, bd808: 1, bd909: 0)
        b.setDrumCounters(c)
        #expect(a.drumCounters == c)
        // 31 + 1 wraps to 0
        #expect(a.nextSnare808() == 0)
        #expect(b.nextSnare808() == 1)
        a.bd808 = 0
        #expect(b.bd808 == 0)
    }

    @Test func clonesShareTheDelayLine() {
        let a = ProcessState()
        let b = a
        let fresh = a.delayLine
        #expect(fresh.buf.count == delayLen)
        #expect(fresh.buf.allSatisfy { $0 == 0 } && !fresh.gate)
        b.refillDelayLine()
        let l = a.delayLine
        #expect(l.buf.allSatisfy { $0.bitPattern == 0x3586_37BD } && l.gate)
        var p = DelayLine()
        p.buf[5] = 0.5
        a.setDelayLine(p)
        #expect(b.delayLine == p)
    }

    @Test func aPresetCounterAbove31IsMaskedOnTheNextHit() {
        let a = ProcessState()
        a.setDrumCounters(DrumCounters(snare808: 40))
        #expect(a.nextSnare808() == 41 & 31)
    }

    /// Swift only: two handles are the same only when they are one object.
    @Test func sameIsIdentity() {
        let a = ProcessState()
        #expect(a.same(a))
        #expect(!a.same(ProcessState()))
    }
}
