// the engine's render
// allocates and frees nothing in a release build, so the player's audio callback can run it.
// Not a Rust test: Rust's engine allocates nothing by construction (fixed arrays), and
// no_alloc.rs checks it through the player. Debug builds keep the close port's temporary arrays.

import Testing
@testable import RBEngine
import RBTestKit

@Suite(.serialized) struct EngineNoAllocTests {
    /// Songs that run every device: the full mix (both 303s, the drums, every effect), the
    /// drum kit, the PCF on a 303 and on the 909, the compressor on a channel and on the master,
    /// and a short loop (its wraps and chases).
    static let songs = [
        "full_mix", "drums_kit", "pcf_lp_wave64", "pcf_on_909", "comp_ch_808",
        "comp_master_a100_t10", "loop_bar1", "loop_chase", "mixer_pcf_switch",
    ]

    /// Every call of a song playing for 200 calls (about 4.6 s: loop wraps, pattern changes and
    /// the song end where they fall), then stopped, renders without allocating.
    @Test(
        .enabled(if: !debugBuild, "debug builds allocate: run `swift test -c release`"),
        .enabled(if: AllocCounter.available, "malloc_logger is not available, or not called under the thread sanitizer"),
        arguments: songs)
    func engineRenderAllocatesNothing(_ name: String) throws {
        let e = Engine(Tables(), Devices.implemented(samples: kit))
        try e.load(corpusSong(corpusEntry("diag", name)))
        var buf = [Int16](repeating: 0, count: 2 * 1024)
        // from the first call after the load, as the player's callback takes a built engine:
        // stopped, then playing
        let playing = AllocCounter.count(stacks: 16) {
            e.render(&buf, 1024)
            e.play()
            for _ in 0..<200 {
                e.render(&buf, 1024)
            }
        }
        #expect(playing.allocs == 0 && playing.frees == 0, "\(name) playing: \(playing)\n\(playing.stacks.map { $0.joined(separator: "\n") }.joined(separator: "\n--\n"))")
        e.stop()
        let stopped = AllocCounter.count(stacks: 16) {
            for _ in 0..<20 {
                e.render(&buf, 1024)
            }
        }
        #expect(stopped.allocs == 0 && stopped.frees == 0, "\(name) stopped: \(stopped)\n\(stopped.stacks.map { $0.joined(separator: "\n") }.joined(separator: "\n--\n"))")
    }

    /// Every engine entry point the player's commands call, run between renders of
    /// a playing song, allocates and frees nothing: what a command brings is made beforehand,
    /// and what it lets go of is kept here. One unarmed round first, as the player's first
    /// commands would make the runtime's type metadata (made once per process).
    @Test(
        .enabled(if: !debugBuild, "debug builds allocate: run `swift test -c release`"),
        .enabled(if: AllocCounter.available, "malloc_logger is not available, or not called under the thread sanitizer"))
    func engineCommandsAllocateNothing() throws {
        let e = Engine(Tables(), Devices.implemented(samples: kit))
        try e.load(corpusSong(corpusEntry("diag", "full_mix")))
        var buf = [Int16](repeating: 0, count: 2 * 1024)
        let rounds = 2
        // what the commands bring, made unarmed
        let payloads = (0..<rounds).map { r in
            Device.all.map { d in [UInt8](repeating: UInt8(1 + r), count: d.dataLen) }
        }
        // (a length of 16: a length of 0 faults, and Swift Testing captures a backtrace, which
        // allocates, at every throw)
        let pats = (0..<rounds).map { _ in
            [UInt8](repeating: 0, count: Tb303Device.patternLen).enumerated().map { $0 == 1 ? 16 : $1 }
        }
        let steps = [UInt8](repeating: 1, count: 12)
        let boxes = (0..<(2 * rounds)).map { _ in PoolBox() }
        var retired = (0..<rounds).map { _ in Retired() }
        let sets = (0..<rounds).map { _ in kit }
        // what they let go of, kept
        var kept = [PoolBox?](repeating: nil, count: 8)
        var k = 0
        func round(_ r: Int) {
            e.play()
            e.render(&buf, 1024)
            for d in Device.all {
                e.deviceData(d, payloads[r][Int(d.id)])
            }
            e.render(&buf, 1024)
            e.setSongMode(1)
            e.setRecord(1)
            e.setParam(.tb303_1, 3, 50)
            e.deviceParam(.tr808, 4, 60)
            e.deviceParam(.delay, 3, 70)
            e.mixerGlobal(0, 90)
            e.mixerChannel(1, 2, 40)
            e.render(&buf, 1024)
            e.setRecord(0)
            e.patternField(.tb303_1, 0, 1, 16)
            e.patternHeader(.tr909, 1, (0, 16))
            e.pattern(.tb303_2, 2, pats[r])
            e.stepField(.tr808, 0, 3, 2, 1)
            e.step(.tr909, 0, 4, steps)
            e.setTempo(130_000)
            e.setShuffle(30)
            e.setVintage(1)
            e.setLoopOn(1)
            e.setLoopStart(768)
            e.setLoopEnd(2 * 768)
            e.setStopAtLoopEnd(true)
            e.render(&buf, 1024)
            e.setStopAtLoopEnd(false)
            kept[k] = e.keepUndo(boxes[2 * r]); k += 1
            e.initSong()
            kept[k] = e.keepUndo(boxes[2 * r + 1]); k += 1
            e.initLoop()
            kept[k] = e.undoInit(); k += 1
            e.render(&buf, 1024)
            e.setSamples(sets[r], &retired[r])
            e.render(&buf, 1024)
            e.locate(3 * 768)
            e.render(&buf, 1024)
            e.stop()
            e.render(&buf, 1024)
            e.setSongMode(0)
            e.play()
            e.render(&buf, 1024)
            e.halt()
            e.frame.devices.silenceAll()
            e.render(&buf, 1024)
        }
        round(0)
        let c = AllocCounter.count(stacks: 16) {
            round(1)
        }
        #expect(c.allocs == 0 && c.frees == 0, "\(c)\n\(c.stacks.map { $0.joined(separator: "\n") }.joined(separator: "\n--\n"))")
        withExtendedLifetime((kept, retired, boxes, payloads, pats)) {}
    }
}
