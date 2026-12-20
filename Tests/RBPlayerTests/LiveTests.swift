// the player's live behavior. Follows
// crates/orb-player/tests/live.rs (task-043, AC #1): transport, pattern and song mode, live
// parameters sent from another thread, the pattern latch, the mute, the song switch, the
// readback, the mixer's constructor track (task-034), the stop at the loop end (task-347) and
// the waiting song (task-354).
//
// Not ported: `a_resampler_error_gives_silence_and_is_counted` and
// `the_resampled_output_follows_the_engine`, which test the Rust output's resampler (rubato);
// this port's output runs at 44.1 kHz and has none.
//
// The helpers of tests/common/mod.rs (`run`, `send`, `song`, `tables`, `samples`) are private
// to each test file here, as the files of this target are ported side by side.

import Dispatch
import Foundation
import Synchronization
import Testing
@testable import RBEngine
@testable import RBPlayer
import RBTestKit

/// Ticks per bar. (`BAR`)
private let bar: Int32 = 768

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

/// `Player.load` of `s` with the built-in kit succeeded (Rust's `is_ok()`).
private func loads(_ p: Player, _ s: RBEngine.Song) -> Bool {
    do {
        try p.load(s, samples: kit)
        return true
    } catch {
        return false
    }
}

/// A player with `s` loaded and the first call made. (`player`)
private func player(_ s: RBEngine.Song, sourceLocation: SourceLocation = #_sourceLocation) -> (Player, Audio) {
    let (p, a) = Player.make(tables, kit)
    #expect(loads(p, s), sourceLocation: sourceLocation)
    run(a, 1)
    #expect(p.snapshot().generation == 1, sourceLocation: sourceLocation)
    return (p, a)
}

/// Engine calls until the snapshot's tick reaches `tick` (at most `max` calls). (`run_to`)
private func runTo(
    _ p: Player, _ a: Audio, _ tick: Int32, _ max: Int, sourceLocation: SourceLocation = #_sourceLocation
) {
    for _ in 0..<max {
        if p.snapshot().tick >= tick {
            return
        }
        run(a, 1)
    }
    Issue.record("tick \(tick) not reached: \(p.snapshot().tick)", sourceLocation: sourceLocation)
}

/// (`peak`)
private func peak(_ x: some Collection<Int16>) -> Int32 {
    x.map { abs(Int32($0)) }.max() ?? 0
}

/// A flag shared with the audio thread.
private final class Flag: Sendable {
    let value = Atomic<Bool>(false)
}

/// One call's output and the snapshot's `(loopEnds, playing, tick)` after it. (`LoopCall`)
private typealias LoopCall = ([Int16], (UInt32, Bool, Int32))

/// Renders `calls` calls of the diag song looping over bars 0..2 from a Play, with the stop at
/// the loop end `stop`; the output of each call and the snapshot's `(loopEnds, playing, tick)`
/// after it. (`loop_render`)
private func loopRender(_ stop: Bool, _ calls: Int) -> [LoopCall] {
    let (p, a) = player(diag("303_slide_accent"))
    send(p, .loopStart(0))
    send(p, .loopEnd(2 * UInt32(bar)))
    send(p, .loopOn(true))
    send(p, .stopAtLoopEnd(stop))
    send(p, .play)
    return (0..<calls).map { _ in
        let out = run(a, 1)
        let s = p.snapshot()
        return (out, (s.loopEnds, s.playing, s.tick))
    }
}

/// A player with the diag song looping over bars 0..2, the stop at the loop end on, playing.
/// (`stopping_player`)
private func stoppingPlayer(sourceLocation: SourceLocation = #_sourceLocation) -> (Player, Audio) {
    let (p, a) = player(diag("303_slide_accent"), sourceLocation: sourceLocation)
    send(p, .loopStart(0))
    send(p, .loopEnd(2 * UInt32(bar)))
    send(p, .loopOn(true))
    send(p, .stopAtLoopEnd(true))
    send(p, .play)
    run(a, 1)
    #expect(p.snapshot().stopAtLoopEnd, sourceLocation: sourceLocation)
    return (p, a)
}

/// One call's output and the snapshot after it. (`Call`)
private typealias Call = ([Int16], Snapshot)

/// Renders the diag song looping over bars 0..2 with the stop at the loop end on, from a Play,
/// to the loop end (at most 240 calls) and one call more, with `next` as the waiting song
/// (task-354), dropped again by `.nextClear` when `clear`; the output of each call and the
/// snapshot after it. (`waiting_render`)
private func waitingRender(_ next: RBEngine.Song?, _ clear: Bool) throws -> [Call] {
    let (p, a) = stoppingPlayer()
    if let s = next {
        let e = try p.build(s, samples: kit)
        send(p, .next(id: 7, song: e))
    }
    if clear {
        send(p, .nextClear)
    }
    var out: [Call] = []
    for _ in 0..<240 {
        let o = run(a, 1)
        let s = p.snapshot()
        out.append((o, s))
        if s.loopEnds == 1 || s.nextStarted == 7 {
            break
        }
    }
    out.append((run(a, 1), p.snapshot()))
    return out
}

/// Engine calls until the snapshot says the waiting song `id` started (at most `max`); the
/// calls made. (`run_to_next`)
@discardableResult
private func runToNext(
    _ p: Player, _ a: Audio, _ id: UInt32, _ max: Int, sourceLocation: SourceLocation = #_sourceLocation
) -> Int {
    for k in 0..<max {
        if p.snapshot().nextStarted == id {
            return k
        }
        run(a, 1)
    }
    Issue.record("the waiting song \(id) did not start", sourceLocation: sourceLocation)
    return max
}

@Suite struct LiveTests {
    /// (`transport_play_stop_locate`)
    @Test func transportPlayStopLocate() {
        let (p, a) = player(diag("303_slide_accent"))
        var s = p.snapshot()
        #expect(!s.playing && s.songMode && s.tick == 0 && s.frames == UInt64(callFramesDefault))
        send(p, .play)
        run(a, 20)
        s = p.snapshot()
        #expect(s.playing && s.tick > 0)
        // 20 calls of 1024 frames: 20 * 16 blocks of tempo * TEMPO_STEP ticks
        let inc = Double(s.tempo) * tempoStep
        #expect(s.tick == Int32(20.0 * 16.0 * inc))
        send(p, .locate(5 * UInt32(bar) + 100))
        run(a, 1)
        #expect(p.snapshot().tick >= 5 * bar + 100)
        // stop locates to the start of the bar
        send(p, .stop)
        run(a, 2)
        s = p.snapshot()
        #expect(!s.playing)
        #expect(s.tick == 5 * bar)
        // the song plays: silence while stopped is not silence while playing
        send(p, .locate(0))
        send(p, .play)
        #expect(peak(run(a, 40)) > 1000)
    }

    /// (`pattern_mode_and_song_mode`)
    @Test func patternModeAndSongMode() {
        let (p, a) = player(diag("303_slide_accent"))
        send(p, .locate(3 * UInt32(bar)))
        send(p, .songMode(false))
        run(a, 1)
        var s = p.snapshot()
        #expect(!s.songMode)
        send(p, .play)
        let out = run(a, 40)
        #expect(p.snapshot().playing && peak(out) > 1000)
        // back to song mode: the position is the song-mode tick saved when pattern mode was
        // entered
        send(p, .stop)
        send(p, .songMode(true))
        run(a, 1)
        s = p.snapshot()
        #expect(s.songMode && !s.playing)
        #expect(s.tick == 3 * bar)
    }

    /// (`a_pattern_change_waits_for_the_bar_line`)
    @Test func aPatternChangeWaitsForTheBarLine() throws {
        let (p, a) = player(diag("303_slide_accent"))
        send(p, .songMode(false))
        send(p, .play)
        runTo(p, a, bar / 4, 200)
        let before = try #require(p.snapshot().pattern(0))
        let new = (before + 5) % 32
        send(p, .param(device: .tb303_1, ctrl: 1, value: new))
        run(a, 1)
        // the controller is live at once, the playing pattern only from the next bar line
        #expect(p.snapshot().live(.tb303_1)[1] == new)
        #expect(p.snapshot().pattern(0) == before)
        runTo(p, a, bar - 30, 400)
        #expect(p.snapshot().pattern(0) == before)
        runTo(p, a, bar + 30, 400)
        #expect(p.snapshot().pattern(0) == new)
    }

    /// (`live_parameters_from_another_thread`)
    @Test func liveParametersFromAnotherThread() {
        // Pattern mode on purpose: in song mode the free-running audio thread replays the tracks'
        // tick-0 controller state at every loop wrap, which overwrites the commands before the
        // polling thread sees them (task-073: that was the flake). The chase and the event replay
        // run only in song mode.
        let (p, a) = player(diag("full_mix"))
        send(p, .songMode(false))
        send(p, .play)
        let done = Flag()
        let joined = DispatchSemaphore(value: 0)
        let audio = Thread {
            var buf = [Int16](repeating: 0, count: 2 * 256)
            while !done.value.load(ordering: .relaxed) {
                a.renderI16(&buf)
            }
            joined.signal()
        }
        audio.start()
        // a failing wait must not leave the audio thread spinning (Rust's `Stop` guard)
        var stopped = false
        func stop() {
            if !stopped {
                done.value.store(true, ordering: .relaxed)
                joined.wait()
                stopped = true
            }
        }
        defer { stop() }
        func wait(_ f: (Snapshot) -> Bool, sourceLocation: SourceLocation = #_sourceLocation) -> Bool {
            // bounded by wall-clock time, not by iterations: a loaded machine may starve the
            // audio thread for a long while
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if f(p.snapshot()) {
                    return true
                }
                Thread.sleep(forTimeInterval: 200e-6)
            }
            Issue.record("the change never showed: \(p.snapshot())", sourceLocation: sourceLocation)
            return false
        }
        let cmds: [(Device, UInt8, UInt8)] = [
            (.tb303_1, 3, 17),
            (.tb303_2, 4, 99),
            (.tr808, 3, 5),
            (.tr909, 3, 6),
            (.delay, 3, 33),
            (.distortion, 1, 44),
            (.pcf, 2, 55),
            (.compressor, 1, 66),
        ]
        for (device, ctrl, value) in cmds {
            send(p, .param(device: device, ctrl: ctrl, value: value))
            let shown = wait { s in
                s.playing && !s.songMode && s.live(device)[Int(ctrl)] == value
            }
            guard shown else { return }
        }
        send(p, .param(device: .mixer, ctrl: 7, value: 3))
        send(p, .master(77))
        send(p, .channelEnabled(channel: 1, on: false))
        send(p, .tempo(97_000))
        send(p, .shuffle(127))
        send(p, .vintage(true))
        send(p, .loopOn(true))
        send(p, .loopStart(UInt32(bar)))
        send(p, .loopEnd(4 * UInt32(bar)))
        let shown = wait { s in
            s.playing
                && !s.songMode
                && s.mixer.channel(0).pan == 3
                && s.mixer.master == 77
                && s.mixer.channel(1).enabled == 0
                && s.tempo == 97_000
                && s.shuffle == 127
                && s.vintage
                && s.loopOn
                && s.loopStart == UInt32(bar)
                && s.loopEnd == 4 * UInt32(bar)
        }
        guard shown else { return }
        stop()
        #expect(a.currentSong.frame.vintage)
    }

    /// (`the_mute_silences_its_channel`)
    @Test func theMuteSilencesItsChannel() {
        // the 303 is the only source; the delay's echo of it fades with it
        let (p, a) = player(diag("303_slide_accent"))
        send(p, .play)
        #expect(peak(run(a, 30)) > 1000)
        send(p, .channelEnabled(channel: 0, on: false))
        run(a, 60)
        #expect(peak(run(a, 20)) < 50)
        send(p, .channelEnabled(channel: 0, on: true))
        run(a, 10)
        #expect(peak(run(a, 20)) > 1000)
    }

    /// (`a_song_loaded_while_playing_waits_for_play`)
    @Test func aSongLoadedWhilePlayingWaitsForPlay() {
        let first = diag("303_slide_accent")
        var second = diag("delay_automated")
        second.globals.tempo = 123_000
        let (p, a) = player(first)
        send(p, .play)
        run(a, 10)
        // over a playing song: pending, not rendered; the commands go to it
        #expect(loads(p, second))
        send(p, .shuffle(5))
        run(a, 5)
        var s = p.snapshot()
        #expect(s.pending && s.playing && s.generation == 1)
        #expect(s.tempo == first.globals.tempo)
        #expect(s.shuffle == first.globals.shuffle)
        // play on it: the old song is halted and silenced, the new one starts
        send(p, .play)
        run(a, 1)
        s = p.snapshot()
        #expect(!s.pending && s.playing && s.generation == 2)
        #expect((s.tempo, s.shuffle) == (123_000, 5))
        // over a stopped song: at once
        send(p, .stop)
        run(a, 1)
        #expect(loads(p, first))
        run(a, 1)
        s = p.snapshot()
        #expect(!s.pending && !s.playing && s.generation == 3)
        #expect(s.tempo == first.globals.tempo)
        // every song shares the process globals: the new song's delay line is the player's
        #expect(a.currentSong.processState.same(p.process))
    }

    /// (`a_data_block_of_the_wrong_length_is_refused`)
    @Test func aDataBlockOfTheWrongLengthIsRefused() {
        let (p, _) = player(diag("303_slide_accent"))
        let c = Command.deviceData(device: .tb303_1, payload: [UInt8](repeating: 0, count: 5))
        #expect(p.send(c) != nil)
    }

    /// task-034: the mixer's constructor inserts a tick-0 event of every automatable controller
    /// with its constructor value (`MixerDevice::init_track`), so a mixer controller that the song
    /// automates only later returns to that value on a chase back to before its first event: a
    /// locate while playing, a stop and locate, and the loop wrap. No export can hear it (an
    /// export is one pass from one locate); the player can.
    /// (`a_mixer_controller_chased_back_returns_to_its_constructor_value`)
    @Test func aMixerControllerChasedBackReturnsToItsConstructorValue() {
        var s = diag("303_slide_accent")
        // channel 0's pan (controller 7): the chunk says 20 (it goes to the pattern copy only, in
        // song mode), no tick-0 event, an event at bar 1 to 0
        s.mixer.channels[0].pan = 20
        s.tracks[0].removeAll { $0.ctrl == 7 }
        s.tracks[0].append(TrackEvent(tick: UInt32(bar), ctrl: 7, value: 0))
        s.globals.loopOn = 0
        let pan = { (p: Player) in p.snapshot().mixer.channel(0).pan }
        let (p, a) = player(s)
        #expect(p.snapshot().songMode)
        #expect(pan(p) == 64)
        send(p, .play)
        runTo(p, a, bar + 24, 400)
        #expect(pan(p) == 0)
        // a locate back while playing
        send(p, .locate(0))
        run(a, 1)
        #expect(pan(p) == 64)
        runTo(p, a, bar + 24, 400)
        #expect(pan(p) == 0)
        // stop, then locate to the start
        send(p, .stop)
        run(a, 1)
        #expect(pan(p) == 0)
        send(p, .locate(0))
        run(a, 1)
        #expect(pan(p) == 64)
        // the loop wrap: bars 0..2 looped, the event at bar 1 undone at every wrap
        send(p, .loopStart(0))
        send(p, .loopEnd(2 * UInt32(bar)))
        send(p, .loopOn(true))
        send(p, .play)
        runTo(p, a, bar + 24, 400)
        #expect(pan(p) == 0)
        var wrapped = false
        for _ in 0..<400 {
            let t = p.snapshot().tick
            run(a, 1)
            if p.snapshot().tick < t {
                wrapped = true
                break
            }
        }
        #expect(wrapped && p.snapshot().tick < bar)
        #expect(pan(p) == 64)
    }

    /// Task-347: with the stop at the loop end on, the song stops at the block where it would wrap
    /// (the output is the looping render's up to there, then only the devices' tail), the snapshot
    /// counts it, and the position is the loop start; with it off the render loops as before.
    /// (`the_stop_at_the_loop_end_leaves_no_loop_start`)
    @Test func theStopAtTheLoopEndLeavesNoLoopStart() throws {
        let calls = 240
        let on = loopRender(true, calls)
        let off = loopRender(false, calls)
        #expect(off.allSatisfy { $0.1.0 == 0 && $0.1.1 })
        let end = try #require(on.firstIndex { $0.1.0 == 1 }, "no end")
        #expect(end > 10 && end < calls - 40, "the end at call \(end)")
        // the calls before the end are the looping render's, bit for bit
        for k in 0..<end {
            #expect(on[k].0 == off[k].0, "call \(k)")
        }
        // the song stopped at the loop start, once
        let (n, playing, tick) = on[end].1
        #expect(n == 1 && !playing && tick == 0, "\(n) \(playing) \(tick)")
        #expect(on[calls - 1].1.0 == 1 && !on[calls - 1].1.1)
        // the looping render plays on from the loop start; the stopped one dies away
        let tail = { (r: [LoopCall]) in r[(calls - 20)...].map { peak($0.0) }.max()! }
        #expect(tail(off) > 1000, "the loop plays: \(tail(off))")
        #expect(tail(on) < 50, "the stop is not silent: \(tail(on))")
    }

    /// Task-347, criterion 2: a locate back to the loop start while playing is not an end.
    /// (`a_locate_to_the_loop_start_is_not_a_loop_end`)
    @Test func aLocateToTheLoopStartIsNotALoopEnd() {
        let (p, a) = stoppingPlayer()
        runTo(p, a, bar + 200, 400)
        send(p, .locate(0))
        run(a, 3)
        var s = p.snapshot()
        #expect(s.playing && s.loopEnds == 0, "\(s.playing) \(s.loopEnds)")
        #expect(s.tick < bar, "\(s.tick)")
        // the loop end still ends the song, once
        run(a, 240)
        s = p.snapshot()
        #expect(!s.playing && s.loopEnds == 1 && s.tick == 0)
    }

    /// Task-347, criterion 2: one stretch of calls longer than a bar, with no snapshot read
    /// between, that crosses the loop end gives exactly one end.
    /// (`a_stretch_longer_than_a_bar_across_the_loop_end_is_one_end`)
    @Test func aStretchLongerThanABarAcrossTheLoopEndIsOneEnd() {
        let (p, a) = stoppingPlayer()
        var s = p.snapshot()
        let inc = Double(s.tempo) * tempoStep
        let calls = 240
        // the stretch is longer than the loop and so than a bar
        #expect(Double(calls) * 16.0 * inc > Double(bar) + 1.0)
        run(a, calls)
        s = p.snapshot()
        #expect(!s.playing && s.loopEnds == 1 && s.tick == 0)
        run(a, 20)
        #expect(p.snapshot().loopEnds == 1)
    }

    /// Task-354: at the loop end the player starts the waiting song by itself, at the end of the
    /// call where the song stopped: the output is that of a Load and a Play queued right after
    /// the end, bit for bit, the new song sounds in the very next call (no silent gap), and the
    /// snapshot names the waiting song started.
    /// (`the_waiting_song_starts_at_the_loop_end_with_no_gap`)
    @Test func theWaitingSongStartsAtTheLoopEndWithNoGap() throws {
        let next = diag("808_bass")
        let got = try waitingRender(next, false)
        let end = got.count - 2
        var s = got[end].1
        #expect(end > 10, "the end at call \(end)")
        #expect(s.playing && s.nextStarted == 7 && !s.nextWaiting, "\(s)")
        #expect((s.generation, s.loopEnds, s.tick) == (2, 0, 0))
        // the reference: the same song with no waiting song, then a Load and a Play after the end
        let (p, a) = stoppingPlayer()
        var want: [[Int16]] = []
        for _ in 0...end {
            want.append(run(a, 1))
        }
        let r = p.snapshot()
        #expect(!r.playing && r.loopEnds == 1 && r.nextStarted == 0, "\(r)")
        #expect(loads(p, next))
        send(p, .play)
        want.append(run(a, 1))
        for (k, (o, _)) in got.enumerated() {
            #expect(o == want[k], "call \(k)")
        }
        // before the end the waiting song changes nothing; after it the new song sounds at once
        #expect(got[..<end].allSatisfy { $0.1.nextWaiting && $0.1.playing })
        #expect(peak(got[end + 1].0) > 1000, "\(peak(got[end + 1].0))")
        s = p.snapshot()
        #expect(s.playing && s.generation == 2)
    }

    /// Task-354: with no waiting song, or one dropped by `.nextClear`, the loop end stops the
    /// song as before, bit for bit; with the stop at the loop end off a waiting song changes
    /// nothing, and `.stopAtLoopEnd(false)` drops it.
    /// (`without_a_waiting_song_or_the_stop_nothing_changes`)
    @Test func withoutAWaitingSongOrTheStopNothingChanges() throws {
        let none = try waitingRender(nil, false)
        let cleared = try waitingRender(diag("808_bass"), true)
        #expect(none.count == cleared.count)
        for (k, ((a, s), (b, t))) in zip(none, cleared).enumerated() {
            #expect(a == b, "call \(k)")
            #expect(!t.nextWaiting && t.nextStarted == 0 && s.generation == t.generation)
        }
        let last = none.last!.1
        #expect(!last.playing && last.loopEnds == 1 && last.generation == 1)

        // the stop off: the loop wraps with a waiting song as without one
        let calls = 240
        let off = loopRender(false, calls)
        let (p, a) = player(diag("303_slide_accent"))
        let e = try p.build(diag("808_bass"), samples: kit)
        send(p, .loopStart(0))
        send(p, .loopEnd(2 * UInt32(bar)))
        send(p, .loopOn(true))
        send(p, .stopAtLoopEnd(false))
        send(p, .next(id: 3, song: e))
        send(p, .play)
        for (k, (o, _)) in off.enumerated() {
            #expect(run(a, 1) == o, "call \(k)")
        }
        let s = p.snapshot()
        #expect(s.playing && s.nextWaiting && s.nextStarted == 0 && s.generation == 1)
        send(p, .stopAtLoopEnd(false))
        run(a, 1)
        #expect(!p.snapshot().nextWaiting)
    }

    /// Task-354 review: the start lets go of the stopped song even when the UI side collects
    /// nothing. The box commands leave the garbage queue at its floor of one free slot
    /// (`Audio.roomFor`), the start takes that slot, and nothing is dropped: the UI side
    /// collects every box afterwards, and the commands that did not fit wait for it. (The guard
    /// for a full queue in `Audio.startNext` is a safety net the page's commands do not reach.)
    /// (`the_waiting_song_starts_with_the_garbage_queue_at_its_floor`)
    @Test func theWaitingSongStartsWithTheGarbageQueueAtItsFloor() throws {
        let (p, a) = stoppingPlayer()
        let e = try p.build(diag("808_bass"), samples: kit)
        send(p, .next(id: 7, song: e))
        let pattern = [UInt8](repeating: 0, count: 98)
        let extra = 10
        for _ in 0..<(garbageRoom + extra) {
            let c = Command.pattern(device: .tb303_1, pattern: 5, bytes: pattern)
            send(p, c)
        }
        run(a, 1)
        // each pattern needs two free slots and lets go of one: the queue stops at one free slot
        #expect(a.garbageSlots == 1)
        runToNext(p, a, 7, 300)
        let s = p.snapshot()
        #expect(s.playing && s.generation == 2 && !s.nextWaiting, "\(s)")
        #expect(a.garbageSlots == 0)
        // every box comes back: the patterns applied and the stopped song
        #expect(p.collectGarbage() == garbageRoom)
        run(a, 1)
        // the patterns that waited apply now, to the new song
        #expect(p.collectGarbage() == garbageRoom + extra - (garbageRoom - 1))
    }

    /// Task-354 review: a Stop before the loop end keeps the waiting song (no loop end passes),
    /// and the next Play's loop end starts it; a Load (with the page's Stop before it) makes its
    /// song current and keeps the waiting song too, which that song's loop end then starts (the
    /// page drops it with `.nextClear` when another document opens).
    /// (`a_stop_or_a_load_while_a_song_waits_keeps_it`)
    @Test func aStopOrALoadWhileASongWaitsKeepsIt() throws {
        let next = diag("808_bass")
        do {
            let (p, a) = stoppingPlayer()
            let e = try p.build(next, samples: kit)
            send(p, .next(id: 7, song: e))
            run(a, 10)
            send(p, .stop)
            run(a, 300)
            let s = p.snapshot()
            #expect(!s.playing && s.nextWaiting && s.nextStarted == 0 && s.generation == 1)
            send(p, .play)
            runToNext(p, a, 7, 300)
            #expect(p.snapshot().playing && p.snapshot().generation == 2)
        }

        let (p, a) = stoppingPlayer()
        let e = try p.build(next, samples: kit)
        send(p, .next(id: 8, song: e))
        run(a, 10)
        send(p, .stop)
        #expect(loads(p, diag("303_slide_accent")))
        run(a, 2)
        var s = p.snapshot()
        #expect(!s.playing && s.nextWaiting && s.generation == 2 && s.nextStarted == 0)
        send(p, .loopStart(0))
        send(p, .loopEnd(2 * UInt32(bar)))
        send(p, .loopOn(true))
        send(p, .play)
        runToNext(p, a, 8, 300)
        s = p.snapshot()
        #expect(s.playing && s.generation == 3 && !s.nextWaiting)
    }

    /// Task-354 review: `.nextClear` while a loaded song is pending behind the playing one drops
    /// the waiting song and leaves the pending song to its Play; the loop end then stops the song
    /// with nothing to start. (`next_clear_with_a_pending_song`)
    @Test func nextClearWithAPendingSong() throws {
        let (p, a) = stoppingPlayer()
        let e = try p.build(diag("808_bass"), samples: kit)
        send(p, .next(id: 7, song: e))
        run(a, 2)
        #expect(loads(p, diag("303_slide_accent")))
        send(p, .nextClear)
        run(a, 1)
        var s = p.snapshot()
        #expect(s.pending && !s.nextWaiting && s.playing && s.generation == 1, "\(s)")
        // the pending song's Play switches to it
        send(p, .loopStart(0))
        send(p, .loopEnd(2 * UInt32(bar)))
        send(p, .loopOn(true))
        send(p, .play)
        run(a, 1)
        s = p.snapshot()
        #expect(!s.pending && s.playing && s.generation == 2, "\(s)")
        run(a, 300)
        s = p.snapshot()
        #expect(!s.playing && s.loopEnds == 1 && s.generation == 2 && s.nextStarted == 0)
    }
}
