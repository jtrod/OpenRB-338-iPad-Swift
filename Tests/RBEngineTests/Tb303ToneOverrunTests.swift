// crates/orb-engine/tests/tb303_tone_overrun.rs (task-335): a 303 step
// whose tone, with Up and the Tune knob, indexes past the 6144-entry pitch table plays as the
// original reads it (FILT after the table, zeros past FILT; `Tables.tb303Inc`,
// Docs/original_bugs.md OB-28) instead of trapping. The values read are checked by the unit test
// `pitchPastTheTable` (Tb303Tests.swift).

import Testing
@testable import RBEngine
import RBTestKit
import RBSong

/// A song whose first 303 plays tone `note` with Up on every step at Tune `tune`, through channel
/// 0, the drums silent; its export's samples. (`render`)
fileprivate func render(_ note: UInt8, _ tune: UInt8, _ vintage: Bool) throws -> [Int16] {
    var f = RBSong.Song.empty()
    f.glob.vintage = vintage ? 1 : 0
    f.mixer.master = 100
    f.mixer.channels[0].level = 100
    f.tb303[0].params = [1, 0, tune, 64, 64, 64, 64, 64, 0]
    for i in f.tb303[0].patterns[0].steps.indices {
        f.tb303[0].patterns[0].steps[i].note = note
        f.tb303[0].patterns[0].steps[i].up = 1
        f.tb303[0].patterns[0].steps[i].rest = 0
        f.tb303[0].patterns[0].steps[i].accent = UInt8(i % 2)
        f.tb303[0].patterns[0].steps[i].slide = i % 3 == 0 ? 1 : 0
    }
    let s = try convert(f)
    let eng = Engine(sharedTables, Devices.implemented(samples: kit))
    return try exportSong(eng, s, 0)
}

@Suite struct Tb303ToneOverrunTests {
    /// (`a_tone_past_the_pitch_table_plays`)
    @Test(arguments: [false, true])
    func aTonePastThePitchTablePlays(_ vintage: Bool) throws {
        // tone 12 with Up at Tune +12 is the table's top octave: the reference point
        let normal = try render(12, 127, vintage)
        #expect(normal.contains { $0 != 0 }, "vintage \(vintage): silent")
        // tone 200 with Up: index (200 + 12 + tune)*64 + 3072, 15872..17408, in FILT
        for tune: UInt8 in [0, 64, 127] {
            let out = try render(200, tune, vintage)
            #expect(out.count == normal.count)
            #expect(out.contains { $0 != 0 }, "vintage \(vintage), tune \(tune): silent")
            #expect(out != normal, "vintage \(vintage), tune \(tune)")
        }
        // Tune 128..255 reads past the tune table (the 303's vtable): past FILT, increment 0
        for tune: UInt8 in [128, 255] {
            let out = try render(200, tune, vintage)
            #expect(out.count == normal.count)
        }
    }
}
