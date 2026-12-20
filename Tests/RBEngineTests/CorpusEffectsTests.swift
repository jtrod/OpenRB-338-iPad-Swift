// crates/orb-engine/tests/corpus_effects.rs, the distortion and the
// delay against the original: the controls, which prove that the golden test
// (CorpusGoldenTests.swift) hears each of them. The diagnostic songs that route no PCF and no
// compressor, 135 of the 157, are split without overlap among the device tests: the 36 TB-303
// songs (CorpusTb303Tests.swift, `delay_303` among them), the 45 TR-808 songs
// (CorpusTr808Tests.swift: the other `delay_*` songs and `mixer_delay_send_sweep`), the 33 TR-909
// songs (CorpusTr909Tests.swift), and the 9 distortion songs here (task-049). The other 22, which
// route the PCF or the compressor, are in CorpusPcfCompTests.swift (task-027).
//
// Swift: the control is one case per song, as for the drum machines.

import Testing
@testable import RBEngine
import RBTestKit

/// The songs that route the distortion: `dist_*` and `mixer_dist_switch` (`dist_disabled`
/// routes it with the device off). (`DIST_SONGS`)
let distSongs = [
    "dist_a0_s0",
    "dist_a100_s0",
    "dist_a100_s127",
    "dist_a100_s64",
    "dist_a127_s0",
    "dist_a20_s0",
    "dist_disabled",
    "dist_drums",
    "mixer_dist_switch",
]

/// The songs that set the delay's own parameters (in CorpusTb303Tests.swift and
/// CorpusTr808Tests.swift). (`DELAY_SONGS`)
let delaySongs = [
    "delay_303",
    "delay_automated",
    "delay_pan0",
    "delay_pan127",
    "delay_straight_fb0",
    "delay_straight_fb127",
    "delay_straight_fb64",
    "delay_straight_steps1",
    "delay_straight_steps8",
    "delay_triplet_fb0",
    "delay_triplet_fb127",
    "delay_triplet_fb64",
]

@Suite struct CorpusEffectsTests {
    /// (`DIST_SONGS.len()`)
    @Test func theSongs() {
        #expect(distSongs.count == 9)
        #expect(delaySongs.count == 12)
    }

    /// The control: with the distortion bypassed every enabled distortion song differs from its
    /// reference (both the shaper and the clip of shape 0), so the golden test hears the
    /// distortion. (`the_effect_songs_differ_without_the_effects`, its first half)
    @Test(arguments: distSongs.filter { $0 != "dist_disabled" })
    func differsWithoutTheDistortion(_ name: String) {
        let d = Devices.implemented(samples: kit)
        d.dist = Bypass()
        #expect(corpusCheck(corpusEntry("diag", name), d) != nil, "equal without the distortion")
    }

    /// The control: with the idle send in place of the delay every delay song differs from its
    /// reference, so the golden test hears the delay. (its second half)
    @Test(arguments: delaySongs)
    func differsWithoutTheDelay(_ name: String) {
        let d = Devices.implemented(samples: kit)
        d.delay = IdleSend()
        #expect(corpusCheck(corpusEntry("diag", name), d) != nil, "equal without the delay")
    }
}
