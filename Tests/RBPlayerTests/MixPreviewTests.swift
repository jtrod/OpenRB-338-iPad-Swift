// the unit tests of `mix_preview` in crates/orb-player/src/lib.rs.

import Testing
@testable import RBPlayer

/// `mixPreview` on arrays.
private func mix(_ buf: inout [Int16], _ audio: [Int16], _ pos: Int) -> Int {
    buf.withUnsafeMutableBufferPointer { mixPreview($0, audio[...], pos) }
}

@Suite struct MixPreviewTests {
    /// `add esi, 80000000h; adc esi, 80000000h; sar esi, 1` (0x1001AF7E) for one 32-bit value.
    /// (`original_half`)
    static func originalHalf(_ s: Int32) -> Int32 {
        let (a, c1) = UInt32(bitPattern: s).addingReportingOverflow(0x8000_0000)
        let b = a &+ 0x8000_0000 &+ (c1 ? 1 : 0)
        return Int32(bitPattern: b) >> 1
    }

    /// (`the_half_rounds_toward_zero_as_the_original`)
    @Test func theHalfRoundsTowardZeroAsTheOriginal() {
        for s in Int16.min...Int16.max {
            var buf: [Int16] = [0, 0]
            _ = mix(&buf, [s], 0)
            #expect(Int32(buf[0]) == Self.originalHalf(Int32(s)), "s = \(s)")
            #expect(buf[0] == buf[1])
        }
        var buf = [Int16](repeating: 0, count: 8)
        _ = mix(&buf, [-3, -1, 1, 3], 0)
        #expect(buf == [-1, -1, 0, 0, 0, 0, 1, 1])
    }

    /// (`left_and_right_saturate_each`)
    @Test func leftAndRightSaturateEach() {
        var buf: [Int16] = [32_000, -32_000, -32_000, 32_000, 100, -100]
        let end = mix(&buf, [32_767, -32_768, 5], 0)
        #expect(end == 3)
        // +16383: L saturates, R does not; -16384: L saturates, R does not; +2 on both
        #expect(buf == [32_767, -15_617, -32_768, 15_616, 102, -98])
    }

    /// (`it_mixes_what_is_left_and_no_more`)
    @Test func itMixesWhatIsLeftAndNoMore() {
        let audio: [Int16] = [2, 4, 6, 8, 10]
        // a two-frame buffer from position 1: frames 1 and 2
        var buf = [Int16](repeating: 0, count: 4)
        #expect(mix(&buf, audio, 1) == 3)
        #expect(buf == [2, 2, 3, 3])
        // the last two frames into a longer buffer: the rest of it untouched
        buf = [Int16](repeating: 7, count: 8)
        #expect(mix(&buf, audio, 3) == 5)
        #expect(buf == [11, 11, 12, 12, 7, 7, 7, 7])
        // at the end: nothing
        #expect(mix(&buf, audio, 5) == 5)
        #expect(mix(&buf, [], 0) == 0)
    }
}
