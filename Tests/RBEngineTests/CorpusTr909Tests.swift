// crates/orb-engine/tests/corpus_tr909.rs.
//
// The TR-909 against the original (task-025): every diagnostic song whose sound is the 909 (with
// or without the 808) and the mixer only renders byte-identical to its corpus reference
// (Corpus/refs/manifest.json, the WAV's sha256 at the entry's `idle_blocks`), with the built-in
// samples (the standard mod's kit, `kit`) and the engine's delay. The references were rendered by
// rbhost in a fresh process per song, so the process-global drum counters start at 0, as in a new
// `ProcessState`.
//
// The comparison of each song with its reference is the golden test's (CorpusGoldenTests.swift); this file keeps the song list and the control, which proves the golden test
// hears the 909 in each song. Swift: the control is one case per song, so that the renders run in
// parallel.

import Testing
@testable import RBEngine
import RBTestKit

/// The diagnostic songs whose sound comes from the TR-909 (three with the 808) and the mixer
/// only: a 909 pattern holds a step within its length and no insert is routed (mixer compressor
/// and PCF ids 0, no channel's distortion on, in the chunk or the mixer track). Derived from the
/// `.rbs` files with `tools/rbs.py` (task-025). All of them have the delay enabled. Left out:
/// `pcf_on_909` (the PCF) and `full_mix` (every device). (`TR909_SONGS`)
let tr909Songs = [
    // every instrument and knob
    "909_accent_level0", "909_accent_level127", "909_bass", "909_bass_knobs_hi",
    "909_bass_knobs_lo", "909_clap", "909_closed_hihat", "909_closedhat_knobs_hi",
    "909_closedhat_knobs_lo", "909_crash", "909_crash_ride_knobs_hi", "909_crash_ride_knobs_lo",
    "909_flam_interval0", "909_flam_interval127", "909_flam_interval64", "909_hi_tom",
    "909_hightom_knobs_hi", "909_hightom_knobs_lo", "909_low_tom", "909_mid_tom",
    "909_open_hihat", "909_openhat_knobs_hi", "909_openhat_knobs_lo", "909_ride", "909_rim_shot",
    "909_snare", "909_snare_knobs_hi", "909_snare_knobs_lo",
    // the mixer around a 909, and both drum machines together
    "drums_kit", "mixer_level_sweep_909", "mixer_pan_sweep_909", "shuffle_drums_g127",
    "shuffle_drums_g64",
]

@Suite struct CorpusTr909Tests {
    /// The set: 33 songs, every one in the manifest.
    @Test func theSongs() {
        #expect(tr909Songs.count == 33)
        #expect(Set(tr909Songs).count == 33)
        let diag = Set(corpusManifest["diag"]!.map(\.name))
        #expect(tr909Songs.allSatisfy { diag.contains($0) })
    }

    /// The control: without the 909 (its channel the silent placeholder, the 808 kept) every 909
    /// song differs from its reference, so the golden test hears the 909 in each. Each render has
    /// the entry's frames. (`tr909_songs_differ_without_the_909`, one case per song)
    @Test(arguments: tr909Songs)
    func differsWithoutThe909(_ name: String) {
        let e = corpusEntry("diag", name)
        let d = Devices.implemented(samples: kit)
        d.channels[3] = Silent()
        let got = renderWith(d, corpusSong(e), e.idleBlocks)
        #expect(got.count == 2 * e.frames)
        #expect(wavSHA256(got) != e.wavSHA256)
    }
}
