// Follows crates/orb-player/tests/load_refused.rs
// (task-088): a song above the node pool (100000 events) is refused by `Player.build` and
// `Player.load`, and nothing is queued (docs/song_load.md section 5.2).

import Testing
@testable import RBEngine
@testable import RBPlayer
import RBSong
import RBTestKit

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

/// A song of 101000 events on two tracks, generated (values alternate per position, so that no
/// stop prune frees nodes; as `aFileAboveThePoolIsRefused` in RBEngineTests). (`big_song`)
private func bigSong() -> RBEngine.Song {
    func events(_ n: UInt32, _ ctrls: [UInt8]) -> [RBSong.Event] {
        (0..<n).map { i in
            RBSong.Event(pos: i / 2, ctrl: ctrls[Int(i % 2)], value: UInt8(i / 2 % 2) + 1)
        }
    }
    var f = RBSong.Song.empty()
    f.tracks[5].events = events(60_000, [3, 4])
    f.tracks[6].events = events(41_000, [1, 2])
    return try! RBEngine.convert(f)
}

@Suite struct LoadRefusedTests {
    /// (`a_song_above_the_pool_is_refused_and_not_queued`)
    @Test func aSongAboveThePoolIsRefusedAndNotQueued() throws {
        let s = bigSong()
        #expect(s.tracks.map { $0.count }.reduce(0, +) > 100_000)
        let (p, a) = Player.make(Tables(), kit)
        run(a, 2)
        let generation = p.snapshot().generation
        var refused: LoadRefused?
        do {
            _ = try p.build(s, samples: kit)
        } catch {
            refused = error
        }
        let r = try #require(refused, "refused")
        #expect((r.track, r.first, r.count) == (6, 31 * 1284, 41_000 % 1284))
        #expect(LoadRefused.alert == "There is not enough memory for opening the Song.")
        do {
            try p.load(s, samples: kit)
            Issue.record("loaded")
        } catch {
            switch error {
            case .refused(let r2): #expect(r2 == r)
            case .queue: Issue.record("\(error)")
            }
        }
        // nothing was queued: the callback keeps the song it had
        run(a, 2)
        #expect(p.snapshot().generation == generation)
    }
}
