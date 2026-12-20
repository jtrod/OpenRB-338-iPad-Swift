// crates/orb-engine/src/pcf/tests.rs.

import Testing
@testable import RBEngine
import RBTestKit

fileprivate typealias P = PcfDevice

fileprivate func ctx(_ tick: Int32, _ stackWord: Int32? = nil) -> BlockContext {
    BlockContext(
        tables: sharedTables, meterIndex: 0, tempo: 120_000, tick: tick, stackWord: stackWord)
}

fileprivate func block(_ x: Float) -> Block {
    Block(repeating: x, count: blockLen)
}

@Suite struct PcfTests {
    /// (`constants_decode`)
    @Test func constantsDecode() {
        #expect(KPcf.freqScale2 == 1.0 / 128.0)
        #expect(KPcf.top == 511.0)
        #expect(KPcf.slowKeep == Float(0.995))
        // the slow take is 1 - 0.995f exactly, not f32(0.005)
        #expect(Double(KPcf.slowTake) == 1.0 - Double(KPcf.slowKeep))
        #expect(KPcf.meterDecay == Float(0.92))
        #expect(P.defaults == [1, 70, 64, 40, 24, 90, 1, 0])
    }

    /// (`the_pattern_data_and_past_it`)
    @Test func thePatternDataAndPastIt() {
        func pat(_ w: UInt8) -> [UInt16] {
            let p = P.wavePattern(w)
            return [p.len, p.res]
        }
        // pattern 0: 16 steps at 16 per bar, one trigger of 120 (even: instant) on step 0
        #expect(pat(0) == [16, 16])
        #expect(P.velocity(0, 0) == 120)
        #expect(P.velocity(0, 1) == 0)
        // pattern 13: 32 steps; its odd velocities attack slowly
        #expect(pat(13) == [32, 16])
        #expect(P.velocity(13, 0) == 1)
        // pattern 53: 8 steps per bar
        #expect(P.wavePattern(53).res == 8)
        // past the 55 patterns: wave 64 reads a resolution of 0 and a length of 16, whose 16
        // steps are all 0; wave 127 reads a length of 0
        #expect(pat(64) == [16, 0])
        #expect((0..<16).allSatisfy { P.velocity(64, Int32($0)) == 0 })
        #expect(pat(127) == [0, 0])
        // the 17 waves of length 0, which fault: 55, 111 and 113..127 (112 reads a length of 120)
        let zero = (UInt8(0)..<128).filter { P.wavePattern($0).len == 0 }
        let want: [UInt8] = [55, 111] + Array(113..<128)
        #expect(zero == want)
        #expect(zero.count == 17)
        #expect(P.wavePattern(55).len == 0)
        #expect(P.wavePattern(111).len == 0)
        #expect(P.wavePattern(112).len == 120)
        // 73 waves of 55..127 have a resolution other than 8, 16 or 32 (the stale quotient)
        let stale = (UInt8(55)..<128).filter { P.quotient(0, P.wavePattern($0).res) == nil }.count
        #expect(stale == 73)
        // and every wave 0..54 has a valid resolution and length
        #expect((UInt8(0)..<55).allSatisfy {
            P.quotient(0, P.wavePattern($0).res) != nil && P.wavePattern($0).len > 0
        })
        // a wave above 127 is clamped
        #expect(pat(200) == pat(127))
        // a negative step reads no trigger
        #expect(P.velocity(0, -1) == 0)
    }

    /// (`the_step_quotient`)
    @Test func theStepQuotient() {
        #expect(P.quotient(100, 32) == 4)
        #expect(P.quotient(100, 16) == 2)
        #expect(P.quotient(100, 8) == 1)
        #expect(P.quotient(100, 0) == nil)
        #expect(P.quotient(100, 120) == nil)
        // `idiv` truncates toward zero
        #expect(P.quotient(-30, 32) == -1)
    }

    /// (`the_cutoff_smoother`)
    @Test func theCutoffSmoother() {
        let k = Smoother(b2: 0.5, a: 1.5, g: 0.25)
        // f = ((10*512)*(1/128))*0.25 = 10; (1.5*2 + 10) - 0.5*1 = 12.5
        #expect(P.smoothCutoff(k, 10, 2.0, 1.0) == 12.5)
        #expect(P.smoothCutoff(k, 0, 0.0, 0.0) == 0.0)
    }

    /// (`the_trigger_level`)
    @Test func theTriggerLevel() {
        // (120*40) >> 5 = 150
        #expect(P.triggerLevel(120, 40, 0.0) == 150.0)
        // 150 + 400 > 511: 511 - 400
        #expect(P.triggerLevel(120, 40, 400.0) == 111.0)
        // exactly 511 stays
        #expect(P.triggerLevel(120, 40, 361.0) == 150.0)
        // (1*127) >> 5 = 3
        #expect(P.triggerLevel(1, 127, 0.0) == 3.0)
    }

    /// (`the_envelope_index`)
    @Test func theEnvelopeIndex() {
        #expect(P.envIndex(-1.0) == 0)
        #expect(P.envIndex(.nan) == 0)
        #expect(P.envIndex(3.9) == 3)
        #expect(P.envIndex(511.0) == 511)
        #expect(P.envIndex(600.0) == 511)
    }

    /// (`the_envelope_step`)
    @Test func theEnvelopeStep() {
        var e = P.Envelope(e: 8.0, env: 1.0, keep: 0.5, take: 0.25)
        // E = 8*0.5 = 4; env = 1*0.5 + (4 + 2)*0.25 = 2
        #expect(e.step(0.5, 2.0) == 2.0)
        #expect(e.e == 4.0)
        // E = 2; env = 2*0.5 + (2 + 2)*0.25 = 2
        #expect(e.step(0.5, 2.0) == 2.0)
    }

    /// (`the_filter_step`)
    @Test func theFilterStep() {
        var f = P.Filter(y1: 1.0, y2: 0.5)
        // (1*2 + 0.5*1) - 0.25*0.5 = 2.375
        #expect(f.step(1.0, SIMD3(0.5, 0.25, 2.0)) == 2.375)
        #expect(f == P.Filter(y1: 2.375, y2: 1.0))
    }

    /// (`low_pass_and_band_pass_outputs`)
    @Test func lowPassAndBandPassOutputs() {
        // c = (0, 0, 1): y = x, so the low-pass passes the input and the band-pass outputs its
        // difference from the previous sample
        let tab = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: 512)
        let input: Block = (0..<blockLen).map { Float($0) }
        let env = P.Envelope(e: 0.0, env: 0.0, keep: 1.0, take: 0.0)
        var lp = input
        var e = env
        var f = P.Filter(y1: 0.0, y2: 0.0)
        P.run(&lp, tab, false, &e, &f, 1.0, 0.0)
        #expect(lp == input)
        #expect(f == P.Filter(y1: 63.0, y2: 62.0))
        var bp = input
        e = env
        f = P.Filter(y1: -5.0, y2: 0.0)
        P.run(&bp, tab, true, &e, &f, 1.0, 0.0)
        #expect(bp[0] == 5.0)
        #expect(bp[1...].allSatisfy { $0 == 1.0 })
    }

    /// (`disabled_passes_and_stands`)
    @Test func disabledPassesAndStands() {
        let p = P()
        p.live[P.ctrlEnabled] = 0
        var bus = block(0.5)
        p.process(&bus, ctx(0))
        #expect(bus == block(0.5))
        #expect(p.counter == 0)
        #expect(p.faulted() == nil)
    }

    /// (`a_zero_length_faults_once_per_block`)
    @Test func aZeroLengthFaultsOncePerBlock() {
        var p = P()
        p.live[P.ctrlWave] = 55
        var bus = block(0.5)
        p.process(&bus, ctx(0))
        #expect(p.faulted() == .pcfZeroLength(wave: 55))
        p = P()
        p.live[P.ctrlWave] = 127
        p.smooth = [3.0, 2.0]
        bus = block(0.5)
        p.process(&bus, ctx(0))
        #expect(p.faulted() == .pcfZeroLength(wave: 127))
        #expect(p.faulted() == nil)
        // the bus is untouched; the counter and `+0x84` were stored before the division
        #expect(bus == block(0.5))
        #expect(p.counter == 1)
        #expect(p.smooth == [3.0, 3.0])
        #expect(p.base == 0.0)
    }

    /// (`an_instant_trigger`)
    @Test func anInstantTrigger() {
        let p = P()
        // wave 0: step 0 at tick 0 has velocity 120 (even); amount 40 gives E = 150
        p.live[P.ctrlWave] = 0
        p.live[P.ctrlAmount] = 40
        p.live[P.ctrlFrequency] = 0
        var bus = block(0)
        p.process(&bus, ctx(0))
        let dec = pcfDecay[Int(P.defaults[P.ctrlDecay] >> 3)]
        #expect(p.curStep == 0)
        #expect(p.decay == dec)
        #expect(p.attack == 0.0)
        #expect(p.base == 0.0)
        // keep 0, take 1: the envelope is E (decayed once per group) plus the base
        var e = 150.0
        for _ in 0..<16 {
            e *= Double(dec)
        }
        #expect(p.trigger == Float(e))
        #expect(p.env == Float(e))
        // a zero input stays zero through the filter
        #expect(bus == block(0))
        #expect(p.lp == [0.0, 0.0])
        // the same step again does not retrigger: the slow factors of r = 0 keep E decaying
        var e2 = Double(p.trigger)
        p.process(&bus, ctx(47))
        for _ in 0..<16 {
            e2 *= Double(dec)
        }
        #expect(p.trigger == Float(e2))
    }

    /// (`a_stale_quotient_is_the_channel_s_stack_word`)
    @Test func aStaleQuotientIsTheChannelsStackWord() {
        // wave 30 (16 steps at 16 per bar) at tick 1000: step 20 % 16 = 4, velocity 65
        let p = P()
        p.live[P.ctrlWave] = 30
        var bus = block(0)
        p.process(&bus, ctx(1000))
        #expect(p.quotient == 20 && p.curStep == 4)
        // wave 64 (resolution 0) after the 909: the slot holds 0x1002B8B4, step 0x1002B8B4 % 16
        p.live[P.ctrlWave] = 64
        p.process(&bus, ctx(1500, 0x1002_B8B4))
        #expect(p.quotient == 0x1002_B8B4 && p.curStep == 4)
        // back to wave 30 at a tick of step 12 (velocity 58): a new step, which triggers
        p.live[P.ctrlWave] = 30
        let e = p.trigger
        p.process(&bus, ctx(12 * 48))
        #expect(p.curStep == 12)
        #expect(p.trigger != e)
        // without a stack word (one the engine cannot know) the last quotient stands: 12 % 16
        p.live[P.ctrlWave] = 64
        p.process(&bus, ctx(3000))
        #expect(p.quotient == 12 && p.curStep == 12)
        // the 808's word
        p.process(&bus, ctx(3000, 0x1002_8278))
        #expect(p.curStep == 0x1002_8278 % 16)
    }

    /// (`the_block_leaves_its_quotient_on_the_stack`)
    @Test func theBlockLeavesItsQuotientOnTheStack() {
        let p = P()
        var bus = block(0)
        // wave 30 (resolution 16) stores tick/48 at var_1C
        p.live[P.ctrlWave] = 30
        p.process(&bus, ctx(1000))
        #expect(p.stackWord(7) == 20)
        // wave 108 (resolution 0) leaves the slot as it was
        p.live[P.ctrlWave] = 108
        p.process(&bus, ctx(1000))
        #expect(p.stackWord(7) == 7)
        #expect(p.stackWord(nil) == nil)
        // disabled, the block stores nothing
        p.live[P.ctrlWave] = 30
        p.live[P.ctrlEnabled] = 0
        #expect(p.stackWord(7) == 7)
    }

    /// (`the_meter_update_and_slot_16`)
    @Test func theMeterUpdateAndSlot16() {
        let p = P()
        p.peak = 0.5
        p.meterUpdate()
        #expect(p.live[P.ctrlMeter] == 63)
        #expect(p.peak == Float(0.5 * Double(Float(0.92))))
        p.peak = 2.0
        p.meterUpdate()
        #expect(p.live[P.ctrlMeter] == 0x7F)
        p.update(ctx(0))
        #expect(p.live[P.ctrlMeter] == 0)
    }

    /// (`messages_and_controllers`)
    @Test func messagesAndControllers() {
        let p = P()
        let blk: [UInt8] = [1, 2, 3, 4, 5, 6, 0, 0]
        p.data(blk, true)
        #expect(p.pattern == blk)
        #expect(p.live == P.defaults)
        p.data(blk, false)
        #expect(p.live == blk)
        p.setParam(UInt8(P.ctrlMode), 1)
        p.setParam(UInt8(P.ctrlMeter), 9)
        #expect(p.live[P.ctrlMode] == 1)
        #expect(p.live[P.ctrlMeter] == 0)
        p.setSongMode(false)
        #expect(p.live == blk)
    }
}
