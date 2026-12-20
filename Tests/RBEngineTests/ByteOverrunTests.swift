// crates/orb-engine/tests/byte_overrun.rs.
//
// task-341: a song file's chunk bytes above their range (OB-29, Docs/original_bugs.md), each at
// 128 and at 255, render without a trap, with the behavior decided in task-340:
// - the knob bytes the original uses as table indices with no bound (the 303 resonance, the 808
//   and 909 tone, decay, attack and snare tables, the tom tune, the mixer's level, pan, send and
//   master) are clamped to 127 at the lookup, so the song renders exactly as with 127, except the
//   303 resonance, which the original also scales with no table (the accent, the 2.0 cutoff slope,
//   the Vintage feedback) and orb too, unclamped;
// - a pattern number of 32..255 reads the pattern header past the 32 patterns as the original
//   does (pattern 32: the live block; from 33 on zeros, task-339 A), a length of 0 and so the
//   step's divide error (`Fault.patternZeroLength`, OB-27).
//
// Swift: `knobs_above_127_play_as_127` is one case per knob, so a failure names it.
// The base song routes no insert, so the insert placeholders are exact.

import Testing
@testable import RBEngine
import RBTestKit
import RBSong

/// Every device playing pattern 1 (each step on), the effects at 64, the mixer channels at 100
/// with a delay send of 50, for both sound models. (`base`)
fileprivate func base(_ vintage: Bool) -> RBSong.Song {
    var f = RBSong.Song.empty()
    f.glob.vintage = vintage ? 1 : 0
    f.mixer.master = 100
    for c in f.mixer.channels.indices {
        f.mixer.channels[c].level = 100
        f.mixer.channels[c].delaySend = 50
    }
    for t in f.tb303.indices {
        f.tb303[t].params = [1, 0, 64, 64, 64, 64, 64, 64, 0]
        for i in f.tb303[t].patterns[0].steps.indices {
            f.tb303[t].patterns[0].steps[i].note = 5 + UInt8(i)
            f.tb303[t].patterns[0].steps[i].rest = 0
            f.tb303[t].patterns[0].steps[i].accent = UInt8(i % 2)
        }
    }
    for d in [\RBSong.Song.tr808, \RBSong.Song.tr909] {
        for i in f[keyPath: d].params.indices {
            f[keyPath: d].params[i] = 64
        }
        f[keyPath: d].params[0] = 1
        f[keyPath: d].params[1] = 0
        for s in f[keyPath: d].patterns[0].steps.indices {
            f[keyPath: d].patterns[0].steps[s] = [UInt8](repeating: 1, count: 12)
        }
    }
    for p in [\RBSong.Song.delay, \RBSong.Song.pcf, \RBSong.Song.dist, \RBSong.Song.comp] {
        for i in f[keyPath: p].values.indices {
            f[keyPath: p].values[i] = 64
        }
    }
    return f
}

/// The export of `f` and the engine's first fault. (`render`)
fileprivate func render(_ f: RBSong.Song) throws -> ([Int16], Fault?) {
    let s = try convert(f)
    let eng = Engine(sharedTables, Devices.implemented(samples: kit))
    let out = try exportSong(eng, s, 0)
    return (out, eng.fault?.first)
}

/// A knob byte of OB-29, by name (rbs indices: `RBSong` `tr808Params`, `tr909Params`). (`Set`)
struct OverrunKnob: Sendable, CustomTestStringConvertible {
    var name: String
    var set: @Sendable (inout RBSong.Song, UInt8) -> Void
    var testDescription: String { name }
}

/// (`KNOBS`)
let overrunKnobs: [OverrunKnob] = [
    OverrunKnob(name: "808 bass tone") { $0.tr808.params[4] = $1 },
    OverrunKnob(name: "808 bass decay") { $0.tr808.params[5] = $1 },
    OverrunKnob(name: "808 snare tone") { $0.tr808.params[7] = $1 },
    OverrunKnob(name: "808 low tom tune") { $0.tr808.params[10] = $1 },
    OverrunKnob(name: "808 mid tom tune") { $0.tr808.params[13] = $1 },
    OverrunKnob(name: "808 high tom tune") { $0.tr808.params[16] = $1 },
    OverrunKnob(name: "808 cymbal tone") { $0.tr808.params[24] = $1 },
    OverrunKnob(name: "808 cymbal decay") { $0.tr808.params[25] = $1 },
    OverrunKnob(name: "909 bass attack") { $0.tr909.params[5] = $1 },
    OverrunKnob(name: "909 bass decay") { $0.tr909.params[6] = $1 },
    OverrunKnob(name: "909 snare tune") { $0.tr909.params[8] = $1 },
    OverrunKnob(name: "909 low tom tune") { $0.tr909.params[12] = $1 },
    OverrunKnob(name: "909 low tom decay") { $0.tr909.params[13] = $1 },
    OverrunKnob(name: "909 mid tom tune") { $0.tr909.params[15] = $1 },
    OverrunKnob(name: "909 high tom tune") { $0.tr909.params[18] = $1 },
    OverrunKnob(name: "909 high tom decay") { $0.tr909.params[19] = $1 },
    OverrunKnob(name: "909 closed hat decay") { $0.tr909.params[23] = $1 },
    OverrunKnob(name: "909 open hat decay") { $0.tr909.params[24] = $1 },
    OverrunKnob(name: "909 crash tune") { $0.tr909.params[26] = $1 },
    OverrunKnob(name: "909 ride tune") { $0.tr909.params[28] = $1 },
    OverrunKnob(name: "mixer master") { $0.mixer.master = $1 },
    OverrunKnob(name: "mixer 1 level") { $0.mixer.channels[0].level = $1 },
    OverrunKnob(name: "mixer 2 pan") { $0.mixer.channels[1].pan = $1 },
    OverrunKnob(name: "mixer 3 send") { $0.mixer.channels[2].delaySend = $1 },
    OverrunKnob(name: "mixer 4 level") { $0.mixer.channels[3].level = $1 },
    OverrunKnob(name: "mixer 4 pan") { $0.mixer.channels[3].pan = $1 },
]

@Suite struct ByteOverrunTests {
    /// (`knobs_above_127_play_as_127`, one case per knob)
    @Test(arguments: overrunKnobs)
    func knobsAbove127PlayAs127(_ knob: OverrunKnob) throws {
        for vintage in [false, true] {
            var f = base(vintage)
            knob.set(&f, 127)
            let (at127, fault) = try render(f)
            #expect(fault == nil, "\(knob.name)")
            #expect(at127.contains { $0 != 0 }, "\(knob.name): silent")
            for v: UInt8 in [128, 255] {
                knob.set(&f, v)
                let (out, fault) = try render(f)
                #expect(fault == nil, "\(knob.name) \(v)")
                #expect(out == at127, "\(knob.name) \(v), vintage \(vintage): not as 127")
            }
        }
    }

    /// The 909 bass tune: not a table lookup (the sample slot `25 + tune/32`, 0x1002DB5E), so not
    /// clamped: 128..255 pick slots 29..32 as the original does; it renders without a trap.
    /// (`bass_tune_above_127_plays`)
    @Test func bassTuneAbove127Plays() throws {
        for vintage in [false, true] {
            var f = base(vintage)
            for v: UInt8 in [128, 255] {
                f.tr909.params[4] = v
                let (out, fault) = try render(f)
                #expect(fault == nil, "909 bass tune \(v)")
                #expect(out.contains { $0 != 0 }, "909 bass tune \(v): silent")
            }
        }
    }

    /// The 303 resonance: only its filter-row lookups are clamped, so 128 and 255 render without a
    /// trap and not as 127. (`resonance_above_127_plays`)
    @Test func resonanceAbove127Plays() throws {
        for vintage in [false, true] {
            for d in 0..<2 {
                var f = base(vintage)
                f.tb303[d].params[4] = 127
                let (at127, _) = try render(f)
                for v: UInt8 in [128, 255] {
                    f.tb303[d].params[4] = v
                    let (out, fault) = try render(f)
                    #expect(fault == nil, "303 \(d) \(v)")
                    #expect(out.count == at127.count)
                    #expect(out.contains { $0 != 0 }, "303 \(d) \(v): silent")
                    #expect(out != at127, "303 \(d) \(v), vintage \(vintage)")
                }
            }
        }
    }

    /// (`pattern_numbers_past_31_read_after_the_patterns`)
    @Test func patternNumbersPast31ReadAfterThePatterns() throws {
        let sets: [(RBEngine.Device, (inout RBSong.Song, UInt8) -> Void)] = [
            (.tb303_1, { $0.tb303[0].params[1] = $1 }),
            (.tb303_2, { $0.tb303[1].params[1] = $1 }),
            (.tr808, { $0.tr808.params[1] = $1 }),
            (.tr909, { $0.tr909.params[1] = $1 }),
        ]
        let (normal, _) = try render(base(false))
        for (device, set) in sets {
            // pattern 32's header is the live block's enabled and pattern bytes: playing, length 32
            var f = base(false)
            set(&f, 32)
            let (out, fault) = try render(f)
            #expect(fault == nil, "\(device) 32")
            #expect(out.count == normal.count)
            #expect(out != normal, "\(device) 32")
            // from 33 on the header is past the live block: zeros, the step's divide error
            for p: UInt8 in [128, 255] {
                set(&f, p)
                let (_, fault) = try render(f)
                #expect(fault == .patternZeroLength(device: device, pattern: p), "\(device) \(p)")
            }
        }
    }
}
