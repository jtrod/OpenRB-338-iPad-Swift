// crates/orb-engine/tests/corpus_golden.rs, the golden test: every
// entry of the reference corpus (Corpus/refs/manifest.json) that uses the built-in kit, rendered
// by the engine and compared with its reference by the sha256 of the whole WAV file, header
// included.
//
// - `diag`: the 157 diagnostic songs, rbhost at 9088 idle blocks, FLAC references.
// - `app`: the 11 exports of the original app itself, each at the N at which rbhost reproduces it
//   (Docs/export_state.md section 13), FLAC references. The strongest check: no host between
//   the original and the reference.
// - `shipped`: the 8 shipped songs that use the built-in kit ("Standard ReBirth"), rbhost at
//   9088, sha256 and frame count only (no audio committed). They render 41 minutes of audio, so
//   they run in release builds only (`swift test -c release`; a design decision): about 6 s there in parallel, several minutes in a debug build.
//
// Out of this file: the `mod` and `modapp` sets, which need the user's mods. The two
// pattern-mode Default Songs cannot be exported (Docs/test_machine.md section 8).
// `shippedSongsOutOfTheCorpusAreModOrPatternMode` checks that these are the only songs left out
// of `shipped`, and that each modded one is in `mod`.
//
// Every song renders in a fresh engine with every device the engine has
// (`Devices.implemented(samples:)`) and the built-in kit, as rbhost renders each reference in a
// fresh process. A failing case names the song and its first difference (`corpusCheck`).
// Swift: one test case per entry, which Swift Testing runs in parallel, in place of Rust's
// thread pool (`check_set`); a count test per set stands for `check_set`'s returned count.
//
// The device tests (CorpusTb303Tests.swift ...) keep their controls, which prove each device is
// audible in its songs; their own reference comparisons were the same renders against the same
// references as this test, and are gone.

import Foundation
import Testing
@testable import RBEngine
import RBTestKit
import RBSong


@Suite struct CorpusGoldenTests {
    /// AC #1, #2: the 157 diagnostic songs at 9088 idle blocks.
    /// (`diag_songs_match_their_references`)
    @Test(arguments: corpusEntries(["diag"]))
    func diagSongsMatchTheirReferences(_ e: CorpusEntry) {
        let r = corpusCheck(e, Devices.implemented(samples: kit))
        #expect(r == nil, "\(r ?? "")")
    }

    /// AC #1, #2: the 11 exports of the original app, each at its own fitted N.
    /// (`app_exports_match_at_their_fitted_n`)
    @Test(arguments: corpusEntries(["app"]))
    func appExportsMatchAtTheirFittedN(_ e: CorpusEntry) {
        let r = corpusCheck(e, Devices.implemented(samples: kit))
        #expect(r == nil, "\(r ?? "")")
    }

    /// AC #1, #2: the 8 shipped songs that use the built-in kit (sha256 and frames only), in
    /// release builds. (`shipped_songs_match_their_references`)
    @Test(
        .enabled(if: !debugBuild, "41 minutes of audio: run `swift test -c release`"),
        arguments: corpusEntries(["shipped"]))
    func shippedSongsMatchTheirReferences(_ e: CorpusEntry) {
        let r = corpusCheck(e, Devices.implemented(samples: kit))
        #expect(r == nil, "\(r ?? "")")
    }

    /// The sets' sizes, which Rust's `check_set` returns; the app exports are not all at one N,
    /// so the test covers the idle count as a parameter.
    @Test func theSets() {
        #expect(corpusEntries(["diag"]).count == 157)
        #expect(corpusEntries(["shipped"]).count == 8)
        let app = corpusEntries(["app"])
        #expect(app.count == 11)
        #expect(app.contains { $0.idleBlocks != 9088 })
    }

    /// The shipped songs that are not in the corpus are exactly the ones out of m-1's scope:
    /// those that use another mod than "Standard ReBirth" (m-2), and those in pattern mode,
    /// which the original cannot export.
    /// (`shipped_songs_out_of_the_corpus_are_mod_or_pattern_mode`)
    @Test func shippedSongsOutOfTheCorpusAreModOrPatternMode() throws {
        let url = engineRepoRoot.appendingPathComponent("Corpus/refs/manifest.json")
        let m = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let shipped = Set((m["shipped"] as! [String: Any]).keys)
        let mods = Set((m["mod"] as! [String: Any]).keys)
        let dir = engineRepoRoot.appendingPathComponent("Corpus/songs/shipped")
        var modded: [String] = []
        var pattern: [String] = []
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        for f in files where f.hasSuffix(".rbs") {
            let name = String(f.dropLast(".rbs".count))
            let data = [UInt8](try Data(contentsOf: dir.appendingPathComponent(f)))
            let s = try convert(try RBSong.Song.parse(data))
            let inCorpus = shipped.contains(name)
            let standard = s.modName == "Standard ReBirth"
            let exportable = s.globals.songMode != 0
            #expect(inCorpus == (standard && exportable), "\(name)")
            // task-031: the mod songs have rbhost references of their own, in the set `mod`
            #expect(mods.contains(name) == !standard, "\(name)")
            if !standard {
                modded.append(name)
            } else if !exportable {
                pattern.append(name)
            }
        }
        #expect(
            modded.sorted() == [
                "Alloy Cowboy Resurrection",
                "Clodhopper",
                "Fonda Workout",
                "Groove It Up a 2nd Time!",
                "Metallicon City",
                "Mutilated Species II",
                "RSI",
                "SuperNova",
            ])
        #expect(pattern.sorted() == ["ReBirth 1.0 Default Song", "Silent Default Song"])
    }
}
