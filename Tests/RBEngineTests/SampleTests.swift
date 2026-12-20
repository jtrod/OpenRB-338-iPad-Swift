// the sample types (crates/orb-engine/src/samples.rs).

import Testing
@testable import RBEngine
import RBTestKit

@Suite struct SampleTests {
    @Test func aSampleIsPaddedWith512Zeros() throws {
        let s = Sample(audio: [5, -6, 7])
        #expect(s.frames == 3)
        #expect(Array(s.audio) == [5, -6, 7])
        #expect(s.padded.count == 3 + 512)
        #expect(s.padded[3...].allSatisfy { $0 == 0 })
        let a = try Sample(aiff: file([("COMM", 18, comm(2)), ("SSND", 12, ssnd(2))]))
        #expect(a == Sample(audio: [1, 2]))
    }

    @Test func theIDRange() {
        #expect(sampleCount == 46)
        #expect(id808(0) == 1000 && id808(23) == 1023)
        #expect(id909(0) == 1025 && id909(20) == 1045)
        #expect(names808.count == 24 && names909.count == 21)
    }

    @Test func aSetHoldsExactly46Samples() throws {
        let samples = (0..<46).map { Sample(audio: [Int16($0) + 1]) }
        let set = try SampleSet(samples)
        #expect(set.get(1000) == samples[0])
        #expect(set.get(1045) == samples[45])
        #expect(set.tr808(23) == samples[23])
        #expect(set.tr909(0) == samples[25])
        #expect(throws: SampleError.count(45)) { try SampleSet(Array(samples.dropLast())) }
        #expect(throws: SampleError.count(47)) { try SampleSet(samples + [samples[0]]) }
    }
}
