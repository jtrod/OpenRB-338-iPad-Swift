// crates/orb-player/tests/export_equal.rs, AC #3 of task-043: the
// player, given a corpus song and then the export's start after the same idle count, outputs
// the export's samples.
//
// The export (`exportSong`, rbhost's run) loads the song into a new engine, renders
// `idleBlocks` idle blocks, then stops, locates to the loop start and plays, and renders the
// loop. The player gets the same song with `Player.load` before its first callback; its
// callback (driven here directly, without a device) renders `idleBlocks / 16` engine calls of
// 1024 frames (every corpus N is a multiple of 16), then the UI sends Stop, Locate(loop start)
// and Play, which the next engine call applies before it renders, as the export applies them
// between its 0-frame calls. From there the callback's output must equal the export's frames
// sample for sample, whatever the callback sizes (they vary below), and so the corpus reference
// (the WAV's sha256 in the manifest).
//
// The songs whose export faults are compared too, and the player's snapshot must report the
// faulted calls (`Snapshot.faultedCalls`). The PCF's division by zero from block 6 (the
// `pcf_*_wave127` songs) and the off 808's zero-length pattern (`patlen0_808_off`, task-337)
// fault from the start: the export's chunk buffer never gets written, so it stays zero and the
// reference is the all-zero WAV, and the player outputs silence for a faulting call. Where a
// step function faults in the middle of the loop (`patlen0_303`, `patlen0_909`), the export
// repeats its last written chunk (OB-8) while the player is silent, so the two are equal only
// before the call that faults, and the export is what equals the reference.
//
// Every `diag`, `app` and `shipped` entry is checked (the 8 shipped songs of the built-in kit;
// the corpus' modded songs need the user's mods).
//
// Swift: one test case per entry, which Swift Testing runs in parallel, in place of Rust's
// thread pool; the shipped songs (41 minutes of audio) in release builds only, as in
// CorpusGoldenTests.swift. Rust's totals (176 songs checked, 5 of them faulting) become a check
// per case that the song faults exactly when it is one of the 5 faulting songs, and
// `theSetsAndTheFaultingSongs` for the set sizes.

import Testing
@testable import RBEngine
@testable import RBPlayer
import RBTestKit

/// The callback sizes, in frames, cycled after the play command. (`SIZES`)
private let sizes = [1, 441, 1000, 64, 4096, 7, 2048, 513]

/// The tables every engine of this file shares. (common `tables`)
private let tables = Tables()

/// The songs whose export faults: Rust's names that contain "wave127" or "patlen0_", all in
/// `diag`.
private let faulting: Set<String> = [
    "pcf_bp_wave127", "pcf_lp_wave127", "patlen0_303", "patlen0_808_off", "patlen0_909",
]

private struct Outcome {
    var name: String
    var faulted: Bool
    var playerFaultedCalls: UInt64
    var equal: Bool
    /// Equal before the export's chunk and the player's call that fault (a faulting song).
    var prefixEqual: Bool
    var shaOK: Bool
    var exportShaOK: Bool
}

/// Sends a command that must fit. (common `send`)
private func send(_ p: Player, _ c: Command) {
    #expect(p.send(c) == nil, "the command queue is full")
}

/// Runs `calls` engine calls (one 1024-frame callback each) and returns their output.
/// (common `run`)
@discardableResult
private func run(_ a: Audio, _ calls: Int) -> [Int16] {
    let n = 2 * a.callFrames
    var out = [Int16](repeating: 0, count: n * calls)
    var call = [Int16](repeating: 0, count: n)
    for c in 0..<calls {
        a.renderI16(&call)
        out.replaceSubrange(n * c..<n * (c + 1), with: call)
    }
    return out
}

/// (`check`)
private func check(_ e: CorpusEntry) throws -> Outcome {
    let name = e.label
    let s = corpusSong(e)
    let idle = e.idleBlocks
    #expect(idle % 16 == 0, "\(name): idle_blocks \(idle) is not a whole number of calls")
    // the offline export
    let eng = Engine(tables, Devices.implemented(samples: kit))
    let want = try exportSong(eng, s, idle)
    let faulted = eng.fault != nil
    // the frame of the loop where the export's first fault ends a block (0: before the loop)
    let faultFrame = eng.fault.map { f in
        Int(f.block > UInt64(idle) ? f.block - UInt64(idle) : 0) * 64
    }
    // the player
    let (p, a) = Player.make(tables, kit)
    #expect(a.callFrames == 1024)
    try p.load(s, samples: kit)
    run(a, Int(idle / 16))
    send(p, .stop)
    send(p, .locate(ExportRange(s.globals).loopStart))
    send(p, .play)
    var got = [Int16](repeating: 0, count: want.count)
    var at = 0
    cycle: while true {
        for n in sizes {
            if at == got.count {
                break cycle
            }
            let end = min(at + 2 * n, got.count)
            got.withUnsafeMutableBufferPointer { b in
                a.renderI16(UnsafeMutableBufferPointer(rebasing: b[at..<end]))
            }
            at = end
        }
    }
    let reference = e.wavSHA256
    // the export's chunk and the player's longest call before the fault are equal
    let k = faultFrame.map { f in
        max(f / Int(chunkFrames) * Int(chunkFrames) - sizes.max()!, 0)
    } ?? 0
    p.collectGarbage()
    return Outcome(
        name: name,
        faulted: faulted,
        playerFaultedCalls: p.snapshot().faultedCalls,
        equal: got == want,
        prefixEqual: got[..<(2 * k)] == want[..<(2 * k)],
        shaOK: wavSHA256(got) == reference,
        exportShaOK: wavSHA256(want) == reference)
}

/// The checks of the Rust test's loop over the outcomes, for one song.
private func expectOutcome(_ o: Outcome, _ e: CorpusEntry) {
    if o.faulted {
        #expect(
            o.name.contains("wave127") || o.name.contains("patlen0_"),
            "\(o.name): the export faults")
        #expect(o.playerFaultedCalls > 0, "\(o.name): the player reports no fault")
    } else {
        #expect(o.playerFaultedCalls == 0, "\(o.name)")
    }
    // Rust: `faulted.len() == 5`, here per song: it faults exactly when it is one of the five
    #expect(
        o.faulted == (e.set == "diag" && faulting.contains(e.name)),
        "\(o.name): faulted \(o.faulted)")
    // after a fault in the middle of the loop the player is silent where the export repeats its
    // last written chunk (OB-8): a deviation of the player, documented in the Rust repo's
    // docs/original_bugs.md OB-8 and docs/song_load.md 4.6
    #expect(
        o.equal || o.faulted && o.prefixEqual,
        "\(o.name): the player's output differs from the export")
    #expect(
        o.shaOK || o.faulted && o.exportShaOK,
        "\(o.name): the player's output differs from the reference")
}

@Suite struct ExportEqualTests {
    /// AC #3 of task-043, the `diag` and `app` songs.
    /// (`the_player_outputs_the_export_after_the_same_idle_count`)
    @Test(arguments: corpusEntries(["diag", "app"]))
    func thePlayerOutputsTheExportAfterTheSameIdleCount(_ e: CorpusEntry) throws {
        expectOutcome(try check(e), e)
    }

    /// AC #3 of task-043, the 8 shipped songs (sha256 references only), in release builds.
    /// (`the_player_outputs_the_export_after_the_same_idle_count`, the shipped set)
    @Test(
        .enabled(if: !debugBuild, "41 minutes of audio: run `swift test -c release`"),
        arguments: corpusEntries(["shipped"]))
    func thePlayerOutputsTheExportAfterTheSameIdleCountShipped(_ e: CorpusEntry) throws {
        expectOutcome(try check(e), e)
    }

    /// Rust's totals: 157 diag + 11 app + 8 shipped songs checked, of them 5 faulting, every
    /// one named "wave127" or "patlen0_" (`checked == 176`, `faulted.len() == 5`).
    @Test func theSetsAndTheFaultingSongs() {
        let all = corpusEntries(["diag", "app", "shipped"])
        #expect(all.count == 176)
        let named = all.filter { $0.name.contains("wave127") || $0.name.contains("patlen0_") }
        #expect(Set(named.map(\.label)) == Set(faulting.map { "diag/\($0)" }))
    }
}
