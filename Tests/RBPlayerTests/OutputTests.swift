// the output's samples, through the `AVAudioEngine` graph
// in its offline (manual rendering) form at 44.1 kHz. Not Rust tests: the Rust output is cpal's.

import Testing
@testable import RBEngine
@testable import RBPlayer
import RBTestKit

/// `frames` frames of `out`, in calls of `size` frames, as int16 (each sample times 32768, which
/// must be a whole number).
private func pull(_ out: Output, _ frames: Int, _ size: Int) throws -> [Int16] {
    var got: [Int16] = []
    got.reserveCapacity(2 * frames)
    var left = frames
    while left > 0 {
        let n = min(size, left)
        let (l, r) = try out.render(frames: n)
        for i in 0..<n {
            let a = l[i] * 32768
            let b = r[i] * 32768
            #expect(a == a.rounded() && b == b.rounded(), "not an int16 sample")
            got.append(Int16(a))
            got.append(Int16(b))
        }
        left -= n
    }
    return got
}

/// A player playing `name` from its start, with its offline output.
private func playing(_ name: String) throws -> (Player, Output) {
    let (p, a) = Player.make(Tables(), kit)
    try p.load(corpusSong(corpusEntry("diag", name)), samples: kit)
    #expect(p.send(.play) == nil)
    return (p, try Output(offline: a))
}

@Suite(.serialized) struct OutputTests {
    /// A corpus song played through the output as the export plays it (the idle calls, then
    /// stop, locate to the loop start and play): every sample times 32768 equals the export's.
    @Test func theOutputEqualsTheExport() throws {
        let e = corpusEntry("diag", "full_mix")
        let s = corpusSong(e)
        let want = try exportSong(Engine(Tables(), Devices.implemented(samples: kit)), s, e.idleBlocks)
        let (p, a) = Player.make(Tables(), kit)
        try p.load(s, samples: kit)
        let out = try Output(offline: a)
        _ = try pull(out, Int(e.idleBlocks) * 64, 4096)
        #expect(p.send(.stop) == nil)
        #expect(p.send(.locate(ExportRange(s.globals).loopStart)) == nil)
        #expect(p.send(.play) == nil)
        let got = try pull(out, want.count / 2, 4096)
        #expect(got == want)
    }

    /// Render sizes of 1, 512, 1156 and 4096 frames give the samples of 1024-frame renders.
    @Test func anyRenderSize() throws {
        let frames = 3 * 4096 + 100
        let want = try pull(try playing("full_mix").1, frames, 1024)
        #expect(want.contains { $0 != 0 })
        for size in [1, 512, 1156, 4096] {
            #expect(try pull(try playing("full_mix").1, frames, size) == want, "size \(size)")
        }
    }

    /// Started, stopped and started again, the output continues the song where it was, and a
    /// command sent while it was stopped applies.
    @Test func startStopAndStartAgain() throws {
        let want = try pull(try playing("full_mix").1, 8192, 1024)
        let (p, out) = try playing("full_mix")
        var got = try pull(out, 4096, 1024)
        out.stop()
        try out.start()
        got += try pull(out, 4096, 1024)
        #expect(got == want)
        #expect(p.send(.tempo(150_000)) == nil)
        out.stop()
        try out.start()
        _ = try pull(out, 2048, 1024)
        #expect(p.snapshot().tempo == 150_000 && p.snapshot().playing)
    }
}
