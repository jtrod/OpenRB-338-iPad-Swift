// crates/orb-engine/src/comp/tests.rs.

import Testing
@testable import RBEngine
import RBTestKit

fileprivate typealias C = CompDevice

fileprivate func ctx() -> BlockContext {
    BlockContext(tables: sharedTables, meterIndex: 0, tempo: 120_000, tick: 0, stackWord: nil)
}

fileprivate func block(_ x: Float) -> Block {
    Block(repeating: x, count: blockLen)
}

/// A compressor past its update (counter 1) with X 1, offset 0 and a floor of 4. (`ramping`)
fileprivate func ramping() -> C {
    let c = C()
    c.counter = 1
    c.x = 1.0
    c.off = 0.0
    c.floor = 4.0
    return c
}

@Suite struct CompTests {
    /// (`constants_decode`)
    @Test func constantsDecode() {
        #expect(KComp.attack == Float(0.01))
        #expect(KComp.release == Float(0.9984))
        #expect(KComp.offScale == 0.99)
        #expect(KComp.c127 == Float(1.0 / 127.0))
        #expect(KComp.floorScale2 == Double(bitPattern: 0x3F00_0000_0000_0000))
        #expect(KComp.floorOffset == Double(bitPattern: 0x3F89_0000_0000_0000))
        #expect(KComp.xScale == Double(bitPattern: 0x3FD7_7000_0000_0000))
        #expect(KComp.guardValue == Float(1e-6))
    }

    /// (`the_update_parameters`)
    @Test func theUpdateParameters() {
        // amount 0: no gain factor, offset 1; threshold 0: the floor is the offset alone
        let p0 = C.params(0, 0)
        #expect(p0.x == 0.0 && p0.off == 1.0 && p0.floor == Float(25.0 / 2048.0))
        // threshold 32: floor = ((32 * f32(1/127)) * 80000) / 32768 + 0.01220703125
        let th = 32.0 * Double(KComp.c127)
        #expect(C.params(0, 32).floor == Float(th * 80000.0 / 32768.0 + 0.01220703125))
        // amount 127, threshold 32: af = 127 * f32(1/127), X = af * 2 * 0.3662109375,
        // off = 1 - af * 0.99
        let af = 127.0 * Double(KComp.c127)
        let p = C.params(127, 32)
        #expect(p.x == Float(af * 2.0 * 0.3662109375))
        #expect(p.off == Float(1.0 - af * 0.99))
    }

    /// (`attack_hold_release_floor`)
    @Test func attackHoldReleaseFloor() {
        // attack: s > env moves env by (s - env)*0.01 and reloads the hold
        var hold: UInt16 = 0
        #expect(C.envelope(1.0, 2.0, &hold, 0.0) == 1.0 + Double(Float(0.01)))
        #expect(hold == 300)
        // hold: below env, the counter runs down and env stands
        hold = 5
        #expect(C.envelope(1.0, 0.5, &hold, 0.0) == 1.0)
        #expect(hold == 4)
        // release once the hold is 0: env*0.9984f + 1e-6f
        hold = 0
        #expect(
            C.envelope(1.0, 0.5, &hold, 0.0) == Double(KComp.release) + Double(KComp.guardValue))
        #expect(hold == 0)
        // equal is not above: no attack
        hold = 0
        #expect(
            C.envelope(0.5, 0.5, &hold, 0.0)
                == 0.5 * Double(KComp.release) + Double(KComp.guardValue))
        // never below the floor
        hold = 3
        #expect(C.envelope(0.001, 0.0, &hold, 0.0122) == Double(Float(0.0122)))
    }

    /// (`the_detector`)
    @Test func theDetector() {
        #expect(C.detect(-2.0) == 2.0)
        #expect(C.detect(2.0) == 2.0)
    }

    /// (`the_gain_ramps_linearly_over_a_group`)
    @Test func theGainRampsLinearlyOverAGroup() {
        let c = ramping()
        var bus = block(1.0)
        c.process(&bus, ctx())
        // env attacks from 1 towards |1 + 1| = 2 and is floored at 4: the target is 1/4, the
        // step (1/4 - 0)/4; sample k of the first group gets the gain after k+1 steps
        #expect(Array(bus[..<5]) == [0.0625, 0.125, 0.1875, 0.25, 0.25])
        #expect(bus[4...].allSatisfy { $0 == 0.25 })
        #expect(c.gain == 0.25)
        #expect(c.env == 4.0)
        // the first group attacked (hold 300); the other 15 found 2 below the floored 4
        #expect(c.hold == 285)
        #expect(c.counter == 2)
    }

    /// (`stereo_is_linked`)
    @Test func stereoIsLinked() {
        var c = ramping()
        var l = block(1.0)
        var r = block(0.0)
        c.processStereo(&l, &r, ctx())
        // one detector, one gain for both buses
        #expect(Array(l[..<4]) == [0.0625, 0.125, 0.1875, 0.25])
        #expect(r == block(0.0))
        // the detector sums samples 1 and 3 of both: |1 + 1 + 1 + 1| = 4 > env
        c = ramping()
        c.floor = 0.0
        l = block(1.0)
        r = block(1.0)
        c.processStereo(&l, &r, ctx())
        #expect(c.hold == 300)
        var env = 1.0
        var hold: UInt16 = 0
        for _ in 0..<16 {
            env = C.envelope(env, 4.0, &hold, 0.0)
        }
        #expect(c.env == Float(env))
    }

    /// (`disabled_passes_and_stands`)
    @Test func disabledPassesAndStands() {
        let c = C()
        c.live[C.ctrlEnabled] = 0
        var bus = block(0.5)
        c.process(&bus, ctx())
        #expect(bus == block(0.5))
        #expect(c.counter == 0)
    }

    /// (`the_first_call_runs_the_update_and_fades_in`)
    @Test func theFirstCallRunsTheUpdateAndFadesIn() {
        let c = C()
        var bus = block(0.0)
        c.process(&bus, ctx())
        let p = C.params(70, 64)
        #expect(c.x == p.x && c.off == p.off && c.floor == p.floor)
        // the ctor's byte 3 (127) is the gain meter: G = 0 gives 0
        #expect(c.live[C.ctrlGainMeter] == 0)
        #expect(c.counter == 1)
    }

    /// (`the_meters`)
    @Test func theMeters() {
        let c = C()
        c.gain = 0.5
        c.peak = 0.5
        c.paramUpdate()
        #expect(c.live[C.ctrlGainMeter] == 9)
        #expect(c.live[C.ctrlPeakMeter] == 63)
        c.gain = 7.5
        c.peak = 2.0
        c.paramUpdate()
        #expect(c.live[C.ctrlGainMeter] == 127)
        #expect(c.live[C.ctrlPeakMeter] == 0x7F)
        c.update(ctx())
        #expect(Array(c.live[C.ctrlGainMeter...]) == [0, 0])
    }

    /// (`messages_and_controllers`)
    @Test func messagesAndControllers() {
        let c = C()
        let blk: [UInt8] = [1, 100, 10, 127, 0]
        c.data(blk, true)
        #expect(c.pattern == blk)
        #expect(c.live == C.defaults)
        c.data(blk, false)
        #expect(c.live == blk)
        c.setParam(UInt8(C.ctrlThreshold), 5)
        c.setParam(UInt8(C.ctrlGainMeter), 9)
        #expect(c.live == [1, 100, 5, 127, 0])
    }

    /// (`the_mono_block_leaves_the_release_factor`)
    @Test func theMonoBlockLeavesTheReleaseFactor() {
        let c = C()
        #expect(c.stackWord(5) == 0x3F7F_9724)
        c.setParam(UInt8(C.ctrlEnabled), 0)
        #expect(c.stackWord(5) == 5)
    }
}
