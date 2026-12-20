// crates/orb-engine/tests/corpus_tr808.rs.
//
// The TR-808 against the original (task-024): every diagnostic song whose sound is the 808 (with
// or without the 303s) and the mixer only renders byte-identical to its corpus reference
// (Corpus/refs/manifest.json, the WAV's sha256 at the entry's `idle_blocks`), with the built-in
// samples (the standard mod's kit, `kit`) and the engine's delay. The references were rendered by
// rbhost in a fresh process per song, so the process-global drum counters start at 0, as in a new
// `ProcessState`.
//
// The comparison of each song with its reference is the golden test's (CorpusGoldenTests.swift); this file keeps the song list and the control, which proves the golden test
// hears the 808 in each song. Swift: the control is one case per song, so that the renders run in
// parallel.

import Testing
@testable import RBEngine
import RBTestKit

/// The diagnostic songs whose sound comes from the TR-808 (some with the TB-303s) and the mixer
/// only: an 808 pattern holds a step within its length, no 909 pattern holds a step, and no insert
/// is routed (mixer compressor and PCF ids 0, no channel's distortion on, in the chunk or the
/// mixer track). Derived from the `.rbs` files with `tools/rbs.py` (task-024). All of them have
/// the delay enabled. (`TR808_SONGS`)
let tr808Songs = [
    // every instrument and knob
    "808_accent_level0", "808_accent_level127", "808_bass", "808_bass_knobs_hi",
    "808_bass_knobs_lo", "808_clap", "808_clap_knobs_hi", "808_clap_knobs_lo", "808_closed_hihat",
    "808_cow_bell", "808_cymbal", "808_cymbal_knobs_hi", "808_cymbal_knobs_lo", "808_hi_tom",
    "808_low_tom", "808_lowtom_knobs_hi", "808_lowtom_knobs_lo", "808_mid_tom", "808_open_hihat",
    "808_openhat_knobs_hi", "808_openhat_knobs_lo", "808_rim_shot", "808_snare",
    "808_snare_knobs_hi", "808_snare_knobs_lo",
    // the delay on an 808 source
    "delay_automated", "delay_pan0", "delay_pan127", "delay_straight_fb0", "delay_straight_fb127",
    "delay_straight_fb64", "delay_straight_steps1", "delay_straight_steps8", "delay_triplet_fb0",
    "delay_triplet_fb127", "delay_triplet_fb64",
    // the sequencer and the mixer around an 808 (some with a 303)
    "loop_chase", "mixer_delay_send_sweep", "mixer_level_sweep_808", "mixer_master_full",
    "mixer_pan_sweep_808", "tempo_143_21", "tempo_200_003", "tempo_66_667", "tempo_97_3",
]

@Suite struct CorpusTr808Tests {
    /// The set: 45 songs, every one in the manifest.
    @Test func theSongs() {
        #expect(tr808Songs.count == 45)
        #expect(Set(tr808Songs).count == 45)
        let diag = Set(corpusManifest["diag"]!.map(\.name))
        #expect(tr808Songs.allSatisfy { diag.contains($0) })
    }

    /// The control: without the 808 (no samples, the silent placeholder) every 808 song differs
    /// from its reference, so the golden test hears the 808 in each. Each render has the entry's
    /// frames. (`tr808_songs_differ_without_the_808`, one case per song)
    @Test(arguments: tr808Songs)
    func differsWithoutThe808(_ name: String) {
        let e = corpusEntry("diag", name)
        let got = renderWith(Devices.implemented(), corpusSong(e), e.idleBlocks)
        #expect(got.count == 2 * e.frames)
        #expect(wavSHA256(got) != e.wavSHA256)
    }

    /// An export of `808_snare` (8 snare hits in its loop) moves the 808 snare counter by 9, the
    /// step measured from app exports (Docs/export_state.md section 11.2). In this model the ninth
    /// hit is the loop start's step, triggered in the block the export renders past the loop end
    /// and drops; the references cannot show that (the frames are dropped), only the count.
    /// (`an_808_snare_export_moves_the_snare_counter_by_9`)
    @Test func an808SnareExportMovesTheSnareCounterBy9() throws {
        let e = corpusEntry("diag", "808_snare")
        let eng = Engine(sharedTables, Devices.implemented(samples: kit))
        _ = try exportSong(eng, corpusSong(e), e.idleBlocks)
        let c = eng.processState.drumCounters
        #expect(c.snare808 == 9 && c.bd808 == 0)
    }
}
