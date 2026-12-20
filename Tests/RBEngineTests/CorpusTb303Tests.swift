// crates/orb-engine/tests/corpus_tb303.rs, with its helpers of
// tests/common/mod.rs (`without_delay`, `render_with`, `differing`).
//
// Every song of the diagnostic corpus has the delay enabled, and an enabled delay adds its output
// (about 1e-6 at idle, plus 1e-6 × the channels D samples later) into the master, so the corpus
// references of the TB-303 songs depend on the delay. The 303s are checked two ways: on the songs
// as they are against their corpus references, with the engine's delay, by the golden test
// (CorpusGoldenTests.swift, and here on the songs with the delay disabled
// against rbhost renders of those variants (Fixtures/tb303_nodelay.json). No corpus song
// disables the delay, so the second is the only reference check of the delay's disabled path
// (0x1000FAD1). This file keeps the song list and the controls.

import Foundation
import Testing
@testable import RBEngine
import RBTestKit

/// The diagnostic songs whose sound comes from the TB-303s and the mixer only: no step is set in
/// any 808 or 909 pattern, and no insert is routed. All of them have the delay enabled.
/// (`TB303_SONGS`)
let tb303Songs = [
    // the ReBirth 2.0 sound
    "303_accent0", "303_accent127", "303_env0", "303_env127_decay0", "303_env127_decay127",
    "303_res0", "303_res127", "303_res64", "303_saw_highcut", "303_saw_lowcut", "303_slide",
    "303_slide_accent", "303_square_highcut", "303_square_lowcut", "303_tune_hi", "303_tune_lo",
    "303_two_voices",
    // the Vintage sound
    "303_vintage_accent", "303_vintage_highcut", "303_vintage_lowcut", "303_vintage_res127",
    "303_vintage_saw", "303_vintage_slide", "303_vintage_square",
    // the sequencer and the mixer around a 303
    "delay_303", "loop_bar1", "loop_bar2", "loop_events_inside", "mixer_level_sweep_303",
    "mixer_master_low", "mixer_pan_sweep_303", "shuffle_303_g0", "shuffle_303_g127",
    "shuffle_303_g64", "shuffle_flag_off", "silence",
]

/// Fixtures/tb303_nodelay.json.
struct NoDelayFixture {
    var idleBlocks: UInt32
    var frames: Int
    var wavSHA256: [String: String]
}

let noDelayFixture: NoDelayFixture = {
    let url = engineRepoRoot.appendingPathComponent("Fixtures/tb303_nodelay.json")
    let j = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    return NoDelayFixture(
        idleBlocks: UInt32(j["idle_blocks"] as! Int), frames: j["frames"] as! Int,
        wavSHA256: j["wav_sha256"] as! [String: String])
}()

/// The song with the delay disabled: the chunk's enabled byte and every `enabled` event of the
/// delay's track set to 0, the edit `tools/nodelay.py` makes on the `.rbs` for rbhost.
/// (common `without_delay`)
func withoutDelay(_ song: RBEngine.Song) -> RBEngine.Song {
    var s = song
    s.delay.params[Delay.enabled] = 0
    let t = Int(Device.delay.id)
    for k in s.tracks[t].indices where Int(s.tracks[t][k].ctrl) == Delay.enabled {
        s.tracks[t][k].value = 0
    }
    return s
}

/// The samples of the export of `s` after `idle` idle blocks with `devices`. (common
/// `render_with`, without the WAV header)
func renderWith(_ devices: Devices, _ s: RBEngine.Song, _ idle: UInt32) -> [Int16] {
    let eng = Engine(sharedTables, devices)
    return try! exportSong(eng, s, idle)
}

@Suite struct CorpusTb303Tests {
    /// Every TB-303 song, with the delay disabled, renders byte-identical to rbhost's render of
    /// the same variant (the WAV's sha256, header included), in both sound models: the 303s
    /// without the delay's output, and the only reference check of the disabled delay
    /// (0x1000FAD1). (`tb303_songs_without_the_delay_match_rbhost`, one case per song)
    @Test(arguments: tb303Songs)
    func withoutTheDelayMatchesRbhost(_ name: String) {
        let fx = noDelayFixture
        let s = withoutDelay(corpusSong(corpusEntry("diag", name)))
        let samples = renderWith(Devices.implemented(samples: kit), s, fx.idleBlocks)
        #expect(samples.count == 2 * fx.frames)
        #expect(wavSHA256(samples) == fx.wavSHA256[name], "differs from rbhost")
    }

    /// The set: 36 songs, 7 of them in the Vintage sound.
    @Test func theSongs() {
        let vintage = tb303Songs.filter { corpusSong(corpusEntry("diag", $0)).globals.isVintage }
        #expect(tb303Songs.count == 36 && vintage.count == 7)
        #expect(Set(tb303Songs) == Set(noDelayFixture.wavSHA256.keys))
    }
}

@Suite struct CorpusTb303WithDelayTests {
    /// The control: with both TB-303s silent, a 303 song differs from its reference, so the
    /// golden test hears the 303s. (`tb303_songs_differ_without_the_303s`)
    @Test func theSongsDifferWithoutThe303s() {
        for name in ["303_saw_lowcut", "303_vintage_saw", "303_two_voices"] {
            let d = Devices.implemented(samples: kit)
            d.channels[0] = Silent()
            d.channels[1] = Silent()
            #expect(corpusCheck(corpusEntry("diag", name), d) != nil, "\(name)")
        }
    }
}

/// the scenarios the golden test (CorpusGoldenTests.swift) does not cover by itself.
@Suite struct CorpusTb303ScenarioTests {
    /// The scenario "A song with the delay on and no sends": a corpus song with the delay enabled
    /// and nothing sent equals its reference, and differs from the same song with the delay as a
    /// placeholder (the delay's 1e-6 line reaches the master). Every TB-303 song with sound sends
    /// nothing and needs the delay; `silence` alone does not, its 1e-6 rounding to 0.
    @Test func theDelayOnWithNoSends() {
        let e = corpusEntry("diag", "303_saw_lowcut")
        let s = corpusSong(e)
        #expect(s.delay.params[Delay.enabled] != 0)
        #expect(s.mixer.channels.allSatisfy { $0.delaySend == 0 })
        #expect(corpusCheck(e, Devices.implemented(samples: kit)) == nil)
        let d = Devices.implemented(samples: kit)
        d.delay = IdleSend()
        #expect(corpusCheck(e, d) != nil)
    }

    /// The scenario "The vintage sound": each song in the Vintage model equals its reference,
    /// and differs from the same song in the 2.0 model.
    @Test(arguments: tb303Songs.filter { $0.hasPrefix("303_vintage") })
    func theVintageSound(_ name: String) {
        let e = corpusEntry("diag", name)
        var s = corpusSong(e)
        #expect(s.globals.isVintage)
        #expect(corpusCheck(e, Devices.implemented(samples: kit)) == nil)
        s.globals.vintage = 0
        #expect(corpusCheck(e, Devices.implemented(samples: kit), s) != nil)
    }

    /// The scenario "A song that plays no drum machine": the TB-303 songs play no 808 or 909 step
    /// and route no insert, so with the drum machines silent they render as with the real ones:
    /// the TR-808 and the TR-909 with the built-in kit against the silent placeholders, and the
    /// render equals the reference. The golden test, with the kit, is the scenarios "A song that
    /// plays no TR-808" and "A song that plays no TR-909" on every TB-303 song.
    @Test func aSongThatPlaysNoDrumMachine() {
        let e = corpusEntry("diag", "303_two_voices")
        let real = Devices.implemented(samples: kit)
        #expect(real.channels[2] is Tr808Device)
        #expect(real.channels[3] is Tr909Device)
        let d = Devices.implemented(samples: kit)
        d.channels[2] = Silent()
        d.channels[3] = Silent()
        let a = renderWith(d, corpusSong(e), e.idleBlocks)
        let b = renderWith(real, corpusSong(e), e.idleBlocks)
        #expect(a == b)
        #expect(wavSHA256(a) == e.wavSHA256)
    }
}

/// The scenario "A pattern of length zero", end to end on a TB-303: the export of a corpus song
/// whose playing pattern gets length 0 after two chunks completes; the call that faults and every
/// later one write nothing, so their chunks repeat the buffer's earlier samples, and the fault is
/// the 303's divide error.
@Suite struct CorpusTb303FaultTests {
    @Test func aPatternOfLengthZeroRepeatsTheBuffer() throws {
        let e = corpusEntry("diag", "303_saw_lowcut")
        let eng = Engine(sharedTables, Devices.implemented(samples: kit))
        let x = try exportSongSteps(eng, corpusSong(e), e.idleBlocks)
        _ = x.step(eng, x.idleTotal + 2)
        #expect(eng.fault == nil)
        let d = eng.frame.devices.channels[0] as! Tb303Device
        let p = d.curPattern
        d.patterns[Int(p) * Tb303Device.patternLen + 1] = 0
        while !x.step(eng, 1) {}
        let s = x.samples
        #expect(s.count == 2 * e.frames, "the export completes")
        #expect(eng.fault?.first == .patternZeroLength(device: .tb303_1, pattern: p))
        let c = 2 * Int(chunkFrames)
        let second = Array(s[c..<(2 * c)])
        #expect(second.contains { $0 != 0 })
        let full = s.count / c
        for k in 2..<full {
            #expect(Array(s[(k * c)..<((k + 1) * c)]) == second, "chunk \(k)")
        }
    }
}
