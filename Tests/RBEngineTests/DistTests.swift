// crates/orb-engine/src/dist/tests.rs.

import Testing
@testable import RBEngine
import RBTestKit

fileprivate typealias D = DistDevice

fileprivate func ctx() -> BlockContext {
    BlockContext(tables: sharedTables, meterIndex: 0, tempo: 120_000, tick: 0, stackWord: nil)
}

@Suite struct DistTests {
    /// (`the_shaper_interpolates_and_clamps_to_w0_and_w254`)
    @Test func theShaperInterpolatesAndClampsToW0AndW254() {
        var w = (0..<256).map { Float($0) }
        w[3] = 1.0
        w[4] = 3.0
        // a linear row gives v back
        #expect(D.shape(w, 10.25) == 10.25)
        // between W[3] = 1 and W[4] = 3: 0.5 * 2 + 1
        #expect(D.shape(w, 3.5) == 2.0)
        // the ends: below 0 → W[0], above 254 → W[254] (not W[255])
        #expect(D.shape(w, -0.5) == 0.0)
        #expect(D.shape(w, 254.0) == 254.0)
        #expect(D.shape(w, 254.5) == 254.0)
        #expect(D.shape(w, 1e9) == 254.0)
    }

    /// (`the_grid_interpolates_bilinearly`)
    @Test func theGridInterpolatesBilinearly() {
        // coordinate 0 on both axes: the corner itself
        #expect(D.grid(0, 0) == Double(distGrid[0][0]))
        // coord(127) = 127 * f32(1/127) * 3.999 = 3.99899998..: row/column 3, fraction 0.999
        // shape 0, amount 127: 0.2 + 0.999 * (0.15 - 0.2) = 0.15005
        #expect(abs(D.grid(0, 127) - 0.15005) < 1e-6, "\(D.grid(0, 127))")
        // shape 127, amount 127: rows 3 and 4 at columns 3/4 are flat (0.1, 0.08):
        // 0.1 + 0.999 * (0.08 - 0.1) = 0.08002
        #expect(abs(D.grid(127, 127) - 0.08002) < 1e-6, "\(D.grid(127, 127))")
        // shape 64, amount 0: coord = 2.0152441, 0.2 + 0.0152441 * (0.15 - 0.2) = 0.1992378
        #expect(abs(D.grid(64, 0) - 0.199_237_8) < 1e-6, "\(D.grid(64, 0))")
    }

    /// (`the_gains_smooth_by_0_9_and_0_1`)
    @Test func theGainsSmoothBy09And01() {
        // 0 * 0.9 + 2 * 0.1 = 0.2, stored as f32
        #expect(D.smooth(0.0, 2.0) == Float(0.2))
        // a gain at its target stays there: 0.9 + 0.1 rounds to exactly 1
        #expect(D.smooth(1.0, 1.0) == 1.0)
        // 10 * 0.9 + 0 = 9
        #expect(D.smooth(10.0, 0.0) == 9.0)
    }

    /// (`shape_0_is_a_hard_clip`)
    @Test func shape0IsAHardClip() {
        let t = sharedTables
        let c = ctx()
        let d = D()
        d.live = [1, 0, 0, 0]
        // amount 0: T[0] = 0, so g = 1 and th = 1
        var bus = Block(repeating: 0, count: blockLen)
        bus[0] = 0.5
        bus[1] = 3.0
        bus[2] = -2.0
        d.process(&bus, c)
        #expect(d.clip)
        #expect(Array(bus[..<3]) == [0.5, 1.0, -1.0])
        // amount 127: g = 16 * T[127] + 1 = 17, th = 1/(16 * T[90] + 1)
        d.live[D.ctrlAmount] = 127
        d.counter = 0
        let th = 1.0 / (16.0 * Double(t.level[90]) + 1.0)
        bus = Block(repeating: 0, count: blockLen)
        bus[0] = 0.001
        bus[1] = 1.0
        bus[2] = -1.0
        d.process(&bus, c)
        #expect(bus[0] == Float(17.0 * Double(Float(0.001))))
        #expect(bus[1] == Float(th))
        #expect(bus[2] == Float(-th))
    }

    /// (`the_shaper_path_reads_the_rounded_gains`)
    @Test func theShaperPathReadsTheRoundedGains() {
        let t = sharedTables
        let d = D()
        d.live = [1, 100, 64, 0]
        var bus = Block(repeating: guardValue, count: blockLen)
        d.process(&bus, ctx())
        #expect(!d.clip)
        #expect(d.row == 16)
        #expect(d.counter == 1)
        // the first call's gains are 0.1 x their targets
        #expect(d.gainIn == D.smooth(0.0, d.targetIn))
        #expect(d.targetIn == Float((Double(t.level[100]) + 0.0625) * 2048.0))
        #expect(d.targetOut == Float(D.grid(64, 100) * 5.0 / 256.0))
        let v = Double(d.gainIn) * Double(guardValue) + 128.0
        let y = D.shape(t.distShaper[16], v) * Double(d.gainOut)
        #expect(bus.allSatisfy { $0 == Float(y) })
    }

    /// (`a_disabled_distortion_leaves_the_bus_and_its_counter`)
    @Test func aDisabledDistortionLeavesTheBusAndItsCounter() {
        let d = D()
        d.live[D.ctrlEnabled] = 0
        var bus = Block(repeating: 0.25, count: blockLen)
        d.process(&bus, ctx())
        #expect(bus.allSatisfy { $0 == 0.25 })
        #expect(d.counter == 0)
    }

    /// (`msg_94_goes_live_only_in_pattern_mode`)
    @Test func msg94GoesLiveOnlyInPatternMode() {
        let d = D()
        d.data([1, 20, 30, 0], true)
        #expect(d.pattern == [1, 20, 30, 0] && d.live == D.defaults)
        d.data([0, 40, 50, 0], false)
        #expect(d.live == [0, 40, 50, 0])
        d.setParam(2, 7)
        d.setParam(3, 9)
        #expect(d.live == [0, 40, 7, 0])
    }

    /// Not in the Rust tests (no corpus song routes two channels to the distortion): one object
    /// serves every routed channel, so with two channels routed its counter and its gain
    /// smoothing advance twice per block, and the update runs every 16 calls, not blocks.
    @Test func twoRoutedChannelsAdvanceItTwicePerBlock() {
        let one = D()
        let two = D()
        one.live = [1, 100, 64, 0]
        two.live = [1, 100, 64, 0]
        for _ in 0..<8 {
            var a = Block(repeating: 0.25, count: blockLen)
            one.process(&a, ctx())
            // two channels: two calls in the same block
            var b0 = Block(repeating: 0.25, count: blockLen)
            var b1 = Block(repeating: 0.25, count: blockLen)
            two.process(&b0, ctx())
            two.process(&b1, ctx())
        }
        #expect(one.counter == 8 && two.counter == 16)
        // the gains of 16 single calls are those of 8 blocks on two channels
        let ref = D()
        ref.live = [1, 100, 64, 0]
        for _ in 0..<16 {
            var a = Block(repeating: 0.25, count: blockLen)
            ref.process(&a, ctx())
        }
        #expect(two.gainIn == ref.gainIn && two.gainOut == ref.gainOut)
        #expect(one.gainIn != two.gainIn)
        // the 17th call runs the update again: counter 16 is a multiple of 16
        two.live[D.ctrlAmount] = 20
        var c = Block(repeating: 0.25, count: blockLen)
        two.process(&c, ctx())
        #expect(two.targetIn == Float((Double(sharedTables.level[20]) + 0.0625) * 2048.0))
    }

    /// (`amount_and_shape_above_127_are_clamped`)
    @Test func amountAndShapeAbove127AreClamped() {
        for v: UInt8 in [128, 255] {
            let d = D()
            d.setParam(UInt8(D.ctrlAmount), v)
            d.setParam(UInt8(D.ctrlShape), v)
            #expect(d.live == [1, 127, 127, 0])
            d.data([1, v, v, 0], false)
            #expect(d.pattern == [1, 127, 127, 0] && d.live == [1, 127, 127, 0])
            // the update and the block index the grid, T and W without a trap
            var bus = Block(repeating: 0.5, count: blockLen)
            d.process(&bus, ctx())
            #expect(d.row == 31)
            #expect(d.targetOut == Float(D.grid(127, 127) * 5.0 / 256.0))
        }
    }
}
