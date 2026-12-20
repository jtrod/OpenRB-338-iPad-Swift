// crates/orb-engine/tests/corpus_pcf_comp.rs, the PCF and the
// compressor against the original: every diagnostic song that routes either renders
// byte-identical to its corpus reference, which the golden test (CorpusGoldenTests.swift)
// checks; this file keeps the routing lists and the controls, which prove the golden test hears
// the PCF and the compressor.
//
// Swift: the control is one case per song, as for the drum machines.

import Testing
@testable import RBEngine
import RBTestKit

/// Whether the song routes the PCF or the compressor: a non-zero id in the mixer chunk or in any
/// mixer-track event of that id (an insert that is never routed is never heard). (`routes`)
func routes(_ s: RBEngine.Song, _ ctrl: UInt8) -> Bool {
    let chunk = ctrl == Mixer.ctrlPcfId ? s.mixer.pcfId : s.mixer.compId
    return chunk != 0
        || s.tracks[Int(Device.mixer.rawValue)].contains { $0.ctrl == ctrl && $0.value != 0 }
}

/// The diagnostic songs that route the PCF (`pcf_*`, `mixer_pcf_switch`, `full_mix`).
/// (`PCF_SONGS`)
let pcfSongs = [
    "full_mix",
    "mixer_pcf_switch",
    "pcf_bp_freq10_res100",
    "pcf_bp_freq120_res20",
    "pcf_bp_wave0",
    "pcf_bp_wave127",
    "pcf_bp_wave64",
    "pcf_lp_amount0_decay64",
    "pcf_lp_amount127_decay0",
    "pcf_lp_amount127_decay127",
    "pcf_lp_freq10_res100",
    "pcf_lp_freq120_res20",
    "pcf_lp_wave0",
    "pcf_lp_wave127",
    "pcf_lp_wave64",
    "pcf_on_909",
]

/// The diagnostic songs that route the compressor (`comp_*`, `full_mix`). (`COMP_SONGS`)
let compSongs = [
    "comp_ch_808",
    "comp_ch_a100_t10",
    "comp_ch_a127_t0",
    "comp_ch_a30_t64",
    "comp_master_a100_t10",
    "comp_master_a127_t0",
    "full_mix",
]

@Suite struct CorpusPcfCompTests {
    /// The two lists are exactly the diag songs that route the PCF, resp. the compressor.
    /// (`the_lists_are_the_routing_songs`)
    @Test func theListsAreTheRoutingSongs() {
        let diag = corpusEntries(["diag"])
        func derive(_ ctrl: UInt8) -> [String] {
            diag.filter { routes(corpusSong($0), ctrl) }.map(\.name).sorted()
        }
        #expect(derive(Mixer.ctrlPcfId) == pcfSongs)
        #expect(derive(Mixer.ctrlCompId) == compSongs)
    }

    /// The control: with the PCF bypassed every PCF song differs from its reference, so the
    /// golden test hears it. (`the_songs_differ_without_the_effects`, its first half)
    @Test(arguments: pcfSongs)
    func differsWithoutThePcf(_ name: String) {
        let d = Devices.implemented(samples: kit)
        d.pcf = Bypass()
        #expect(corpusCheck(corpusEntry("diag", name), d) != nil, "equal without the PCF")
    }

    /// The control: with the compressor bypassed every compressor song differs from its
    /// reference. (its second half)
    @Test(arguments: compSongs)
    func differsWithoutTheCompressor(_ name: String) {
        let d = Devices.implemented(samples: kit)
        d.comp = Bypass()
        #expect(corpusCheck(corpusEntry("diag", name), d) != nil, "equal without the compressor")
    }
}
