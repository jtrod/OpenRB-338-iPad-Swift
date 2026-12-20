// Follows crates/orb-player/tests/garbage.rs (task-225):
// a full garbage queue holds back only the commands that hand a box back. A command that
// carries none is applied at once (`Audio.applyNow`) or in its turn (`Audio.drain`), and a
// song's Play while it is pending always finds the slot kept for it.
//
// The command list of `commands_without_a_box_pass_a_full_queue` leaves out `Command::Note` and
// `Command::Relocate`, the plugin's commands, which this port does not have.

import Testing
@testable import RBEngine
@testable import RBPlayer
import RBTestKit

/// The tables every player of these tests shares. (common `tables`)
private let tables = Tables()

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

/// `Player.load` of `s` with the built-in kit succeeded (Rust's `is_ok()`).
private func loads(_ p: Player, _ s: RBEngine.Song) -> Bool {
    do {
        try p.load(s, samples: kit)
        return true
    } catch {
        return false
    }
}

/// (`edit`)
private func edit(_ pattern: UInt8) -> Command {
    .pattern(device: .tr808, pattern: pattern, bytes: [UInt8](repeating: pattern, count: 194))
}

/// 128 pattern edits, sent before the callback runs (nothing collected in between). (`edits`)
private func edits(_ p: Player) {
    for k in 0..<128 {
        send(p, edit(UInt8(k % 32)))
    }
}

@Suite struct GarbageTests {
    /// (`commands_without_a_box_pass_a_full_queue`)
    @Test func commandsWithoutABoxPassAFullQueue() {
        let (p, a) = Player.make(tables, kit)
        edits(p)
        send(p, .tempo(99_000))
        a.drain()
        // the edits that fit were applied, the rest wait with the Tempo queued after them
        #expect(a.garbageSlots == garbagePerCommand - 1)
        #expect(a.currentSong.frame.seq.globals.tempo != 99_000)
        // a command without a box is applied at once
        #expect(a.applyNow(.tempo(123_000)) == nil)
        #expect(a.currentSong.frame.seq.globals.tempo == 123_000)
        // Rust's list also has `Command::Note { device: Tr808, note: 36, velocity: 100 }` and
        // `Command::Relocate(Tb303_1)`, the plugin's commands, not ported here
        for c: Command in [
            .play,
            .stop,
            .locate(0),
            .deviceParam(device: .tb303_1, ctrl: 1, value: 5),
        ] {
            #expect(a.roomFor(c))
            #expect(a.applyNow(c) == nil)
        }
        #expect(a.garbageSlots == garbagePerCommand - 1)
        // one with a box is not
        #expect(a.applyNow(edit(0)) != nil)
        // the queued ones follow once the UI side collects
        #expect(p.collectGarbage() == garbageRoom - 1)
        a.drain()
        p.collectGarbage()
        a.drain()
        #expect(a.currentSong.frame.seq.globals.tempo == 99_000)
    }

    /// (`a_pending_song_keeps_a_slot_for_its_play`)
    @Test func aPendingSongKeepsASlotForItsPlay() {
        let mix = corpusSong(corpusEntry("diag", "full_mix"))
        let (p, a) = Player.make(tables, kit)
        #expect(loads(p, mix))
        send(p, .play)
        run(a, 1)
        #expect(a.currentSong.playing)
        p.collectGarbage()
        // a song loaded over the playing one waits, then the edits fill the queue
        #expect(loads(p, mix))
        edits(p)
        a.drain()
        #expect(a.hasPending)
        // an edit takes GARBAGE_PER_COMMAND slots and the one kept for the Play
        #expect(a.garbageSlots == garbagePerCommand)
        #expect(!a.roomFor(edit(0)))
        #expect(a.applyNow(.play) == nil)
        #expect(!a.hasPending)
        #expect(a.currentSong.playing)
        #expect(a.garbageSlots == garbagePerCommand - 1)
        // still applied: commands without a box
        #expect(a.applyNow(.stop) == nil)
        #expect(!a.currentSong.playing)
    }
}
