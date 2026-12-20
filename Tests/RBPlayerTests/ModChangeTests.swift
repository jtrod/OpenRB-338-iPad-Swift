// Follows crates/orb-player/tests/mod_change.rs: the
// Mods menu's mod change (task-056, `docs/rbm.md` section 14): song msg 19 swaps the drum
// machines' sample table of the song in place.

import Testing
@testable import RBEngine
@testable import RBPlayer
import RBTestKit

/// The tables every player of these tests shares. (common `tables`)
private let tables = Tables()

/// The diag song `name` of the corpus manifest.
private func diag(_ name: String) -> RBEngine.Song {
    corpusSong(corpusEntry("diag", name))
}

/// Sends a command that must fit. (common `send`)
private func send(_ p: Player, _ c: Command, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(p.send(c) == nil, "the command queue is full", sourceLocation: sourceLocation)
}

/// Runs `calls` engine calls (one 1024-frame callback each) and returns their output.
/// (common `run`)
@discardableResult
private func run(_ a: Audio, _ calls: Int) -> [Int16] {
    let n = 2 * callFramesDefault
    var out = [Int16](repeating: 0, count: n * calls)
    out.withUnsafeMutableBufferPointer { b in
        for c in 0..<calls {
            a.renderI16(UnsafeMutableBufferPointer(rebasing: b[c * n..<(c + 1) * n]))
        }
    }
    return out
}

/// `Player.load` of `s` with `samples` succeeded (Rust's `is_ok()`).
private func loads(_ p: Player, _ s: RBEngine.Song, _ samples: SampleSet = kit) -> Bool {
    do {
        try p.load(s, samples: samples)
        return true
    } catch {
        return false
    }
}

/// A kit of fresh samples (shared with nothing else): the built-in ones with `f` applied to
/// every value. (common `kit`)
private func kitOf(_ f: (Int16) -> Int16) -> SampleSet {
    try! SampleSet((firstSampleID...lastSampleID).map { id in Sample(audio: kit.get(id).audio.map(f)) })
}

/// (`peak`)
private func peak(_ x: some Collection<Int16>) -> Int32 {
    x.map { abs(Int32($0)) }.max() ?? 0
}

/// `s` loaded with the built-in kit and the first call made. (`player`)
private func player(_ s: RBEngine.Song, sourceLocation: SourceLocation = #_sourceLocation) -> (Player, Audio) {
    let (p, a) = Player.make(tables, kit)
    #expect(loads(p, s), sourceLocation: sourceLocation)
    run(a, 1)
    return (p, a)
}

@Suite struct ModChangeTests {
    /// On a new, stopped song the change is the same as building the song with the new mod: slot
    /// 6 on idle voices changes nothing, and the drums then play the new samples.
    /// (`a_mod_set_on_a_stopped_song_equals_building_with_it`)
    @Test func aModSetOnAStoppedSongEqualsBuildingWithIt() {
        let s = diag("full_mix")
        let half = kitOf { $0 / 2 }
        let (p, a) = player(s)
        #expect(p.setMod(half) == nil)
        send(p, .play)
        let changed = run(a, 80)

        let (q, b) = Player.make(tables, kit)
        #expect(loads(q, s, half))
        run(b, 1)
        send(q, .play)
        let built = run(b, 80)
        #expect(changed == built)

        // and the kit matters: the built-in one plays otherwise
        let (r, c) = player(s)
        send(r, .play)
        #expect(run(c, 80) != built)
    }

    /// On a playing song: the song plays on from where it is (the tick runs on as without the
    /// change), the voices that sounded stop at once, and the drums play the new samples from
    /// the next step on. The change hands back the old table and the voices' samples.
    /// (`a_mod_change_on_a_playing_song_keeps_its_place`)
    @Test func aModChangeOnAPlayingSongKeepsItsPlace() {
        let s = diag("drums_kit")
        let (p, a) = player(s)
        let (q, b) = player(s)
        send(p, .play)
        send(q, .play)
        let x = run(a, 40)
        #expect(x == run(b, 40))
        #expect(peak(x) > 1000)

        // a silent kit: from the call that applies it on, the drums output nothing
        #expect(p.setMod(kitOf { _ in 0 }) == nil)
        var ticks: [(Int32, Int32)] = []
        var out: [Int16] = []
        for _ in 0..<40 {
            out.append(contentsOf: run(a, 1))
            run(b, 1)
            let (sp, sq) = (p.snapshot(), q.snapshot())
            #expect(sp.playing && sp.generation == 1 && !sp.pending)
            ticks.append((sp.tick, sq.tick))
        }
        #expect(ticks.allSatisfy { $0.0 == $0.1 }, "\(ticks)")
        #expect(peak(out) == 0, "the song has no effect that would ring on")

        // the command's box came back (with the old tables and the voices' samples in it: the
        // engine's unit tests check its contents)
        #expect(p.collectGarbage() == 1)

        // back to the built-in kit: the drums sound again
        #expect(p.setMod(kit) == nil)
        #expect(peak(run(a, 40)) > 1000)
        #expect(p.snapshot().generation == 1)
    }
}
