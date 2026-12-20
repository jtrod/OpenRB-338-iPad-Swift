// crates/orb-engine/src/seq/merge_tests.rs (task-084): the one-pass
// merge's equivalence with the insert-by-insert merge it replaced. Not ported: `merge_timing`, an
// ignored timing printout . The capacity is checked as at least
// `poolNodes`.

import Testing
@testable import RBEngine
import RBTestKit

/// A small deterministic generator (xorshift64*).
struct Rng {
    var state: UInt64

    init(_ seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 0x2545_F491_4F6C_DD1D
    }

    /// In `0..n`.
    mutating func below(_ n: UInt64) -> UInt64 {
        next() % n
    }
}

/// The merge as task-057 wrote it, one insert / remove per node: the reference the one-pass
/// `Track.merge` must match node for node.
func mergeReference(_ tr: inout Track, _ pool: inout Pool, _ t: Int32) {
    let ev = tr.list
    let rec = tr.rec
    var marked = [Bool](repeating: false, count: 128)
    var value = [UInt8](repeating: 0xFF, count: 128)
    var r = 0
    var i = 0
    func at(_ k: Int, _ j: Int) -> Event {
        let l = pool.list(k)
        return l[l.startIndex + j]
    }
    while i < pool.list(ev).count && t >= at(ev, i).tick {
        let m = at(ev, i)
        let recordedCount = pool.list(rec).count
        while r < recordedCount && at(rec, r).tick <= m.tick {
            marked[Int(at(rec, r).ctrl) & 127] = true
            r += 1
        }
        let c = Int(m.ctrl) & 127
        value[c] = m.value
        if marked[c] && m.tick != 0 {
            pool.remove(ev, i)
            if i < tr.nextIndex {
                tr.nextIndex -= 1
            }
        } else {
            i += 1
        }
    }
    let recordedCount = pool.list(rec).count
    while r < recordedCount && t >= at(rec, r).tick {
        marked[Int(at(rec, r).ctrl) & 127] = true
        r += 1
    }
    for c in UInt8(0)..<128 {
        if !marked[Int(c)] {
            continue
        }
        let back = tr.quantise(t &+ 1, c)
        if !pool.list(ev).contains(where: { $0.tick == back && $0.ctrl == c }) {
            _ = tr.insertPooled(&pool, back, c, value[Int(c)])
        }
    }
    for k in 0..<r {
        let e = at(rec, k)
        _ = tr.insertPooled(&pool, e.tick, e.ctrl, e.value)
    }
    pool.clear(rec)
    tr.hold = [Bool](repeating: false, count: 128)
}

/// `Sequencer.mergeAll` with `mergeReference`.
func mergeAllReference(_ s: inout Sequencer, _ t: Int32) {
    if (0..<trackCount).contains(where: { !s.recorded($0).isEmpty }) {
        s.merges += 1
    }
    for k in 0..<s.tracks.count {
        mergeReference(&s.tracks[k], &s.pool, t)
    }
    s.revision += 1
}

/// A song of about `n` events on the nine tracks over `bars` bars (ticks on the 24-tick grid,
/// controllers `0..ctrls`), the 303s' controllers 0 and 1 quantised to a bar.
func randomSong(_ rng: inout Rng, _ n: Int, _ bars: UInt64, _ ctrls: UInt64) -> Sequencer {
    var s = Sequencer()
    for i in [1, 2] {
        s.tracks[i].setQuant(0, 32)
        s.tracks[i].setQuant(1, 32)
    }
    for tr in 0..<trackCount {
        var events: [TrackEvent] = []
        for _ in 0..<(n / trackCount) {
            let tick = 24 * UInt32(rng.below(bars * 32))
            let ctrl = UInt8(rng.below(ctrls))
            let value = UInt8(rng.below(128))
            events.append(TrackEvent(tick: tick, ctrl: ctrl, value: value))
        }
        addChunked(&s, tr, events)
    }
    s.globals.songMode = 1
    s.globals.byte2 = 1
    return s
}

/// `events.chunks(1284)` through `addEvents`.
func addChunked(_ s: inout Sequencer, _ track: Int, _ events: [TrackEvent]) {
    var k = 0
    while k < events.count {
        let end = min(k + batchEvents, events.count)
        _ = s.addEvents(track, events[k..<end])
        k = end
    }
}

/// `n` panel moves through the record hook at ticks up to `t`, on random tracks and
/// controllers below `ctrls`, playing or stopped, the loop `wrap` on or off.
func recordMoves(
    _ s: inout Sequencer, _ rng: inout Rng, _ n: Int, _ t: Int32, _ ctrls: UInt64, _ wrap: (UInt32, UInt32)?
) {
    for _ in 0..<n {
        s.globals.play = UInt8(min(rng.below(4), 1))
        if let (start, end) = wrap {
            s.globals.loopOn = 1
            s.globals.loopStart = start
            s.globals.loopEnd = end
        } else {
            s.globals.loopOn = 0
        }
        s.pos = Double(rng.below(UInt64(t) + 1))
        let d = Device.all[Int(rng.below(UInt64(trackCount)))]
        let ctrl = UInt8(rng.below(ctrls))
        let value = UInt8(rng.below(256))
        s.recordHook(d, ctrl, value)
    }
    s.globals.play = 1
}

/// Chases every track to a random tick, so that the applied pointers are anywhere.
func chaseSomewhere(_ s: inout Sequencer, _ rng: inout Rng, _ ticks: UInt64) {
    for k in 0..<s.tracks.count {
        _ = s.tracks[k].chase(s.pool, Int32(rng.below(ticks)))
    }
}

/// Fills the pool (track 8's list, behind the others) down to `left` free nodes.
func fillPool(_ s: inout Sequencer, _ left: Int) {
    let count = max(s.freeNodes - left, 0)
    let fill = (0..<UInt32(count)).map { i in
        TrackEvent(tick: 24 * (30_000 + i / 128), ctrl: UInt8(i % 128), value: 1)
    }
    addChunked(&s, 8, fill)
}

@Suite struct MergeTests {
    /// The one-pass merge gives what the insert-by-insert one gives: the same pool (every list,
    /// node for node), applied pointers, hold masks and counters; over random songs, recordings
    /// (playing or stopped, the loop wrap's tick rule), merge ticks, and pools down to their last
    /// nodes, where the merge's inserts are refused. 400 cases.
    @Test func theMergeMatchesTheReference() {
        var rng = Rng(0x0123_4567_89AB_CDEF)
        for c in 0..<400 {
            let ctrls: UInt64 = [3, 8, 40, 128][c % 4]
            let n = Int(rng.below(3000))
            let bars = 1 + rng.below(16)
            var s = randomSong(&rng, n, bars, ctrls)
            let t = Int32(rng.below(16 * 768))
            var wrap: (UInt32, UInt32)?
            if rng.below(2) == 0 {
                let start = UInt32(rng.below(8)) * 24 + UInt32(rng.below(30))
                wrap = (start, start + UInt32(rng.below(4096)))
            }
            let moves = Int(rng.below(2500))
            recordMoves(&s, &rng, moves, t + 400, ctrls, wrap)
            if c % 5 == 4 {
                fillPool(&s, Int(rng.below(40)))
            }
            chaseSomewhere(&s, &rng, 16 * 768)
            var want = s
            mergeAllReference(&want, t)
            s.mergeAll(t)
            #expect(s == want, "case \(c)")
            #expect(s.pool.nodes.capacity >= poolNodes, "case \(c)")
        }
    }

    /// The same with more new nodes on one track than `mergeChunk`, so that the merge moves them
    /// into the list in several chunks, later chunks replacing values in earlier ones; the pool
    /// running out of nodes before, within and after the second chunk.
    @Test func aMergeOfSeveralChunksMatchesTheReference() {
        var rng = Rng(0xFEED_FACE_0000_0084)
        for c in 0..<8 {
            var s = randomSong(&rng, 3000, 16, 128)
            let t = 12 * 768 + Int32(rng.below(768))
            s.globals.play = 0
            for _ in 0..<12_000 {
                s.pos = Double(rng.below(16 * 768))
                let d: Device = [.mixer, .tb303_1][Int(rng.below(2))]
                let ctrl = UInt8(rng.below(128))
                let value = UInt8(rng.below(256))
                s.recordHook(d, ctrl, value)
            }
            if c >= 4 {
                fillPool(&s, [mergeChunk + 50, mergeChunk / 2, 2 * mergeChunk + 7, 3][c - 4])
            }
            chaseSomewhere(&s, &rng, 16 * 768)
            var want = s
            mergeAllReference(&want, t)
            s.mergeAll(t)
            #expect(s == want, "case \(c)")
        }
    }
}
