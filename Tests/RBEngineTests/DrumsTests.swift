// crates/orb-engine/src/drums/tests.rs.
//
// The voice classes against block outputs computed by hand (task-024, AC #2). The gains are
// powers of two and the samples small integers, so every expected value is exact.

import Foundation
import Testing
@testable import RBEngine
import RBTestKit

/// (drums tests `sample`)
fileprivate func drumSample(_ audio: [Int16]) -> Sample? {
    Sample(audio: audio)
}

/// The trigger gain that gives the voice gain `g` (`g = f32(gain * 2^-15)`). (`gain`)
fileprivate func drumGain(_ g: Float) -> Float {
    g * 32768.0
}

/// `x^n` in Float, exact for the powers of two of these tests (Rust's `powi`).
fileprivate func powi(_ x: Float, _ n: Int) -> Float {
    Float(pow(Double(x), Double(n)))
}

fileprivate func powi(_ x: Double, _ n: Int) -> Double {
    pow(x, Double(n))
}

fileprivate func block(_ v: Float) -> Block {
    Block(repeating: v, count: blockLen)
}

@Suite struct DrumsTests {
    /// (`simple_decays_per_pair_and_ends_below_3e_8`)
    @Test func simpleDecaysPerPairAndEndsBelow3e8() {
        var v = SimpleVoice()
        v.trigger(drumSample([Int16](repeating: 1024, count: 200)), drumGain(1.0), 0.5, 0)
        #expect(v.v.g == 1.0 && v.v.left == 200 && v.v.active)
        var out = block(0)
        v.process(&out)
        for k in 0..<32 {
            // pair k plays at 0.5^k
            let want = 1024.0 * powi(Float(0.5), k)
            #expect(out[2 * k] == want && out[2 * k + 1] == want, "pair \(k)")
        }
        // g = 2^-32 after the block, below 3e-8: the voice ends
        #expect(v.v.g == powi(Float(2), -32))
        #expect(!v.v.active)
    }

    /// (`simple_adds_into_the_bus_and_holds`)
    @Test func simpleAddsIntoTheBusAndHolds() {
        var v = SimpleVoice()
        let s: [Int16] = (0..<400).map { $0 % 2 == 0 ? 100 : -200 }
        v.trigger(drumSample(s), drumGain(0.5), 0.5, 2)
        var out = block(1)
        // two held blocks at 0.5, then the decay
        for b in 0..<2 {
            out = block(1)
            v.process(&out)
            #expect(out[0] == 51.0 && out[1] == -99.0 && out[63] == -99.0, "block \(b)")
            #expect(v.v.hold == UInt32(1 - b))
        }
        out = block(1)
        v.process(&out)
        #expect(Array(out[0..<4]) == [51.0, -99.0, 26.0, -49.0])
        #expect(v.v.g == 0.5 * powi(Float(0.5), 32))
    }

    /// (`simple_ends_with_its_sample_and_reads_the_padding`)
    @Test func simpleEndsWithItsSampleAndReadsThePadding() {
        var v = SimpleVoice()
        v.trigger(drumSample([Int16](repeating: 8, count: 100)), drumGain(1.0), 1.0, 0)
        var out = block(0)
        v.process(&out)
        #expect(v.v.left == 36 && v.v.active && v.v.pos == 64)
        out = block(0)
        v.process(&out)
        // frames 64..100 play, 100..128 are the zero padding; then the voice ends
        #expect(out[35] == 8.0 && out[36] == 0.0 && out[63] == 0.0)
        #expect(v.v.left == -28 && !v.v.active)
        // an inactive voice adds nothing
        out = block(3)
        v.process(&out)
        #expect(out == block(3))
    }

    /// (`simple_retrigger_restarts_and_silence_clears_the_gain`)
    @Test func simpleRetriggerRestartsAndSilenceClearsTheGain() {
        var v = SimpleVoice()
        let s = drumSample([Int16](repeating: 1, count: 300))
        v.trigger(s, drumGain(1.0), 1.0, 0)
        var out = block(0)
        v.process(&out)
        // a trigger without a sample keeps the last one
        v.trigger(nil, drumGain(2.0), 1.0, 0)
        #expect(v.v.pos == 0 && v.v.left == 300 && v.v.g == 2.0)
        v.silence()
        #expect(!v.v.active && v.v.g == 0.0)
    }

    /// (`filter_is_a_one_pole_low_pass`)
    @Test func filterIsAOnePoleLowPass() {
        var v = FilterVoice()
        var imp = [Int16](repeating: 0, count: 200)
        imp[0] = 1024
        v.y = 5.0
        v.trigger(drumSample(imp), drumGain(1.0), 1.0, 0, 0.5)
        // the trigger clears y
        #expect(v.y == 0.0 && v.c == 0.5)
        var out = block(0)
        v.process(&out)
        for (i, o) in out.enumerated() {
            #expect(o == 1024.0 * powi(Float(0.5), i), "sample \(i)")
        }
        // y after the block: 1024 * 2^-63, stored as f32
        #expect(v.y == powi(Float(2), -53))
    }

    /// (`filter_keeps_y_unrounded_within_the_block`)
    @Test func filterKeepsYUnroundedWithinTheBlock() {
        // c = 0.5, g = 1, m = 1 and the input 1 at sample 0, 1024 at 30, -512 at 31: y_n = 2^-n
        // except y_30 = 1024 + 2^-30 (41 binary digits, output as f32 1024) and y_31 = 2^-31. A y
        // rounded to f32 at sample 30 would make y_31 = 0.
        var s = [Int16](repeating: 0, count: 200)
        s[0] = 1
        s[30] = 1024
        s[31] = -512
        var v = FilterVoice()
        v.trigger(drumSample(s), drumGain(1.0), 1.0, 0, 0.5)
        var out = block(0)
        v.process(&out)
        for (n, o) in out.enumerated() {
            let want: Float = n == 30 ? 1024.0 : powi(Float(2), -n)
            #expect(o == want, "sample \(n)")
        }
        #expect(v.y == powi(Float(2), -63) && v.v.g == 1.0)
    }

    /// (`filter_with_a_decaying_gain_matches_its_closed_form`)
    @Test func filterWithADecayingGainMatchesItsClosedForm() {
        // c = 0.5, s = 1, g = 1 halving per pair (m = 0.5): sample j enters at 2^-(j/2) and halves
        // per sample, so y_n = sum over j = 0...n of 2^-((n - j) + j/2), exact in f64.
        var v = FilterVoice()
        v.trigger(drumSample([Int16](repeating: 1, count: 200)), drumGain(1.0), 0.5, 0, 0.5)
        var out = block(0)
        v.process(&out)
        let y = { (n: Int) -> Double in (0...n).map { j in powi(2.0, -((n - j) + j / 2)) }.reduce(0, +) }
        // the first ones by hand: 1, 1.5, then at g = 0.5: 0.75 + 0.5, 0.625 + 0.5
        #expect([y(0), y(1), y(2), y(3)] == [1.0, 1.5, 1.25, 1.125])
        for (n, o) in out.enumerated() {
            #expect(o == Float(y(n)), "sample \(n)")
        }
        #expect(v.y == Float(y(63)) && v.v.g == powi(Float(2), -32))
    }

    /// Not in the Rust tests (the scenario "Two voices on one bus" of drum-voices): two voices
    /// in one block add into the bus in order, each sum rounded to f32 as it is stored. With A's
    /// term 3(1 + 2^-23) and B's 3 * 2^-24 the rounded sums give 3 + 3 * 2^-22 (A then B); B
    /// then A, or both terms summed before one rounding, give 3 + 2^-21.
    @Test func twoVoicesOnOneBus() {
        let three = [Int16](repeating: 3, count: 200)
        let gA: Float = 1 + 0x1p-23
        let gB: Float = 0x1p-24
        let (a, b) = (3 * Double(gA), 3 * Double(gB))
        let inOrder = Float(Double(Float(0 + a)) + b)
        #expect(inOrder == 3 + 3 * 0x1p-22)
        #expect(inOrder != Float(Double(Float(0 + b)) + a))
        #expect(inOrder != Float(a + b))
        var va = SimpleVoice()
        var vb = SimpleVoice()
        va.trigger(drumSample(three), drumGain(gA), 1.0, 0)
        vb.trigger(drumSample(three), drumGain(gB), 1.0, 0)
        #expect(va.v.g == gA && vb.v.g == gB)
        var out = block(0)
        out.withUnsafeMutableBufferPointer { o in
            va.process(o)
            vb.process(o)
        }
        #expect(out == block(inOrder))
    }

    /// (`dual_mixes_two_samples_and_decays_only_the_second`)
    @Test func dualMixesTwoSamplesAndDecaysOnlyTheSecond() {
        var v = DualVoice()
        v.trigger(
            drumSample([Int16](repeating: 1000, count: 100)), drumGain(0.5), 0.5, 0,
            drumSample([Int16](repeating: 2000, count: 70)), 0.25)
        // the shorter sample's length
        #expect(v.v.left == 70 && v.v.g == 0.5 && v.g2 == 0.25)
        var out = block(0)
        v.process(&out)
        // 0.5 * (1000 + 2000 * 0.25 * 0.5^k)
        #expect(out[0] == 750.0 && out[1] == 750.0)
        #expect(out[2] == 625.0 && out[3] == 625.0)
        #expect(out[63] == Float(0.5 * (1000.0 + 500.0 * powi(0.5, 31))))
        #expect(v.v.g == 0.5 && v.g2 == 0.25 * powi(Float(0.5), 32))
        #expect(v.v.left == 6 && v.v.active && v.bPos == 64)
        out = block(0)
        v.process(&out)
        // B (70 frames) ends at 6; A plays on to 36; both padded with zeros
        #expect([out[5], out[6], out[35], out[36]] == [500.0, 500.0, 500.0, 0.0])
        #expect(!v.v.active)
    }

    /// (`dual_ends_at_once_when_g1_is_below_3e_8`)
    @Test func dualEndsAtOnceWhenG1IsBelow3e8() {
        var v = DualVoice()
        v.trigger(
            drumSample([Int16](repeating: 1, count: 1000)), drumGain(1e-8), 1.0, 0,
            drumSample([Int16](repeating: 1, count: 1000)), 1.0)
        // g1 = 1e-8f exactly (the trigger's scaling by 2^-15 undoes drumGain's 2^15)
        #expect(v.v.g == Float(1e-8))
        var out = block(0)
        v.process(&out)
        // the block still plays in full: (1 + 1*1.0) * g1, exact in f32
        #expect(out == block(2.0 * Float(1e-8)))
        #expect(!v.v.active)
    }

    /// (`pitched_interpolates_and_ends_past_its_last_frame`)
    @Test func pitchedInterpolatesAndEndsPastItsLastFrame() {
        // s[i] = 256 i at half speed: the interpolated value is the phase itself
        let ramp = (0..<64).map { Int16(truncatingIfNeeded: 256 * $0) }
        var v = PitchedVoice()
        v.trigger(drumSample(ramp), drumGain(1.0), 1.0, 0, 128)
        #expect(v.end == 64 << 8 && v.phase == 0)
        var out = block(0)
        v.process(&out)
        for (n, o) in out.enumerated() {
            #expect(o == Float(128 * n), "sample \(n)")
        }
        #expect(v.phase == 8192 && v.v.active)
        v.process(&out)
        // the phase reaches the end exactly: not past it
        #expect(v.phase == 16384 && v.v.active)
        v.process(&out)
        #expect(!v.v.active)
    }

    /// (`pitched_shifts_arithmetically_and_decays_per_pair`)
    @Test func pitchedShiftsArithmeticallyAndDecaysPerPair() {
        // a = 0, b = -255, f = 128: (128 * -255) >> 8 = -127.5 floored to -128
        var v = PitchedVoice()
        v.trigger(drumSample([0, -255, 0, 0]), drumGain(1.0), 0.5, 0, 128)
        var out = block(0)
        v.process(&out)
        #expect(out[0] == 0.0 && out[1] == -128.0 && out[2] == -127.5)
        // pair 1 at gain 0.5: sample 2 is s[1] = -255
        #expect(!v.v.active)
        #expect(v.v.g == powi(Float(0.5), 32))
    }

    /// (`pitched_has_no_gain_test`)
    @Test func pitchedHasNoGainTest() {
        var v = PitchedVoice()
        v.trigger(drumSample([Int16](repeating: 1, count: 1000)), drumGain(1e-9), 0.0, 0, 256)
        var out = block(0)
        v.process(&out)
        #expect(v.v.active)
    }
}
