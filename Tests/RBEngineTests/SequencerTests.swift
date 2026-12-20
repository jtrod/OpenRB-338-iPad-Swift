// crates/orb-engine/src/seq/tests.rs. The expected block numbers are
// derived by hand from the position step `inc = tempo * 64*192 / (60*44100*1000)`: a tick `n`
// is reached in the first block `k` (1-based, counted from play) with `start + k*inc >= n`, i.e.
// `k = ceil((n - start) / inc)`. Every case is chosen with the fraction far from an integer, so
// the f64 accumulation cannot move it.
//
// Swift: the Rust `Probe` implements `ChannelDevice`, `InsertEffect` and `SendEffect` with
// different `process` bodies; two of those have one signature in Swift, so a base class logs the
// sequencer-facing calls and a subclass per role renders. Not ported: `init_cost`, an ignored
// timing printout. In `the_pool_refuses_the_last_node` and `a_pool_copy_keeps_the_capacity` the
// capacity is checked as at least `poolNodes` (Swift may reserve more).

import Testing
@testable import RBEngine
import RBTestKit

/// The tests' shared log (test_cell.rs's `Rc<RefCell<Vec<String>>>`).
final class Log {
    var entries: [String] = []

    func take() -> [String] {
        defer { entries = [] }
        return entries
    }
}

/// A device that logs every sequencer-facing call.
class Probe: SongDevice {
    let name: String
    let log: Log
    /// Its step divides by zero (a pattern of length 0, here pattern 7).
    let zero: Bool

    init(_ name: String, _ log: Log, zero: Bool = false) {
        self.name = name
        self.log = log
        self.zero = zero
    }

    func push(_ s: String) {
        log.entries.append("\(name) \(s)")
    }

    func step(_ tick: Int32, _ shuffled: Int32, _ tempo: Int32) throws(ZeroLength) {
        push("step \(tick) \(shuffled) \(tempo)")
        if zero {
            throw ZeroLength(pattern: 7)
        }
    }

    func relocate(_ tick: Int32, _ now: Int32) {
        push("relocate \(tick)")
    }

    func start(_ now: Int32) {
        push("start")
    }

    func stop() {
        push("stop")
    }

    func setSongMode(_ on: Bool) {
        push("mode \(on)")
    }

    func setParam(_ ctrl: UInt8, _ value: UInt8) {
        push("p\(ctrl)=\(value)")
    }
}

final class ProbeSource: Probe, ChannelDevice {
    func process(_ bus: inout Block, _ ctx: BlockContext) {
        for i in bus.indices {
            bus[i] = guardValue
        }
    }
}

final class ProbeInsert: Probe, InsertEffect {
    func process(_ bus: inout Block, _ ctx: BlockContext) {}
}

final class ProbeSend: Probe, SendEffect {
    func process(_ send: inout Block, _ l: inout Block, _ r: inout Block, _ ctx: BlockContext) {
        for i in send.indices {
            send[i] = guardValue
        }
    }
}

func probes(_ log: Log) -> Devices {
    Devices(
        mixer: MixerDevice(),
        channels: [
            ProbeSource("303a", log), ProbeSource("303b", log), ProbeSource("808", log),
            ProbeSource("909", log),
        ],
        dist: ProbeInsert("dist", log), pcf: ProbeInsert("pcf", log), comp: ProbeInsert("comp", log),
        delay: ProbeSend("delay", log), process: ProcessState())
}

final class Rig {
    var seq = Sequencer()
    let dev: Devices
    let log = Log()

    init(_ tempo: UInt32) {
        seq.setTempo(tempo)
        seq.setShuffle(0)
        dev = probes(log)
    }

    static func songMode(_ tempo: UInt32) -> Rig {
        let r = Rig(tempo)
        r.seq.setSongMode(1, r.dev)
        _ = r.take()
        return r
    }

    func take() -> [String] {
        log.take()
    }

    /// Runs `n` blocks and returns every logged call with its 1-based block number.
    func run(_ n: UInt32) -> [(UInt32, String)] {
        var out: [(UInt32, String)] = []
        for k in 1...n {
            _ = try! seq.tick(dev)
            out += take().map { (k, $0) }
        }
        return out
    }

    func add(_ track: Int, _ tick: UInt32, _ ctrl: UInt8, _ value: UInt8) {
        precondition(seq.addEvents(track, [TrackEvent(tick: tick, ctrl: ctrl, value: value)][...]))
    }

    func locate(_ p: Int32) {
        seq.locate(p, dev)
    }

    func play() {
        seq.play(dev)
    }
}

/// The 303 #1's step calls as `(block, tick)`.
func steps(_ log: [(UInt32, String)]) -> [(UInt32, Int32)] {
    log.compactMap { (k, s) in
        guard s.hasPrefix("303a step ") else { return nil }
        let rest = s.dropFirst("303a step ".count)
        guard let first = rest.split(separator: " ").first, let t = Int32(first) else { return nil }
        return (k, t)
    }
}

func only(_ log: [(UInt32, String)], _ k: UInt32) -> [String] {
    log.filter { $0.0 == k }.map(\.1)
}

let allProbes = ["303a", "303b", "808", "909", "delay", "dist", "pcf", "comp"]

func each(_ what: String) -> [String] {
    allProbes.map { "\($0) \(what)" }
}

func triples(_ e: ArraySlice<Event>) -> [[Int32]] {
    e.map { [$0.tick, Int32($0.ctrl), Int32($0.value)] }
}

func tev(_ tick: UInt32, _ ctrl: UInt8, _ value: UInt8) -> TrackEvent {
    TrackEvent(tick: tick, ctrl: ctrl, value: value)
}

/// The unit tests' track: one track with a pool of its own. (seq.rs `Solo`)
final class Solo {
    var track: Track
    var pool = Pool()
    var buf: [Event] = []

    init(_ device: Device) {
        track = Track(device)
    }

    @discardableResult
    func insert(_ tick: Int32, _ ctrl: UInt8, _ value: UInt8) -> Bool {
        track.insert(&pool, tick, ctrl, value)
    }

    var events: ArraySlice<Event> { track.events(pool) }
    var recorded: ArraySlice<Event> { track.recorded(pool) }
    var next: Int { track.next }
    var free: Int { pool.free }

    @discardableResult
    func chase(_ p: Int32) -> [UInt8] {
        track.chase(pool, p)
    }

    func advance(_ t: Int32, _ apply: (Event) -> Void) {
        track.advance(pool, t, apply)
    }

    func prune() {
        track.prune(&pool)
    }

    func record(_ now: Int32, _ playing: Bool, _ wrap: (Int32, Int32)?, _ ctrl: UInt8, _ value: UInt8) {
        track.record(&pool, now, playing, wrap, ctrl, value)
    }

    func merge(_ t: Int32) {
        track.merge(&pool, &buf, t)
    }

    func setQuant(_ ctrl: UInt8, _ q: UInt8) {
        track.setQuant(ctrl, q)
    }
}

@Suite struct SequencerTests {
    @Test func constantsDecode() {
        #expect(tempoStep == 4.6439909297052154e-06)
        #expect(abs(tempoStep - 64.0 * 192.0 / (60.0 * 44100.0 * 1000.0)) < 1e-21)
        #expect(songEnd == 767_231.0)
        #expect(trunc(1.999) == 1)
        #expect(trunc(-0.5) == 0)
    }

    /// A step that divides by zero (task-337, OB-27): the step loop ends at the faulting device
    /// (the 909 after the 808 does not step), and the last tick is not stored (0x1001F479), so
    /// the next block steps the same tick again and faults again.
    @Test func aZeroLengthStepEndsTheLoopAndKeepsTheLastTick() throws {
        let r = Rig(120_000)
        r.locate(0)
        r.play()
        _ = r.take()
        r.dev.channels[2] = ProbeSource("808", r.log, zero: true)
        let f = Fault.patternZeroLength(device: .tr808, pattern: 7)
        // block 1 stays on tick 0; block 2 reaches tick 1
        #expect(try r.seq.tick(r.dev) == false)
        for _ in 0..<3 {
            #expect(throws: f) { _ = try r.seq.tick(r.dev) }
            let t = r.seq.tickPos
            #expect(t > 0)
            #expect(r.take() == ["303a", "303b", "808"].map { "\($0) step \(t) \(t) 120000" })
            #expect(r.seq.lastTick == 0)
        }
        #expect(f.description == "the 808's pattern A8 has length 0 and divides by zero (0x10027713)")
    }

    /// AC #2: the block of each step at four tempos. A tick n fires in block ceil(n / inc).
    @Test func stepBlocksAtFourTempos() {
        // (tempo, inc, the blocks of ticks 1, 48, 96 and 768)
        let cases: [(UInt32, Double, [UInt32])] = [
            (60_000, 0.2786394557823129, [4, 173, 345, 2757]),
            (120_000, 0.5572789115646258, [2, 87, 173, 1379]),
            (140_000, 0.6501587301587302, [2, 74, 148, 1182]),
            (300_000, 1.3931972789115645, [1, 35, 69, 552]),
        ]
        for (tempo, inc, blocks) in cases {
            let r = Rig(tempo)
            #expect(Double(tempo) * tempoStep == inc)
            r.locate(0)
            r.play()
            #expect(r.take() == each("relocate 0") + each("start"))
            let log = r.run(blocks[3])
            let s = steps(log)
            for (n, k) in zip([Int32(1), 48, 96, 768], blocks) {
                // the first step at or past tick n is in block k
                let first = s.first { $0.1 >= n }!
                #expect(first.0 == k, "tempo \(tempo) tick \(n)")
                // and the block before reached only n - 1 or less
                #expect(s.allSatisfy { $0.0 >= k || $0.1 < n })
            }
            // one step per block whose tick moved: below 1 tick per block every tick appears once
            let ticks = s.map(\.1)
            if inc < 1.0 {
                #expect(ticks == Array(1...Int32(ticks.count)))
            } else {
                // above it every block steps, and ticks are skipped (300 BPM: 1, 2, 4, 5, 6, 8, ...)
                #expect(s.count == Int(blocks[3]))
                #expect(Array(ticks[..<6]) == [1, 2, 4, 5, 6, 8])
            }
            // every device steps, in song order, with the song's tempo
            let k = blocks[1]
            let t = s.first { $0.0 == k }!.1
            #expect(only(log, k) == each("step \(t) \(t) \(tempo)"))
        }
    }

    /// AC #2: the block of each event at three tempos: an event fires in the first block whose
    /// tick reaches it, before that block's steps.
    @Test func eventBlocksAtThreeTempos() {
        for (tempo, b48, b768): (UInt32, UInt32, UInt32) in [(60_000, 173, 2757), (120_000, 87, 1379), (300_000, 35, 552)] {
            let r = Rig.songMode(tempo)
            r.add(1, 0, 2, 10)
            r.add(1, 48, 2, 11)
            r.add(1, 768, 2, 12)
            r.locate(0)
            // the locate chases tick 0
            #expect(r.take()[0] == "303a p2=10")
            r.play()
            _ = r.take()
            let log = r.run(b768)
            let ev = log.filter { $0.1.hasPrefix("303a p") }
            #expect(ev.map(\.0) == [b48, b768], "tempo \(tempo)")
            #expect(ev.map(\.1) == ["303a p2=11", "303a p2=12"], "tempo \(tempo)")
            let blk = only(log, b48)
            #expect(blk[0] == "303a p2=11")
            #expect(blk[1].hasPrefix("303a step 48 "))
        }
    }

    @Test func shuffleOffsets() {
        // shuffle 127: 127/6 = 21 ticks
        let cases: [(Int32, Int32)] = [
            (0, 0), (20, 0), (21, 0), (22, 1), (47, 26), (48, 27), (60, 39), (95, 74), (96, 96),
            (117, 96), (144, 123), (768 + 48, 768 + 27),
        ]
        for (t, want) in cases {
            #expect(shuffled(t, 127) == want, "t \(t)")
        }
        // the second 16th of an 8th (tick 48 + 96k) is reached only `shuffle/6` ticks later
        #expect(shuffled(48 + 21, 127) == 48)
        for s: UInt8 in [0, 5] {
            #expect((Int32(0)..<400).allSatisfy { shuffled($0, s) == $0 })
        }
        #expect(shuffled(48, 64) == 38)
        #expect(shuffled(5, 64) == 0)
        // the sequencer passes it with every step
        let r = Rig(300_000)
        r.seq.setShuffle(127)
        r.locate(0)
        r.play()
        _ = r.take()
        let log = r.run(35)
        #expect(only(log, 35)[0] == "303a step 48 27 300000")
    }

    @Test func eventsBeforeStepsInTrackAndListOrder() {
        let r = Rig.songMode(120_000)
        // tick 48: the 808 first, then two 303 controllers (they end up in reverse arrival
        // order), then the mixer's channel 1 level
        r.add(3, 48, 2, 1)
        r.add(1, 48, 3, 2)
        r.add(1, 48, 5, 3)
        r.add(0, 48, Mixer.channelCtrl(1, 0), 99)
        r.locate(0)
        r.play()
        _ = r.take()
        let log = r.run(87)
        #expect(only(log, 87) == ["303a p5=3", "303a p3=2", "808 p2=1"] + each("step 48 48 120000"))
        #expect(r.dev.mixer.live.channels[1].level == 99)
        #expect(only(log, 86).allSatisfy { !$0.contains(" p") })
    }

    @Test func insertRules() {
        let t = Solo(.tb303_1)
        #expect(t.insert(48, 2, 1))
        #expect(t.insert(0, 2, 0))
        #expect(t.insert(48, 3, 5))
        // same tick and controller: the value is replaced, no node added
        #expect(t.insert(48, 2, 7))
        // quantised up to a multiple of 24
        #expect(t.insert(1, 4, 9))
        #expect(t.insert(25, 4, 8))
        #expect(triples(t.events) == [[0, 2, 0], [24, 4, 9], [48, 4, 8], [48, 3, 5], [48, 2, 7]])
        // above 767231 after quantising: dropped
        #expect(t.insert(767_208, 5, 1))
        #expect(!t.insert(767_231, 5, 1))
        #expect(!t.insert(767_232, 5, 1))
        #expect(t.events.count == 6)
        // an insert before the applied node moves the pointer with it
        t.chase(24)
        #expect(t.next == 2)
        t.insert(0, 6, 1)
        #expect(t.next == 3)
        // a new controller at the applied node's tick goes before it, so it is not applied
        t.insert(24, 7, 1)
        #expect(t.next == 4)
        #expect(t.events[t.events.startIndex + 2] == Event(tick: 24, ctrl: 7, value: 1))
        // one right after the applied node is the next to apply
        t.insert(48, 9, 1)
        #expect(t.next == 4)
        #expect(t.events[t.events.startIndex + 4] == Event(tick: 48, ctrl: 9, value: 1))
    }

    @Test func pruneDropsRepeatedValues() {
        let t = Solo(.tb303_1)
        for (tick, v): (Int32, UInt8) in [(0, 5), (48, 5), (96, 6), (144, 6), (192, 5)] {
            t.insert(tick, 2, v)
        }
        t.insert(48, 3, 1)
        t.insert(96, 3, 1)
        t.prune()
        #expect(triples(t.events) == [[0, 2, 5], [48, 3, 1], [96, 2, 6], [192, 2, 5]])
    }

    @Test func chaseAndAdvance() {
        let t = Solo(.tb303_1)
        for (tick, c, v): (Int32, UInt8, UInt8) in [(0, 2, 1), (0, 3, 1), (96, 2, 2), (192, 3, 3), (288, 2, 4)] {
            t.insert(tick, c, v)
        }
        let s = t.chase(200)
        #expect((s[2], s[3], s[4]) == (2, 3, 0xFF))
        #expect(t.next == 4)
        var got: [UInt8] = []
        t.advance(287) { got.append($0.value) }
        #expect(got.isEmpty)
        // a held controller is skipped by the clock
        t.track.hold[2] = true
        t.advance(288) { got.append($0.value) }
        #expect(got.isEmpty)
        #expect(t.next == 5)
    }

    /// The loop wrap at 300 BPM over bars 1..2 (768..1536), and the chase at the loop start.
    @Test func loopWrapChasesTheLoopStart() {
        let r = Rig.songMode(300_000)
        r.seq.setLoopOn(1)
        r.seq.setLoopStart(768)
        r.seq.setLoopEnd(1536)
        for (tick, v): (UInt32, UInt8) in [(0, 1), (768, 2), (1152, 3), (1536, 4)] {
            r.add(1, tick, 2, v)
        }
        r.add(1, 1512, 3, 7)
        r.locate(768)
        #expect(r.take() == ["303a p2=2"] + each("relocate 768"))
        r.play()
        _ = r.take()
        // locate sets lastTick = 768, so block 1 (pos 769.39) steps at 769
        let log = r.run(827)
        #expect(steps(log)[0] == (1, 769))
        // tick 1512: (1512 - 768) / inc = 534.02, block 535 (pos 1513.36)
        #expect(log.first { $0.1 == "303a p3=7" }!.0 == 535)
        // block 552: pos 1537.04 crosses 1536 (pos - inc = 1535.65); the wrap moves it to
        // 769.04, chases to 768 (controller 2 only: no controller-3 event at or before 768),
        // relocates, and steps at 769. The event at the loop end itself never fires.
        #expect(only(log, 552) == ["303a p2=2"] + each("relocate 768") + each("step 769 769 300000"))
        #expect(!log.contains { $0.1 == "303a p2=4" })
        let s = steps(log)
        #expect(s[550].0 == 551 && s[550].1 == 1535)
        #expect(s[551].0 == 552 && s[551].1 == 769)
        #expect(s[552].0 == 553 && s[552].1 == 770)
        // tick 1152 again after the wrap: 768 + 384 / inc, block 552 + 276 - 1 = 827
        #expect(only(log, 827)[0] == "303a p2=3")
    }

    @Test func noWrapEventsOrEndInPatternMode() {
        let r = Rig(300_000)
        r.seq.setLoopOn(1)
        r.seq.setLoopEnd(96)
        r.add(1, 48, 2, 1)
        r.locate(0)
        r.play()
        _ = r.take()
        let log = r.run(100)
        #expect(log.allSatisfy { !$0.1.contains(" p") && !$0.1.contains("relocate") })
        let last = steps(log).last!
        #expect(last.0 == 100 && last.1 == 139)
    }

    @Test func songEndStopsTheSong() {
        let r = Rig.songMode(300_000)
        r.locate(767_200)
        r.play()
        _ = r.take()
        let log = r.run(23)
        // block 22: pos 767230.65 steps; block 23: pos 767232.04 > 767231 ends the song
        let last = steps(log).last!
        #expect(last.0 == 22 && last.1 == 767_230)
        #expect(only(log, 23) == each("stop") + each("relocate 0"))
        #expect(r.seq.globals.play == 0 && r.seq.pos == 0.0 && r.seq.lastTick == 0)
        // stopped: nothing more happens
        #expect(r.run(10).isEmpty)
    }

    @Test func locatePlayStop() {
        let r = Rig.songMode(120_000)
        r.add(1, 0, 2, 1)
        r.add(1, 960, 2, 2)
        // a negative tick is 0
        r.locate(-5)
        #expect(r.seq.pos == 0.0)
        _ = r.take()
        r.locate(768)
        #expect(r.seq.pos == 768.0 && r.seq.lastTick == 768)
        _ = r.take()
        // stopped: no tick moves
        #expect(r.run(5).isEmpty)
        #expect(r.seq.pos == 768.0)
        r.play()
        #expect(r.take() == each("start"))
        // a second play does nothing
        r.play()
        #expect(r.take().isEmpty)
        // block 1 reaches 768.56 (no step), block 2 769.11
        let log = r.run(400)
        #expect(steps(log)[0] == (2, 769))
        // (960 - 768) / inc = 344.53: the event in block 345
        #expect(log.first { $0.1 == "303a p2=2" }!.0 == 345)
        let t = r.seq.tickPos
        #expect(t == 990)
        // stop: every device stops, the tracks are chased to 990, then the locate to the bar
        // start (768) chases again and relocates
        r.seq.stop(r.dev)
        #expect(r.take() == each("stop") + ["303a p2=2", "303a p2=1"] + each("relocate 768"))
        #expect(r.seq.globals.play == 0 && r.seq.pos == 768.0 && r.seq.lastTick == 768)
        // a stop while stopped stops no device
        r.seq.stop(r.dev)
        #expect(!r.take().contains { $0.hasSuffix(" stop") })
    }

    @Test func locateInPatternModeDoesNotChase() {
        let r = Rig(120_000)
        r.add(1, 0, 2, 1)
        r.locate(0)
        #expect(r.take() == each("relocate 0"))
    }

    @Test func songModeSwitch() {
        let r = Rig(120_000)
        r.add(1, 0, 2, 1)
        r.seq.pos = 1000.5
        // entering song mode: every device is told, then the locate to the saved tick (0)
        r.seq.setSongMode(1, r.dev)
        #expect(r.take() == each("mode true") + ["303a p2=1"] + each("relocate 0"))
        // the same mode again: only the locate
        r.seq.setSongMode(1, r.dev)
        #expect(!r.take().contains { $0.contains("mode") })
        // leaving it: every device is told, relocated to 0, and the current tick saved
        r.seq.pos = 1234.9
        r.seq.setSongMode(0, r.dev)
        #expect(r.take() == each("mode false") + each("relocate 0"))
        #expect(r.seq.savedTick == 1234 && r.seq.pos == 1234.9)
        r.seq.setSongMode(1, r.dev)
        #expect(r.seq.pos == 1234.0)
    }

    @Test func mixerDeviceRules() {
        var m = MixerDevice()
        m.setParam(1, 3)
        m.setParam(2, 4)
        m.setParam(Mixer.channelCtrl(2, 0), 11)
        m.setParam(Mixer.channelCtrl(2, 1), 12)
        m.setParam(Mixer.channelCtrl(2, 2), 13)
        m.setParam(Mixer.channelCtrl(2, 3), 1)
        // field 0 (enabled, controller 17 for channel 2) and controllers 0, 3, 4, 5 set nothing
        for c: UInt8 in [0, 3, 4, 5, 17] {
            m.setParam(c, 0)
        }
        #expect(m.live.compId == 3 && m.live.pcfId == 4)
        #expect(m.live.channels[2] == ChannelParams(enabled: 1, level: 11, pan: 12, send: 13, dist: 1))
        #expect(m.live.channels[0] == ChannelParams())

        // data in song mode: all into the pattern copy, only master and enables live
        var b = [UInt8](repeating: 0, count: 29)
        b[0] = 50
        b[1] = 2
        for c in 0..<4 {
            b.replaceSubrange((5 + 6 * c)..<(10 + 6 * c), with: [UInt8(c) & 1, 20, 30, 40, 1])
        }
        m = MixerDevice()
        m.data(b, true)
        #expect(m.live.master == 50)
        #expect(m.live.compId == 0)
        #expect(m.live.channels.map(\.enabled) == [0, 1, 0, 1])
        #expect(m.live.channels[1].level == 100)
        #expect(m.pattern.channels[1].level == 20)
        // leaving song mode restores the pattern copy, keeping the live master and enables
        m.live.master = 77
        m.live.channels[0].enabled = 1
        m.live.channels[0].level = 5
        m.setSongMode(false)
        #expect(m.live.master == 77)
        #expect(m.live.channels[0].enabled == 1)
        #expect(m.live.channels[0].level == 20)
        #expect(m.live.compId == 2)
        // entering it saves the live set
        m.live.channels[3].pan = 1
        m.setSongMode(true)
        #expect(m.pattern == m.live)
        // data in pattern mode goes live whole
        m = MixerDevice()
        m.data(b, false)
        #expect(m.live == m.pattern)
        #expect(m.live.channels[2].send == 40)
        #expect(m.live != MixerParams())
    }

    // ---------------------------------------------------------------- recording (task-057)

    /// The record hook `sub_10021340`: only in song mode with record on; the tick rounded down
    /// when stopped and up when playing, to the controller's quantisation of the first list; the
    /// loop end becomes the loop start; the hold byte is set.
    @Test func recordHookRoundsAndHolds() {
        var r = Rig(120_000)
        r.seq.setRecord(1, r.dev)
        r.seq.recordHook(.tb303_1, 3, 50)
        #expect(r.seq.recorded(1).isEmpty, "pattern mode")
        r = Rig.songMode(120_000)
        r.seq.tracks[1].setQuant(1, 32)
        r.locate(100)
        r.seq.recordHook(.tb303_1, 3, 50)
        #expect(r.seq.recorded(1).isEmpty, "record off")
        r.seq.setRecord(1, r.dev)
        // stopped: down (100 → 96; controller 1's unit is a bar: 0)
        r.seq.recordHook(.tb303_1, 3, 50)
        r.seq.recordHook(.tb303_1, 1, 2)
        #expect(triples(r.seq.recorded(1)) == [[0, 1, 2], [96, 3, 50]])
        let hold = r.seq.tracks[1].hold
        #expect(hold[1] && hold[3] && !hold[2])
        // playing: up (100 → 120, 768); the same tick and controller takes the value
        r.play()
        r.seq.recordHook(.tb303_1, 3, 51)
        r.seq.recordHook(.tb303_1, 3, 52)
        r.seq.recordHook(.tb303_1, 1, 3)
        // the loop on: the loop end is the loop start
        r.seq.setLoopOn(1)
        r.seq.setLoopStart(0)
        r.seq.setLoopEnd(768)
        r.seq.recordHook(.tb303_1, 1, 4)
        #expect(triples(r.seq.recorded(1)) == [[0, 1, 4], [96, 3, 50], [120, 3, 52], [768, 1, 3]])
        // each device records into its own track; nothing was applied or merged
        r.seq.recordHook(.mixer, 7, 9)
        #expect(triples(r.seq.recorded(0)) == [[120, 7, 9]])
        #expect(r.seq.events(1).isEmpty)
        _ = r.take()
        // a controller above 127 is not recorded
        r.seq.recordHook(.delay, 200, 1)
        #expect(r.seq.recorded(Int(Device.delay.id)).isEmpty)
    }

    /// The merge `sub_1001F520` over a track with automation on controllers 2 and 3.
    @Test func mergeReplacesTheRecordedSpan() {
        let t = Solo(.tb303_1)
        for (tick, c, v): (Int32, UInt8, UInt8) in [
            (0, 2, 10), (0, 3, 20), (96, 2, 11), (192, 2, 12), (288, 2, 13), (192, 3, 21),
        ] {
            t.insert(tick, c, v)
        }
        let free = t.free
        // controller 2 at 144 and 240, controller 4 (no automation) at 48, one above the merge
        t.record(144, false, nil, 2, 50)
        t.record(240, false, nil, 2, 51)
        t.record(48, false, nil, 4, 7)
        t.record(300, true, nil, 2, 60)
        #expect(t.free == free - 4)
        t.chase(250)
        t.merge(250)
        // controller 2: the node at 192 goes (a recorded node at or before it), 96 stays (before
        // the first recorded one), 288 is after the merge; it returns to 12, its value at 250, at
        // the next 24-tick unit 264. Controller 4 returns to 0xFF there (no node up to 250). The
        // recorded node at 312 is lost (OB-18).
        #expect(
            triples(t.events) == [
                [0, 3, 20], [0, 2, 10], [48, 4, 7], [96, 2, 11], [144, 2, 50], [192, 3, 21],
                [240, 2, 51], [264, 4, 0xFF], [264, 2, 12], [288, 2, 13],
            ])
        #expect(t.recorded.isEmpty)
        #expect(t.track.hold == [Bool](repeating: false, count: 128))
        // 4 recorded, 1 removed, 2 returns, 3 copies, 4 freed
        #expect(t.free == free - 4 + 1 - 2 - 3 + 4)
        // the applied node (192, 2) was removed: orb moves to the one before it (OB-19)
        #expect(t.next == 6)
    }

    /// A tick-0 node is never removed, and a return that finds a node of its controller at its
    /// tick leaves it; the unit is the controller's (a bar for the 303's pattern).
    @Test func mergeKeepsTickZeroAndExistingReturns() {
        let t = Solo(.tb303_1)
        t.setQuant(1, 32)
        t.insert(0, 1, 5)
        t.insert(768, 1, 6)
        t.insert(48, 2, 1)
        t.insert(72, 2, 3)
        t.record(0, false, nil, 1, 9)
        t.record(30, false, nil, 2, 2)
        t.merge(50)
        // controller 1: tick 0 kept and given the recorded value, 768 (the return's tick) kept as
        // it is; controller 2: 48 removed, its return at 72 finds a node there, which keeps 3
        #expect(triples(t.events) == [[0, 1, 9], [24, 2, 2], [72, 2, 3], [768, 1, 6]])
    }

    /// Recording while playing: the held controller ignores its automation; record off merges
    /// and chases.
    @Test func recordingWhilePlayingAndRecordOff() {
        let r = Rig.songMode(300_000)
        for (tick, v): (UInt32, UInt8) in [(0, 1), (384, 2), (768, 3)] {
            r.add(1, tick, 2, v)
        }
        r.locate(0)
        r.seq.setRecord(1, r.dev)
        r.play()
        _ = r.take()
        _ = r.run(100)
        // block 100: tick 139, up to 144
        r.seq.recordHook(.tb303_1, 2, 50)
        var log = r.run(300)
        #expect(!log.contains { $0.1.hasPrefix("303a p") }, "held")
        #expect(r.seq.tickPos == 557)
        r.seq.setRecord(0, r.dev)
        // merged at 557 and chased there: 50
        #expect(r.take() == ["303a p2=50"])
        #expect(triples(r.seq.events(1)) == [[0, 2, 1], [144, 2, 50], [576, 2, 2], [768, 2, 3]])
        log = r.run(200)
        #expect(log.map(\.1).filter { $0.hasPrefix("303a p") } == ["303a p2=2", "303a p2=3"])
        // record off while off does nothing
        r.seq.setRecord(0, r.dev)
        #expect(r.take().isEmpty)
    }

    /// The loop wrap merges the recording up to loopEnd - 1 (0x1001F0C7): the next pass plays
    /// it.
    @Test func theLoopWrapMerges() {
        let r = Rig.songMode(300_000)
        r.seq.setLoopOn(1)
        r.seq.setLoopEnd(768)
        r.add(1, 0, 2, 1)
        r.add(1, 384, 2, 2)
        r.locate(0)
        r.seq.setRecord(1, r.dev)
        r.play()
        _ = r.take()
        _ = r.run(100)
        r.seq.recordHook(.tb303_1, 2, 50)
        // to the wrap (tick 768 at block 552) and on to tick 345 of the next pass
        let log = r.run(700)
        // held in the first pass; the wrap chases to 0 (1), then 50 at 144; 384 is gone and the
        // return at 768, the loop end, never fires in the loop (OB-4)
        #expect(log.map(\.1).filter { $0.hasPrefix("303a p") } == ["303a p2=1", "303a p2=50"])
        #expect(triples(r.seq.events(1)) == [[0, 2, 1], [144, 2, 50], [768, 2, 2]])
        #expect(r.seq.tracks[1].hold == [Bool](repeating: false, count: 128))
        #expect(r.seq.globals.byte2 == 1)
    }

    /// Song end turns record off through `sub_10021194`, which merges.
    @Test func songEndMergesTheRecording() {
        let r = Rig.songMode(300_000)
        r.locate(767_000)
        r.seq.setRecord(1, r.dev)
        r.play()
        r.seq.recordHook(.tb303_1, 3, 9)
        _ = r.take()
        _ = r.run(200)
        #expect(r.seq.globals.byte2 == 0)
        #expect(triples(r.seq.events(1)) == [[767_016, 3, 9]])
    }

    /// The pool refuses a new node when one is free (`sub_10014434`); a replacement takes none,
    /// and a list never outgrows its reservation.
    @Test func thePoolRefusesTheLastNode() {
        var s = Sequencer()
        #expect(s.freeNodes == poolNodes)
        let events = (UInt32(0)..<UInt32(poolNodes)).map { i in
            TrackEvent(tick: i / 128 * 24, ctrl: UInt8(i % 128), value: 1)
        }
        // as many events as free nodes: the batch is taken, its last insert refused
        do {
            let ok = s.addEvents(1, events[...])
            #expect(ok)
        }
        #expect(s.events(1).count == poolNodes - 1)
        #expect(s.freeNodes == 1)
        do {
            let ok = s.addEvents(1, [TrackEvent(tick: 0, ctrl: 0, value: 7)][...])
            #expect(ok)
        }
        #expect(s.events(1)[s.events(1).startIndex + 127] == Event(tick: 0, ctrl: 0, value: 7))
        #expect(s.pool.nodes.capacity >= poolNodes)
        // recording is refused too, the hold byte set all the same
        let d = probes(Log())
        s.setSongMode(1, d)
        s.setRecord(1, d)
        s.recordHook(.tb303_2, 3, 1)
        #expect(s.recorded(2).isEmpty)
        #expect(s.tracks[2].hold[3])
    }

    /// The lists of a song share one pool (task-082, `dword_10100230`): each list keeps its own
    /// order while the others move around it, a node one list takes is one less for all the
    /// others, and a node a list frees is one more for them.
    @Test func theListsShareOnePool() {
        func ev(_ tick: UInt32, _ ctrl: UInt8) -> TrackEvent {
            TrackEvent(tick: tick, ctrl: ctrl, value: 1)
        }
        var s = Sequencer()
        do {
            let ok = s.addEvents(4, [ev(48, 1), ev(0, 1)][...])
            #expect(ok)
        }
        do {
            let ok = s.addEvents(0, [ev(24, 2)][...])
            #expect(ok)
        }
        do {
            let ok = s.addEvents(8, [ev(96, 3)][...])
            #expect(ok)
        }
        do {
            let ok = s.addEvents(4, [ev(24, 1)][...])
            #expect(ok)
        }
        #expect(triples(s.events(0)) == [[24, 2, 1]])
        #expect(triples(s.events(4)) == [[0, 1, 1], [24, 1, 1], [48, 1, 1]])
        #expect(triples(s.events(8)) == [[96, 3, 1]])
        #expect((1..<9).filter { $0 != 4 && $0 != 8 }.allSatisfy { s.events($0).isEmpty })
        #expect(s.freeNodes == poolNodes - 5)
        // track 1 takes all but one free node: track 2's load and track 3's recording are refused
        let fill = (UInt32(0)..<UInt32(poolNodes - 6)).map { ev($0 / 128 * 24, UInt8($0 % 128)) }
        do {
            let ok = s.addEvents(1, fill[...])
            #expect(ok)
        }
        #expect(s.freeNodes == 1)
        // one event, one node free: the batch passes the check, the insert is refused
        do {
            let ok = s.addEvents(2, [ev(0, 0)][...])
            #expect(ok)
        }
        #expect(s.events(2).isEmpty)
        let d = probes(Log())
        s.setSongMode(1, d)
        s.setRecord(1, d)
        s.recordHook(.tr808, 5, 1)
        #expect(s.recorded(3).isEmpty)
        // a stop prunes the repeated values (all but tick 0's, on tracks 1 and 4): the others get
        // the nodes
        s.halt(d)
        #expect(s.events(1).count == 128)
        #expect(triples(s.events(4)) == [[0, 1, 1]])
        #expect(s.freeNodes == poolNodes - 3 - 128)
        s.recordHook(.tr808, 5, 9)
        #expect(triples(s.recorded(3)) == [[0, 5, 9]])
        do {
            let ok = s.addEvents(2, [ev(0, 0)][...])
            #expect(ok)
        }
        #expect(triples(s.events(2)) == [[0, 0, 1]])
        #expect(s.freeNodes == poolNodes - 5 - 128)
        #expect(triples(s.events(0)) == [[24, 2, 1]])
        #expect(triples(s.events(8)) == [[96, 3, 1]])
        // the merge moves the recorded node into its track and frees the recording's
        s.setRecord(0, d)
        #expect(s.recorded(3).isEmpty)
        #expect(s.events(3).contains(Event(tick: 0, ctrl: 5, value: 9)))
    }

    /// Msg 37 refuses a whole batch of more events than free nodes (`sub_10021010`, `ja` at
    /// 0x1002105B): nothing of it is inserted, even the events that would replace a value and
    /// take no node; a batch of exactly the free count is taken.
    @Test func msg37RefusesABatchAboveTheFreeCount() {
        var s = Sequencer()
        let fill = (UInt32(0)..<UInt32(poolNodes - 10)).map { i in
            tev(i / 128 * 24, UInt8(i % 128), 1)
        }
        do {
            let ok = s.addEvents(1, fill[...])
            #expect(ok)
        }
        #expect(s.freeNodes == 10)
        let revision = s.revision
        // 11 events, all of them replacements of track 1's tick-0 values
        let over = (UInt8(0)..<11).map { tev(0, $0, 9) }
        do {
            let ok = s.addEvents(1, over[...])
            #expect(!ok)
        }
        #expect(s.freeNodes == 10)
        #expect(s.events(1).prefix(11).allSatisfy { $0.value == 1 })
        #expect(s.revision == revision)
        // 10 new events on track 3: taken, the last insert finds one node free and stores nothing
        let exact = (UInt8(0)..<10).map { tev(24, $0, 5) }
        do {
            let ok = s.addEvents(3, exact[...])
            #expect(ok)
        }
        #expect(s.events(3).count == 9)
        #expect(s.freeNodes == 1)
    }

    /// A pool's copy and the callback's copy of the track lists keep the whole pool's capacity.
    @Test func aPoolCopyKeepsTheCapacity() {
        var s = Sequencer()
        do {
            let ok = s.addEvents(2, [tev(0, 1, 2)][...])
            #expect(ok)
        }
        let c = s
        #expect(c.pool.nodes.capacity >= poolNodes)
        #expect(c == s)
        var copy = Pool()
        let d = probes(Log())
        s.setSongMode(1, d)
        s.setRecord(1, d)
        s.recordHook(.tr909, 3, 4)
        copy.copyTracksFrom(s.pool)
        #expect(copy.nodes.capacity >= poolNodes)
        for t in 0..<trackCount {
            #expect(Array(copy.list(t)) == Array(s.events(t)))
            #expect(copy.list(trackCount + t).isEmpty)
        }
        #expect(s.recorded(4).count == 1)
    }

    /// Song msg 28's delete (`sub_1001FD70` → `sub_10014910(0, 0x7FFFFFFF)`): every node but
    /// those at tick 0 goes; the recording lists stay; the applied pointer stays on its node or
    /// moves back over the removed ones.
    @Test func clearTracksKeepsTick0() {
        var s = Sequencer()
        let evs = [tev(0, 2, 1), tev(0, 3, 1), tev(24, 2, 2), tev(768, 3, 4), tev(767_208, 2, 9)]
        do {
            let ok = s.addEvents(1, evs[...])
            #expect(ok)
        }
        _ = s.tracks[1].chase(s.pool, 768)
        #expect(s.tracks[1].next == 4)
        let d = probes(Log())
        s.setSongMode(1, d)
        s.setRecord(1, d)
        s.recordHook(.tb303_1, 4, 7)
        let rev = s.revision
        s.clearTracks()
        #expect(triples(s.events(1)) == [[0, 3, 1], [0, 2, 1]])
        #expect(s.tracks[1].next == 2)
        #expect(s.recorded(1).count == 1)
        #expect(s.revision > rev)
    }

    /// Song msg 29's first steps: the state at the loop end goes in there (controllers ascending,
    /// each before the tick's first node, an existing node of the controller taking the value in
    /// its place), then `start <= tick < end` is cleared but tick 0; with record on the state
    /// also goes into the recording list (`sub_10020350`, 0x100203DE).
    @Test func clearRangeCarriesTheEndState() {
        for record in [false, true] {
            var s = Sequencer()
            let evs = [
                tev(0, 2, 1), tev(768, 2, 2), tev(1536, 5, 3), tev(2304, 2, 4), tev(2304, 3, 6),
                tev(3072, 2, 5),
            ]
            do {
                let ok = s.addEvents(1, evs[...])
                #expect(ok)
            }
            s.globals.byte2 = record ? 1 : 0
            s.clearRange(768, 2304)
            #expect(
                triples(s.events(1)) == [[0, 2, 1], [2304, 5, 3], [2304, 3, 6], [2304, 2, 4], [3072, 2, 5]],
                "record \(record)")
            let rec = triples(s.recorded(1))
            if record {
                #expect(rec == [[2304, 5, 3], [2304, 3, 6], [2304, 2, 4]])
            } else {
                #expect(rec.isEmpty)
            }
        }
    }

    /// `sub_1001FDC0`: in song mode every track is chased to the current tick and applied; in
    /// pattern mode nothing.
    @Test func refreshChasesInSongModeOnly() {
        let r = Rig(120_000)
        do {
            let ok = r.seq.addEvents(3, [tev(0, 2, 7), tev(48, 2, 8)][...])
            #expect(ok)
        }
        r.seq.refresh(r.dev)
        #expect(r.take().isEmpty)
        r.seq.setSongMode(1, r.dev)
        r.seq.pos = 30.0
        _ = r.take()
        r.seq.refresh(r.dev)
        #expect(r.take() == ["808 p2=7"])
        #expect(r.seq.pos == 30.0)
    }
}
