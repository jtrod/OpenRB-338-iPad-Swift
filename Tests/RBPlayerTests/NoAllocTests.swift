// the audio callback allocates and frees
// nothing, and holds no lock. Follows crates/orb-player/tests/no_alloc.rs, counting with the
// test kit's `AllocCounter` (the C library's `malloc_logger`) where Rust has a counting global
// allocator.

import Foundation
import Testing
@testable import RBEngine
@testable import RBPlayer
import RBTestKit

/// The built-in kit with every sample mapped through `f`. (common `kit`)
private func kitOf(_ f: (Int16) -> Int16) -> SampleSet {
    try! SampleSet((firstSampleID...lastSampleID).map { Sample(audio: kit.get($0).audio.map(f)) })
}

/// Sends `c`, which must be queued. (common `send`)
private func send(_ p: Player, _ c: Command) {
    #expect(p.send(c) == nil)
}

/// `calls` engine calls through `renderI16`, armed; returns the allocations and frees. (`render`)
private func render(_ a: Audio, _ buf: inout [Int16], _ calls: Int) -> Int {
    let c = AllocCounter.count(stacks: 4) {
        for _ in 0..<calls {
            a.renderI16(&buf)
        }
    }
    if c.allocs + c.frees != 0 {
        Issue.record("\(c)\n\(c.stacks.map { $0.joined(separator: "\n") }.joined(separator: "\n--\n"))")
    }
    return c.allocs + c.frees
}

@Suite(.serialized) struct NoAllocTests {
    /// The counter sees an allocation and a free made while armed, and nothing made outside.
    /// (`the_counter_counts`)
    @Test(.enabled(if: AllocCounter.available, "malloc_logger is not available, or not called under the thread sanitizer"))
    func theCounterCounts() {
        let n = Int.random(in: 100...200)
        var kept: [Int] = []
        let c = AllocCounter.count {
            var a = [Int](repeating: 1, count: n)
            a[0] = 2
            kept = a
        }
        #expect(c.allocs >= 1, "\(c)")
        #expect(kept.count == n && kept[0] == 2)
        let d = AllocCounter.count {
            kept = []
        }
        #expect(d.frees >= 1, "\(d)")
        let e = AllocCounter.count {}
        #expect(e.allocs == 0 && e.frees == 0, "\(e)")
    }

    /// Every kind of command the port has, sent from the unarmed side between armed renders of
    /// songs that play every device, makes the callback allocate and free nothing. Release
    /// builds only (debug builds keep the engine's temporary arrays). Left out with the
    /// commands this port does not have: note mode's notes. Left out with cpal's output: the
    /// resampled, six-channel and mono `Output.fill` paths and the callback bookkeeping; the
    /// render block of this port's output is `renderF32`, checked at odd sizes instead.
    /// One round of every command on a player of its own first, unarmed: the runtime makes the
    /// type metadata of a generic use once per process, at its first use.
    /// (`the_callback_does_not_allocate`)
    @Test(
        .enabled(if: !debugBuild, "debug builds allocate: run `swift test -c release`"),
        .enabled(if: AllocCounter.available, "malloc_logger is not available, or not called under the thread sanitizer"))
    func theCallbackDoesNotAllocate() throws {
        _ = try session(armed: false)
        let events = try session(armed: true)
        #expect(events == 0, "the callback allocated or freed \(events) times")
    }

    /// The session of `theCallbackDoesNotAllocate`; renders armed when `armed`.
    func session(armed: Bool) throws -> Int {
        let mix = corpusSong(corpusEntry("diag", "full_mix"))
        let other = corpusSong(corpusEntry("diag", "delay_automated"))
        let (p, a) = Player.make(Tables(), kit)
        var buf = [Int16](repeating: 0, count: 2 * callFramesDefault)
        func r(_ calls: Int) -> Int {
            if armed {
                return render(a, &buf, calls)
            }
            for _ in 0..<calls {
                a.renderI16(&buf)
            }
            return 0
        }
        var events = r(4)
        // a song over the stopped empty song: it becomes current at once
        try p.load(mix, samples: kit)
        send(p, .play)
        events += r(40)
        #expect(p.snapshot().playing && p.snapshot().generation == 1)
        let mixer = { (ctrl: UInt8, value: UInt8) in Command.param(device: .mixer, ctrl: ctrl, value: value) }
        let cmds: [Command] = [
            .tempo(150_000),
            .shuffle(100),
            .vintage(true),
            .loopOn(true),
            .loopStart(768),
            .loopEnd(3 * 768),
            .param(device: .tb303_1, ctrl: 3, value: 20),
            .param(device: .tr808, ctrl: 1, value: 2),
            .param(device: .delay, ctrl: 3, value: 100),
            mixer(7, 0),
            mixer(1, 1),
            .master(90),
            .channelEnabled(channel: 2, on: false),
            .deviceData(device: .tb303_2, payload: other.devicePayload(.tb303_2)),
            // the panel's device messages (task-055)
            .deviceParam(device: .tb303_1, ctrl: 4, value: 30),
            .deviceParam(device: .pcf, ctrl: 1, value: 50),
            .mixerGlobal(id: 0, value: 80),
            .mixerGlobal(id: 2, value: 1),
            .mixerChannel(channel: 1, field: 2, value: 20),
            .patternField(device: .tr909, pattern: 0, field: 1, value: 8),
            .patternHeader(device: .tb303_2, pattern: 1, header: (1, 12)),
            .pattern(device: .tr808, pattern: 0, bytes: [UInt8](repeating: 1, count: 194)),
            .stepField(device: .tb303_1, pattern: 0, step: 2, field: 0, value: 7),
            .step(device: .tr909, pattern: 0, step: 3, bytes: (2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2)),
            .locate(2 * 768),
        ]
        for c in cmds {
            send(p, c)
            events += r(3)
        }
        // recording (task-057) in song mode over the two-bar loop above, through two loop wraps
        // (each merges), then record off (merges and chases)
        send(p, .songMode(true))
        send(p, .record(true))
        events += r(1)
        #expect(p.snapshot().recording)
        let before = a.currentSong.frame.seq.events(1).count
        for k in 0..<UInt32(300) {
            let v = UInt8(k % 128)
            send(p, .deviceParam(device: .tb303_1, ctrl: 2 + UInt8(k % 6), value: v))
            send(p, .deviceParam(device: .tr909, ctrl: UInt8(k % 30), value: v % 4))
            send(p, .mixerChannel(channel: UInt8(k % 4), field: 1 + UInt8(k % 4), value: v))
            events += r(1)
        }
        send(p, .record(false))
        events += r(1)
        #expect(!p.snapshot().recording)
        let seq = a.currentSong.frame.seq
        #expect(seq.events(1).count > before, "nothing was recorded")
        #expect((0..<9).allSatisfy { seq.recorded($0).isEmpty })
        // the callback copied the recorded tracks for the UI (`Player.tracks`)
        let copy = p.tracks()
        #expect(copy.merges > 0)
        for t in 0..<9 {
            #expect(Array(copy.events.list(t)) == Array(seq.events(t)))
        }
        // Edit's Initialize commands and their Undo (task-306), playing in song mode
        p.collectGarbage()
        let lists = Array(a.currentSong.frame.seq.events(1))
        send(p, .initLoop(PoolBox()))
        events += r(3)
        send(p, .initSong(PoolBox()))
        events += r(3)
        #expect(p.collectGarbage() == 1, "the snapshot initSong replaced")
        #expect(Array(a.currentSong.frame.seq.events(1)) != lists)
        send(p, .undoInit)
        events += r(3)
        #expect(p.collectGarbage() == 1, "the lists the Undo let go of")
        send(p, .undoInit)
        events += r(1)
        #expect(p.collectGarbage() == 0, "one level")
        // the Mods menu's change on the playing song (task-056), twice: the second lets go of a
        // kit only the song held, which would be freed if the callback released it
        #expect(p.setMod(kitOf { $0 / 2 }) == nil)
        events += r(20)
        #expect(p.setMod(kitOf { $0 / 3 }) == nil)
        events += r(1)
        #expect(p.collectGarbage() == 1)
        events += r(40)
        // the preview player (task-074): the startup sound, another one replacing it, msg 57's
        // stop, and one played to its end
        let short = Sample(audio: [Int16](repeating: 1000, count: 3000))
        #expect(p.startupSound(kit) == nil)
        events += r(2)
        #expect(a.previewPosition != nil)
        #expect(p.startupSound(kitOf { $0 / 2 }) == nil)
        events += r(2)
        #expect(p.collectGarbage() == 1)
        send(p, .previewStop)
        events += r(1)
        #expect(a.previewPosition == nil)
        send(p, .preview(Preview(short)))
        events += r(4)
        #expect(a.previewPosition == nil)
        // a song over the playing one: pending, then Play switches
        try p.load(other, samples: kit)
        events += r(3)
        #expect(p.snapshot().pending)
        send(p, .play)
        events += r(20)
        #expect(!p.snapshot().pending && p.snapshot().generation == 2)
        // pattern mode and back, stop, a song over the stopped one
        send(p, .songMode(false))
        events += r(20)
        send(p, .songMode(true))
        send(p, .stop)
        events += r(3)
        try p.load(mix, samples: kit)
        send(p, .play)
        events += r(20)
        #expect(p.snapshot().generation == 3)
        // what it handed back (the last replaced song) is released here
        #expect(p.collectGarbage() == 1)
        // the output's render block: f32, odd sizes
        var left = [Float](repeating: 0, count: 5000)
        var right = [Float](repeating: 0, count: 5000)
        let f32 = AllocCounter.count {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { rr in
                    for k in [1, 512, 3000, 7, 2048, 1000, 4096, 5000] {
                        a.renderF32(left: l.baseAddress!, right: rr.baseAddress!, frames: k)
                    }
                }
            }
        }
        if armed {
            events += f32.allocs + f32.frees
            #expect(f32.allocs + f32.frees == 0, "renderF32: \(f32)")
        }
        return events
    }

    /// Nothing a command lets go of is released in the callback: each object is still alive
    /// after the renders that let go of it, and gone once the UI side collects. Not a Rust
    /// test (Rust's allocator count covers it).
    @Test func nothingIsFreedInTheCallback() throws {
        let (p, a) = Player.make(Tables(), kit)
        var buf = [Int16](repeating: 0, count: 2 * callFramesDefault)
        let mix = corpusSong(corpusEntry("diag", "full_mix"))
        var weak: [() -> AnyObject?] = []
        // queued straight onto the command queue: `Player.send` collects first
        func send(_ p: Player, _ c: Command) {
            #expect(p.commands.push(c) == nil)
        }
        // every object is made in this closure, so that only the player holds it afterwards
        try { () throws in
        // the empty song, which the first song replaces (it goes back)
        weak.append({ [weak e = a.currentSong] in e })
        let first = try p.build(mix, samples: kit)
        weak.append({ [weak first] in first })
        send(p, .load(first))
        send(p, .play)
        a.renderI16(&buf)
        // a pending song replaced by another, which Play switches to (the first goes back)
        let second = try p.build(mix, samples: kit)
        weak.append({ [weak second] in second })
        send(p, .load(second))
        send(p, .load(try p.build(mix, samples: kit)))
        a.renderI16(&buf)
        send(p, .play)
        // the mod change, the previews, the Initialize snapshots and the Undo
        let swap = ModSwap(kitOf { $0 / 2 })
        weak.append({ [weak swap] in swap })
        send(p, .mod(swap))
        let pv = Preview(Sample(audio: [Int16](repeating: 5, count: 100)))
        weak.append({ [weak pv] in pv })
        send(p, .preview(pv))
        send(p, .preview(Preview(Sample(audio: [1]))))
        send(p, .songMode(true))
        let box = PoolBox()
        weak.append({ [weak box] in box })
        send(p, .initSong(box))
        send(p, .initLoop(PoolBox()))
        send(p, .undoInit)
        // a waiting song dropped by nextClear
        let waiting = try p.build(mix, samples: kit)
        weak.append({ [weak waiting] in waiting })
        send(p, .next(id: 1, song: waiting))
        send(p, .nextClear)
        }()
        for _ in 0..<4 {
            a.renderI16(&buf)
        }
        // what was let go of is alive, held by the garbage queue
        for (i, w) in weak.enumerated() {
            #expect(w() != nil, "object \(i) was released in the callback")
        }
        #expect(p.collectGarbage() > 0)
        for (i, w) in weak.enumerated() {
            #expect(w() == nil, "object \(i) is still alive after the collect")
        }
    }

    /// No lock type in the code the callback runs: the player's sources and the engine's.
    /// (`the_callback_crates_hold_no_lock`, with the lock types Swift has)
    @Test func theCallbackCratesHoldNoLock() throws {
        var bad: [String] = []
        for dir in ["Sources/RBPlayer", "Sources/RBEngine"] {
            let root = engineRepoRoot.appendingPathComponent(dir)
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
            for case let url as URL in files where url.pathExtension == "swift" {
                // the output's own file runs no lock in its render block, but AVFAudio's
                // setup is not the callback: it is checked like the rest
                let text = try String(contentsOf: url, encoding: .utf8)
                for w in [
                    "NSLock", "NSRecursiveLock", "NSCondition", "Mutex", "os_unfair_lock",
                    "OSAllocatedUnfairLock", "pthread_mutex", "pthread_rwlock", "pthread_cond",
                    "DispatchQueue.sync", ".sync {", "DispatchSemaphore", "DispatchGroup",
                    "@MainActor",
                ] where text.contains(w) {
                    bad.append("\(url.lastPathComponent): \(w)")
                }
                // an actor declaration (not the word in "factor")
                if text.range(of: #"(^|\n)\s*(public |final |private |internal )*actor [A-Z]"#,
                              options: .regularExpression) != nil {
                    bad.append("\(url.lastPathComponent): actor")
                }
            }
        }
        #expect(bad.isEmpty, "\(bad)")
    }
}
