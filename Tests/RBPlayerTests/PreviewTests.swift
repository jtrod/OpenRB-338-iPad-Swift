// Follows crates/orb-player/tests/preview.rs: the preview
// player (task-074, `docs/export_state.md` section 8): top-level msg 58 plays a mod's startup
// sound, mixed after the song in each call; msg 57 clears it.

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

/// `base` with the preview `audio` mixed into each of its calls from its start, as the
/// callback does. (`mixed`)
private func mixed(_ base: ArraySlice<Int16>, _ audio: ArraySlice<Int16>) -> [Int16] {
    var out = Array(base)
    var pos = 0
    out.withUnsafeMutableBufferPointer { b in
        var i = 0
        while i < b.count {
            let end = min(i + 2 * callFramesDefault, b.count)
            pos = mixPreview(UnsafeMutableBufferPointer(rebasing: b[i..<end]), audio, pos)
            i = end
        }
    }
    return out
}

/// (`preview`)
private func preview(_ v: [Int16]) -> Command {
    .preview(Preview(Sample(audio: v)))
}

@Suite struct PreviewTests {
    /// The built-in startup sound over the new empty song and over a playing song: the output is
    /// the song's plus the preview, call by call, until the sample ends.
    /// (`the_startup_sound_is_mixed_after_the_song`)
    @Test func theStartupSoundIsMixedAfterTheSong() {
        let s = kit
        let audio = s.get(startupSampleID).audio
        #expect(audio.count > callFramesDefault, "a startup sound longer than a call")
        let calls = (audio.count + callFramesDefault - 1) / callFramesDefault + 3
        let c = 2 * callFramesDefault

        let (_, a) = Player.make(tables, s)
        let base = run(a, 1 + calls)
        let (p, b) = Player.make(tables, s)
        var got = run(b, 1)
        #expect(p.startupSound(s) == nil)
        got.append(contentsOf: run(b, calls))
        #expect(b.previewPosition == nil, "cleared at the end")
        #expect(Array(got[..<c]) == Array(base[..<c]))
        #expect(Array(got[c...]) == mixed(base[c...], audio))
        #expect(got != base)

        let mix = corpusSong(corpusEntry("diag", "full_mix"))
        let playing = { (withPreview: Bool) -> [Int16] in
            let (p, a) = Player.make(tables, s)
            var loaded = true
            do {
                try p.load(mix, samples: s)
            } catch {
                loaded = false
            }
            #expect(loaded)
            send(p, .play)
            var out = run(a, 5)
            if withPreview {
                #expect(p.startupSound(s) == nil)
            }
            out.append(contentsOf: run(a, calls))
            return out
        }
        let base2 = playing(false)
        let got2 = playing(true)
        #expect(Array(got2[..<(5 * c)]) == Array(base2[..<(5 * c)]))
        #expect(Array(got2[(5 * c)...]) == mixed(base2[(5 * c)...], audio))
    }

    /// Msg 58 again restarts from the start with the new sample; msg 57 clears it at once.
    /// (`a_new_preview_restarts_and_stop_clears`)
    @Test func aNewPreviewRestartsAndStopClears() {
        let s = kit
        let c = 2 * callFramesDefault
        let (_, a) = Player.make(tables, s)
        let base = run(a, 7)
        let one: [Int16] = (0..<Int32(3 * callFramesDefault)).map { Int16($0 % 2000) }
        let two = [Int16](repeating: -1000, count: 5000)
        let (p, b) = Player.make(tables, s)
        send(p, preview(one))
        var got = run(b, 2)
        #expect(b.previewPosition == 2 * callFramesDefault)
        // the second replaces the first, from its start; the first's box comes back
        send(p, preview(two))
        got.append(contentsOf: run(b, 2))
        #expect(p.collectGarbage() == 1)
        #expect(b.previewPosition == 2 * callFramesDefault)
        send(p, .previewStop)
        got.append(contentsOf: run(b, 3))
        #expect(b.previewPosition == nil)

        var want = mixed(base[..<(2 * c)], one[...])
        want.append(contentsOf: mixed(base[(2 * c)..<(4 * c)], two[...]))
        want.append(contentsOf: base[(4 * c)...])
        #expect(got == want)
    }
}
