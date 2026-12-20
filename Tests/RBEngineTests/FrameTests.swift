// crates/orb-engine/src/frame/tests.rs, the cases that run on the
// placeholders and test devices.
//
// Left out, with the features this port leaves out:
// - the taps: `the_taps_are_each_channels_bus_after_its_inserts_and_leave_the_master_alone`,
//   `render_taps_outputs_the_same_int16_and_frame_interleaved_taps`;
// - the output routing: the module `routing` (task-300).
// Left for the tasks that port their devices:
// - the TB-303, in Tb303Tests.swift: tracks 1 and 2 of `constructor_tracks_hold_the_defaults`,
//   `the_snap_window_is_5_ms_and_at_most_a_quarter_step`,
//   `a_closed_gate_silences_its_section_and_does_not_step`;
// - the delay, in DelayTests.swift (track 5 and the delay's part of the live
//   message entry points here): track 5 of `constructor_tracks_hold_the_defaults`,
//   `msg53_replacing_a_song_refills_the_delay_line`,
//   `msg53_over_a_playing_song_leaves_the_delay_line`, `msg33_reset`, the delay's part of
//   `the_live_message_entry_points`,
//   `the_saved_blocks_are_the_live_ones_in_pattern_mode_and_the_copies_in_song_mode`;
// - (the inserts), here: tracks 6, 7 and 8 of
//   `constructor_tracks_hold_the_defaults`;
// - (the panel's live messages, frame/edit.rs), in EditTests.swift:
//   `device_param_messages`, `mixer_messages`, `pattern_messages_303`,
//   `pattern_messages_drums`, `a_step_edit_is_heard`, `panel_messages_record`.
//
// Swift: test_cell.rs's shared `Rc<RefCell<...>>` is `Cell` here (and `Log` in
// SequencerTests.swift); the tests run their engines on one thread each.

import Testing
@testable import RBEngine
import RBTestKit
import RBSong

/// The tables, built once for every test. (`tables`)
let sharedTables = Tables()

/// A shared, mutable value. (test_cell.rs `Rc<RefCell<T>>`)
final class Cell<T> {
    var value: T

    init(_ value: T) {
        self.value = value
    }
}

/// A source that writes a constant.
final class Const: ChannelDevice {
    let x: Float

    init(_ x: Float) {
        self.x = x
    }

    func process(_ bus: inout Block, _ ctx: BlockContext) {
        for i in bus.indices {
            bus[i] = x
        }
    }
}

/// A source whose samples differ in every block: `(64k + i) / 8192` in block k.
final class Ramp: ChannelDevice {
    var k: UInt32

    init(_ k: UInt32) {
        self.k = k
    }

    func process(_ bus: inout Block, _ ctx: BlockContext) {
        for i in bus.indices {
            bus[i] = Float((k * 64 + UInt32(i)) % 8192) / 8192.0
        }
        k += 1
    }
}

/// An insert that applies `f` and logs its calls.
final class Op: InsertEffect {
    let name: String
    let f: (Float) -> Float
    let log: Log

    init(_ name: String, _ log: Log, _ f: @escaping (Float) -> Float) {
        self.name = name
        self.log = log
        self.f = f
    }

    func process(_ bus: inout Block, _ ctx: BlockContext) {
        log.entries.append(name)
        for i in bus.indices {
            bus[i] = f(bus[i])
        }
    }

    func processStereo(_ l: inout Block, _ r: inout Block, _ ctx: BlockContext) {
        log.entries.append("\(name).stereo")
    }

    func update(_ ctx: BlockContext) {
        log.entries.append("\(name).update")
    }

    func reset() {
        log.entries.append("\(name).reset")
    }
}

/// A send effect that records the send bus it gets, then refills it like the delay.
final class Recorder: SendEffect {
    let seen: Cell<[Block]>
    let log: Log

    init(_ seen: Cell<[Block]>, _ log: Log) {
        self.seen = seen
        self.log = log
    }

    func process(_ send: inout Block, _ l: inout Block, _ r: inout Block, _ ctx: BlockContext) {
        seen.value.append(send)
        log.entries.append("delay")
        for i in send.indices {
            send[i] = guardValue
        }
    }
}

/// An insert that faults on every call from its `from`-th on (counted from 0), as the PCF with
/// a zero pattern length does on every call.
final class Faulty: InsertEffect {
    let log: Log
    var calls: UInt32 = 0
    let from: UInt32

    init(_ log: Log, from: UInt32) {
        self.log = log
        self.from = from
    }

    func process(_ bus: inout Block, _ ctx: BlockContext) {
        log.entries.append("faulty")
        for i in bus.indices {
            bus[i] = 9.0
        }
        calls += 1
    }

    func faulted() -> Fault? {
        calls > from ? .pcfZeroLength(wave: 127) : nil
    }
}

/// A source that leaves `w` at its entry `esp - 0x1C` (as the 808 and 909 audio do), or nothing.
final class Word: ChannelDevice {
    let w: Int32?

    init(_ w: Int32?) {
        self.w = w
    }

    func process(_ bus: inout Block, _ ctx: BlockContext) {}

    var stackWord: Int32? { w }
}

/// An insert that records the stack word it is called with and leaves `w` (or nothing).
final class SlotProbe: InsertEffect {
    let seen: Cell<[Int32?]>
    let w: Int32?

    init(_ seen: Cell<[Int32?]>, _ w: Int32?) {
        self.seen = seen
        self.w = w
    }

    func process(_ bus: inout Block, _ ctx: BlockContext) {
        seen.value.append(ctx.stackWord)
    }

    func stackWord(_ prev: Int32?) -> Int32? {
        w ?? prev
    }
}

/// A send effect that leaves the output pointer, as the enabled delay does, or nothing.
final class OutSend: SendEffect {
    let on: Bool

    init(_ on: Bool) {
        self.on = on
    }

    func process(_ send: inout Block, _ l: inout Block, _ r: inout Block, _ ctx: BlockContext) {
        for i in send.indices {
            send[i] = guardValue
        }
    }

    func stackWord(_ outEnd: Int32?, _ prev: Int32?) -> Int32? {
        on ? outEnd : prev
    }
}

/// A channel device that logs the block's tick.
final class Ticks: ChannelDevice {
    let seen: Cell<[Int32]>

    init(_ seen: Cell<[Int32]>) {
        self.seen = seen
    }

    func process(_ bus: inout Block, _ ctx: BlockContext) {
        seen.value.append(ctx.tick)
    }
}

func engineWith(_ devices: Devices, _ state: EngineState) -> Engine {
    Engine(sharedTables, devices, state: state)
}

/// A state with every gain, target and send at zero and the master at a steady 1.0, outside the
/// update phase.
func quietState() -> EngineState {
    var s = EngineState()
    s.mixer.counter = 1
    for c in s.mixer.channels.indices {
        var ch = ChannelState()
        ch.targetL = 0
        ch.targetR = 0
        ch.gainL = 0
        ch.gainR = 0
        ch.send = 0
        s.mixer.channels[c] = ch
    }
    return s
}

@discardableResult
func blockOnce(_ e: Engine) -> (Block, Block) {
    var l = Block(repeating: 0, count: blockLen)
    var r = Block(repeating: 0, count: blockLen)
    try! e.frame.block(&l, &r)
    return (l, r)
}

func loudEngine() -> Engine {
    let d = Devices.placeholders()
    d.channels[0] = Ramp(0)
    d.channels[3] = Const(-0.3)
    let e = Engine(sharedTables, d)
    for c in e.frame.state.channels.indices {
        e.frame.state.channels[c].gainL = e.frame.state.channels[c].targetL
        e.frame.state.channels[c].gainR = e.frame.state.channels[c].targetR
    }
    return e
}

/// The tick-0 events of track `t` after the song ctor, as `[ctrl, value]` in controller order.
func ctorEvents(_ e: Engine, _ t: Int) -> [[UInt8]] {
    let events = e.frame.seq.events(t)
    #expect(events.allSatisfy { $0.tick == 0 })
    return events.map { [$0.ctrl, $0.value] }.sorted { ($0[0], $0[1]) < ($1[0], $1[1]) }
}

let w909: Int32 = 0x1002_B8B4

func slotEngine(_ delay: Bool) -> (Engine, Cell<[Int32?]>) {
    let seen = Cell<[Int32?]>([])
    let d = Devices.placeholders()
    d.channels[3] = Word(w909)
    d.pcf = SlotProbe(seen, nil)
    d.delay = OutSend(delay)
    let e = engineWith(d, quietState())
    e.frame.devices.mixer.live.pcfId = 1  // channel 0, a 303's
    e.frame.devices.mixer.live.compId = 1  // the master
    e.frame.mixerUpdate()
    return (e, seen)
}

@Suite struct FrameTests {
    @Test func constantsDecode() {
        #expect(guardValue == Float(1e-6))
        #expect(keep == 0.93)
        #expect(take == 0.07)
        #expect(ramp == 1.0 / 32.0)
        #expect(clampHi == 32767.0)
        #expect(clampLo == -32768.0)
        #expect(meterDecay == Float(0.92))
        #expect(vintageOffset == Double(Float(1e-6)))
    }

    @Test func int16Conversion() {
        let cases: [(Float, Int16)] = [
            (0.0, 0), (guardValue, 0), (-guardValue, 0), (0.5, 16384), (-0.5, -16384),
            (1.0 / 32768.0, 1), (-1.0 / 32768.0, -1), (0.99999 / 32768.0, 0), (-1.99 / 32768.0, -1),
            (32767.5 / 32768.0, 32767), (1.0, 32767), (7.0, 32767), (-1.0, -32768), (-7.0, -32768),
        ]
        for (f, want) in cases {
            #expect(toI16(f) == want, "\(f)")
        }
        #expect(toI16(.nan) == -32768)
    }

    @Test func constructorState() {
        let e = Engine(sharedTables, Devices.placeholders())
        let t = sharedTables.level
        let s = e.frame.state
        #expect(s.counter == 10)
        #expect(s.master == 1.0)
        #expect(s.masterTarget == Float(2.0 * Double(t[100]) + Double(Float(1e-6))))
        for ch in s.channels {
            let tgt = Float(Double(Float(1e-6)) + Double(t[100]))
            #expect(ch.targetL == tgt && ch.targetR == tgt)
            #expect(ch.gainL == guardValue && ch.gainR == guardValue)
            #expect(ch.send == guardValue)
            #expect(ch.routing == Routing())
        }
        #expect(e.output.leftoverPos == 0)
    }

    /// The ctor default of every automatable controller, as the song ctor's slot 8 calls put
    /// them into the tracks (docs/song_load.md section 4.9): here the mixer's (`sub_10019CC0` /
    /// `sub_10019D50`); the other tracks come with their devices (see the header).
    @Test func constructorTracksHoldTheDefaults() {
        let e = Engine(sharedTables, Devices.implemented())
        var mixer: [[UInt8]] = [[1, 0], [2, 0]]
        for c in UInt8(0)..<4 {
            mixer += [[6 + 6 * c, 100], [7 + 6 * c, 64], [8 + 6 * c, 0], [9 + 6 * c, 0]]
        }
        #expect(ctorEvents(e, 0) == mixer)
        // the delay's and the inserts'; tracks 1 and 2 are
        // in Tb303Tests.swift
        #expect(ctorEvents(e, 5) == [[0, 1], [1, 3], [2, 1], [3, 80], [4, 64]])
        #expect(ctorEvents(e, 6) == [[0, 1], [1, 70], [2, 0]])
        #expect(ctorEvents(e, 7) == [[0, 1], [1, 70], [2, 64], [3, 40], [4, 24], [5, 90], [6, 1]])
        #expect(ctorEvents(e, 8) == [[0, 1], [1, 70], [2, 64]])
    }

    /// In song mode a mixer controller with no tick-0 event in the song returns to its ctor
    /// value when the position goes back before its first event: the mixer's slot 8
    /// (0x100160F0) put that value at tick 0 of the track, and the chase finds it.
    @Test func songModeChaseRestoresTheMixerCtorValues() {
        let e = Engine(sharedTables, Devices.placeholders())
        let f = e.frame
        f.seq.setSongMode(1, f.devices)
        let ok = f.seq.addEvents(0, [TrackEvent(tick: 768, ctrl: 6, value: 50)][...])
        #expect(ok)
        f.seq.locate(768, f.devices)
        #expect(f.devices.mixer.live.channels[0].level == 50)
        f.seq.locate(0, f.devices)
        #expect(f.devices.mixer.live.channels[0].level == 100)
    }

    /// The load sends each track in the song's batches, and a batch the pool refuses ends it
    /// (`sub_10021010`; the exe throws `XOutOfMemory` and sends nothing more): the batches before
    /// it stay, the later ones and msg 32 are not sent. The split decides: one batch of the whole
    /// track would be refused at once.
    @Test func loadStopsAtARefusedBatch() {
        // after tick 0 (the ctor's events) on tracks of quantisation 1: every event takes a node
        func ev(_ i: UInt32) -> TrackEvent {
            TrackEvent(tick: 24 * (i / 128 + 1), ctrl: UInt8(i % 128), value: 1)
        }
        var s = conv(RBSong.Song.empty())
        // playing, so that msg 36's stop does not prune the fill's repeated values
        s.globals.play = 1
        s.tracks = [[TrackEvent]](repeating: [], count: 9)
        s.tracks[0] = [TrackEvent(tick: 24, ctrl: 6, value: 3)]
        s.tracks[5] = (0..<2000).map(ev)
        s.tracks[6] = (0..<5).map(ev)
        func fresh() -> Engine {
            let e = Engine(sharedTables, Devices.placeholders())
            // another list holds all but 1500 nodes (in the DLL: the other songs of the process)
            let free = e.frame.seq.freeNodes
            let fill = (0..<UInt32(free - 1500)).map(ev)
            let ok = e.frame.seq.addEvents(8, fill[...])
            #expect(ok)
            #expect(e.frame.seq.freeNodes == 1500)
            return e
        }
        func events(_ e: Engine, _ t: Int) -> Int {
            e.frame.seq.events(t).count
        }
        // the exe's plan: track 0, then 1284 + 716 events of track 5, then track 6
        s.batches = [
            Batch(track: 0, len: 1), Batch(track: 5, len: 1284), Batch(track: 5, len: 716),
            Batch(track: 6, len: 5),
        ]
        var e = fresh()
        let before = [0, 5, 6].map { events(e, $0) }
        let want = LoadRefused(track: 5, first: 1284, count: 716, free: 1500 - 1 - 1284)
        #expect(throws: want) { try e.load(s) }
        #expect(e.loadRefused == want)
        #expect(events(e, 0) == before[0] + 1)
        #expect(events(e, 5) == before[1] + 1284)
        #expect(events(e, 6) == before[2])
        #expect(e.frame.seq.freeNodes == 215)
        // no plan: one batch per track, and track 5's 2000 are refused whole
        s.batches = []
        e = fresh()
        var err: LoadRefused?
        do {
            try e.load(s)
        } catch {
            err = error
        }
        #expect(err == LoadRefused(track: 5, first: 0, count: 2000, free: 1499))
        #expect(events(e, 5) == before[1])
        // a plan that leaves events over sends them as one more batch per track
        s.tracks[5] = Array(s.tracks[5].prefix(1000))
        s.batches = [Batch(track: 5, len: 600)]
        e = fresh()
        #expect(throws: Never.self) { try e.load(s) }
        #expect(e.loadRefused == nil)
        #expect(events(e, 5) == before[1] + 1000)
        #expect(events(e, 6) == before[2] + 5)
        #expect(e.frame.seq.freeNodes == 1500 - 1 - 1000 - 5)
    }

    /// A file of more than 100000 events, read by the loader into batches of 1284 file events:
    /// the load stops at the first batch longer than the free count, on a batch boundary.
    @Test func aFileAboveThePoolIsRefused() {
        // values alternate per position, so that no stop prune frees nodes
        func events(_ n: UInt32, _ ctrls: [UInt8]) -> [RBSong.Event] {
            (0..<n).map { i in
                RBSong.Event(pos: i / 2, ctrl: ctrls[Int(i % 2)], value: UInt8(i / 2 % 2) + 1)
            }
        }
        var f = RBSong.Song.empty()
        // delay feedback and pan, distortion amount and shape
        f.tracks[5].events = events(60_000, [3, 4])
        f.tracks[6].events = events(41_000, [1, 2])
        var s = conv(f)
        #expect(s.tracks[5].count + s.tracks[6].count == 101_000)
        var e = Engine(sharedTables, Devices.placeholders())
        let ctor = e.frame.seq.events(6).count
        var err: LoadRefused?
        do {
            try e.load(s)
        } catch {
            err = error
        }
        // track 5's 47 batches and track 6's 31 full ones pass; its last, of 1196, is refused
        #expect(err?.track == 6 && err?.first == 31 * 1284 && err?.count == 41_000 % 1284)
        #expect(err!.free < err!.count)
        #expect(e.frame.seq.events(6).count == ctor + 31 * 1284)
        #expect(e.frame.seq.freeNodes == Int(err!.free))
        // half of it loads
        f.tracks[6].events = []
        s = conv(f)
        e = Engine(sharedTables, Devices.placeholders())
        #expect(throws: Never.self) { try e.load(s) }
    }

    @Test func panLawAndSends() {
        let e = engineWith(Devices.placeholders(), EngineState())
        let t = sharedTables.level
        let g = Double(Float(1e-6))
        e.frame.devices.mixer.live.master = 127
        e.frame.devices.mixer.live.channels[0] = ChannelParams(enabled: 1, level: 127, pan: 0, send: 127, dist: 0)
        e.frame.devices.mixer.live.channels[1] = ChannelParams(enabled: 1, level: 127, pan: 127, send: 64, dist: 0)
        e.frame.devices.mixer.live.channels[2] = ChannelParams(enabled: 0, level: 127, pan: 64, send: 127, dist: 0)
        e.frame.devices.mixer.live.channels[3] = ChannelParams(enabled: 1, level: 100, pan: 96, send: 0, dist: 0)
        e.frame.mixerUpdate()
        var c = e.frame.state.channels
        // hard left: d = -64, q = 128, R = T[0] = 0
        #expect(c[0].targetL == Float(g + 1.0))
        #expect(c[0].targetR == guardValue)
        #expect(c[0].send == Float(1.0 + g))
        // hard right: d = 63, q = 124, L = T[127 - 124]
        #expect(c[1].targetL == Float(g + Double(t[3])))
        #expect(c[1].targetR == Float(g + 1.0))
        #expect(c[1].send == Float(Double(t[64]) + g))
        // off: the level is 0
        #expect(c[2].targetL == guardValue && c[2].targetR == guardValue && c[2].send == guardValue)
        // d = 32, q = 32: L = T[100 - 32]
        #expect(c[3].targetL == Float(g + Double(t[68])))
        #expect(c[3].targetR == Float(g + Double(t[100])))
        #expect(e.frame.state.masterTarget == Float(2.0 + g))

        // Vintage: (PAN.L + PAN.R) * T[send] * 0.5 + 1e-6
        e.frame.vintage = true
        e.frame.mixerUpdate()
        c = e.frame.state.channels
        #expect(c[0].send == Float(1.0 * 0.5 + g))
        #expect(c[1].send == Float((Double(t[3]) + 1.0) * Double(t[64]) * 0.5 + g))
        #expect(c[3].send == guardValue)
    }

    @Test func smoothingAndRamp() {
        let d = Devices.placeholders()
        d.channels[0] = Const(1.0)
        var s = quietState()
        s.mixer.channels[0].targetL = 1.0
        s.mixer.channels[0].targetR = 0.5
        let e = engineWith(d, s)
        let (l, r) = blockOnce(e)
        let ch = e.frame.state.channels[0]
        // new = 0*0.93 + target*0.07, stored as f32
        #expect(ch.gainL == Float(0.07))
        #expect(ch.gainR == Float(0.5 * 0.07))
        // the master: 1*0.93 + 1*0.07, unrounded
        let m = 0.93 + 0.07
        // pair p uses the gain after p steps of 0.07/32 (the ramp starts at the old gain)
        let (dl, dr) = (0.07 / 32.0, 0.5 * 0.07 / 32.0)
        var (gl, gr) = (0.0, 0.0)
        let g = Double(Float(1e-6))
        for p in 0..<32 {
            let wantL = Float(Double(Float(gl + g)) * m)
            let wantR = Float(Double(Float(gr + g)) * m)
            #expect(l[2 * p] == wantL && l[2 * p + 1] == wantL, "pair \(p)")
            #expect(r[2 * p] == wantR && r[2 * p + 1] == wantR, "pair \(p)")
            gl += dl
            gr += dr
        }
        #expect(l[0] == guardValue)
        // the last pair: 31 steps, 0.0678125 (+ 1e-6), not yet the stored 0.07
        #expect(abs(Double(l[63]) - 0.0678135) < 1e-7)
        // the next block ramps from the stored f32, towards 0.07 + 0.07*0.93
        let (l2, _) = blockOnce(e)
        #expect(l2[0] == Float(Double(Float(Double(Float(0.07)) + g)) * m))
    }

    @Test func smoothingSettlesOnAnF32FixedPoint() {
        let d = Devices.placeholders()
        d.channels[0] = Const(0.25)
        var s = quietState()
        s.mixer.channels[0].targetL = 0.8
        let e = engineWith(d, s)
        for _ in 0..<2000 {
            blockOnce(e)
        }
        // (the updates have replaced the target by the default level's)
        let ch = e.frame.state.channels[0]
        let g = ch.gainL
        #expect(Float(Double(g) * 0.93 + Double(ch.targetL) * 0.07) == g)
        #expect(abs(g - ch.targetL) < 1e-6)
    }

    @Test func sendAccumulation() {
        let seen = Cell<[Block]>([])
        let d = Devices.placeholders()
        d.channels[0] = Const(0.5)
        d.channels[2] = Const(-0.75)
        d.delay = Recorder(seen, Log())
        var s = quietState()
        s.mixer.channels[0].send = 0.25
        s.mixer.channels[2].send = 0.5
        let e = engineWith(d, s)
        blockOnce(e)
        blockOnce(e)
        // from the guard: ((1e-6 + 0.5*0.25) + 0*1e-6) + (-0.75*0.5), each sum stored as f32
        let a = Float(0.125 + Double(Float(1e-6)))
        let want = Float(-0.375 + Double(a))
        #expect(seen.value[0] == Block(repeating: want, count: blockLen))
        // the send effect refilled the bus, so the second block starts from the guard again
        #expect(seen.value[1] == seen.value[0])
    }

    @Test func routingOrder() {
        let log = Log()
        let seen = Cell<[Block]>([])
        let d = Devices.placeholders()
        d.channels[1] = Const(0.0)
        d.dist = Op("dist", log) { $0 + 1.0 }
        d.pcf = Op("pcf", log) { $0 * 2.0 }
        d.comp = Op("comp", log) { $0 + 3.0 }
        d.delay = Recorder(seen, log)
        let e = engineWith(d, quietState())
        e.frame.devices.mixer.live.channels[1].dist = 1
        e.frame.devices.mixer.live.pcfId = 2  // channel 1
        e.frame.devices.mixer.live.compId = 3  // channel 1
        e.frame.mixerUpdate()
        #expect(log.entries == ["dist.update", "pcf.update", "comp.update"])
        let r = e.frame.state.channels.map(\.routing)
        #expect(r[1] == Routing(dist: true, pcf: true, comp: true))
        #expect(r[0] == Routing())
        #expect(!e.frame.state.masterComp)
        // the update set the send gains; give channel 1 a unit send and nothing else
        for c in 0..<4 {
            e.frame.state.channels[c].send = 0.0
        }
        e.frame.state.channels[1].send = 1.0
        _ = log.take()
        blockOnce(e)
        #expect(log.entries == ["dist", "pcf", "comp", "delay"])
        // Dist, then PCF, then Comp: ((0 + 1) * 2) + 3
        #expect(seen.value[0][0] == Float(5.0 + Double(Float(1e-6))))

        // the compressor on the master runs after the send effect
        e.frame.devices.mixer.live.compId = 1
        e.frame.devices.mixer.live.channels[1].dist = 0
        e.frame.mixerUpdate()
        #expect(e.frame.state.masterComp)
        #expect(!e.frame.state.channels[1].routing.comp)
        _ = log.take()
        blockOnce(e)
        #expect(log.entries == ["pcf", "delay", "comp.stereo"])
    }

    @Test func updatePhase() {
        let e = Engine(sharedTables, Devices.placeholders())
        let before = e.frame.state.channels[0].targetL
        e.frame.devices.mixer.live.channels[0].level = 127
        var buf = [Int16](repeating: 0, count: 2 * 1024)
        // counter 10..15: no update in the first six blocks
        e.render(&buf, 6 * blockLen)
        #expect(e.frame.state.counter == 16)
        #expect(e.frame.state.channels[0].targetL == before)
        // the seventh block runs it first
        e.render(&buf, blockLen)
        #expect(e.frame.state.counter == 17)
        #expect(e.frame.state.channels[0].targetL == Float(Double(Float(1e-6)) + 1.0))
        // then every 16 blocks
        e.frame.devices.mixer.live.channels[0].level = 0
        e.render(&buf, 15 * blockLen)
        #expect(e.frame.state.channels[0].targetL == Float(Double(Float(1e-6)) + 1.0))
        e.render(&buf, blockLen)
        #expect(e.frame.state.channels[0].targetL == guardValue)
        #expect(e.frame.state.counter == 33)
    }

    @Test func leftoverBuffer() {
        let whole = loudEngine()
        var a = [Int16](repeating: 0, count: 2 * 228)
        whole.render(&a, 228)
        #expect(whole.output.leftoverPos == 36)
        #expect(a.contains { $0 != 0 })

        let split = loudEngine()
        var b: [Int16] = []
        var buf = [Int16](repeating: 0, count: 2 * 228)
        for (n, lp): (Int, Int32) in [(100, 36), (28, 0), (100, 36)] {
            split.render(&buf, n)
            #expect(split.output.leftoverPos == lp)
            b += buf[..<(2 * n)]
        }
        #expect(a == b)
        // the same blocks were rendered: four in each
        #expect(whole.frame.state.counter == split.frame.state.counter)

        // a 0-frame call drops the rest of the leftover block, and the position goes negative
        var none: [Int16] = []
        split.render(&none, 0)
        #expect(split.output.leftoverPos == 36 - 64)
        var c0 = split.frame.state.counter
        split.render(&buf, 64)
        #expect(split.output.leftoverPos == 0)
        #expect(split.frame.state.counter == c0 + 1)
        // the copied part of the leftover block is refilled with the guard
        split.render(&buf, 10)
        #expect(Array(split.output.leftover[0][..<10]) == [Float](repeating: guardValue, count: 10))
        // the clamp
        var big = [Int16](repeating: 0, count: 2 * (maxFrames + 64))
        c0 = split.frame.state.counter
        split.render(&big, maxFrames + 64)
        #expect(split.frame.state.counter == c0 + 256)
    }

    @Test func aFaultEndsTheBlockAndTheCall() {
        let log = Log()
        let seen = Cell<[Block]>([])
        let e = loudEngine()
        e.frame.devices.pcf = Faulty(log, from: 0)
        e.frame.devices.comp = Op("comp", log) { $0 }
        e.frame.devices.delay = Recorder(seen, log)
        // the PCF and the compressor on channel 0
        e.frame.devices.mixer.live.pcfId = 1
        e.frame.devices.mixer.live.compId = 2
        e.frame.mixerUpdate()
        _ = log.take()
        let c0 = e.frame.state.counter
        let lp = e.output.leftoverPos
        // the int16 buffer keeps what the caller had in it, and the leftover position stands
        var buf = [Int16](repeating: 7, count: 2 * 100)
        e.render(&buf, 100)
        #expect(buf == [Int16](repeating: 7, count: 2 * 100))
        #expect(e.output.leftoverPos == lp)
        // one block ran up to the fault: no compressor, no later channel, no send effect
        #expect(log.entries == ["faulty"])
        #expect(e.frame.state.counter == c0 + 1)
        #expect(seen.value.isEmpty)
        // every later call faults the same way
        e.render(&buf, 100)
        #expect(log.entries == ["faulty", "faulty"])
        #expect(buf == [Int16](repeating: 7, count: 2 * 100))
        // the record: the first fault, its block, and both calls
        let b0 = e.frame.blocks - 2
        #expect(e.fault == FaultRecord(first: .pcfZeroLength(wave: 127), block: b0, calls: 2))
        #expect(
            Fault.pcfZeroLength(wave: 55).description
                == "the PCF's wave 55 has pattern length 0 and divides by zero (0x10016811)")
    }

    /// One int16 buffer serves the idle calls and every chunk, as in rbhost (`chunk_buf`) and the
    /// app's export loop (the `new(0x2000)` buffer of 0x427C2F, reused by every call at
    /// 0x4281C3): a chunk whose call faults keeps the previous chunk's samples.
    @Test func aFaultingChunkRepeatsTheBuffer() {
        let e = loudEngine()
        // fault from the first block of the second 2048-frame chunk on (32 blocks per chunk)
        e.frame.devices.pcf = Faulty(Log(), from: 32)
        e.frame.devices.mixer.live.pcfId = 1
        e.frame.mixerUpdate()
        let r = ExportRange(tempo: 120_000, loopStart: 0, loopEnd: 768)
        let s = RBEngine.export(e, r, 0)
        let c = 2 * Int(chunkFrames)
        #expect(s[..<c].contains { $0 != 0 })
        #expect(Array(s[c..<(2 * c)]) == Array(s[..<c]))
        #expect(Int(e.fault!.calls) == chunkSizes(r).count - 1)
    }

    @Test func exportChunks() {
        // 120 BPM, two bars: 4 s
        var r = ExportRange(tempo: 120_000, loopStart: 768, loopEnd: 3 * 768)
        let c = chunkSizes(r)
        #expect(c.dropLast().allSatisfy { $0 == 2048 })
        #expect(c.last! < 2048)
        #expect(frameCount(r) == 176_400)
        // an empty loop still makes one 0-frame call
        r = ExportRange(tempo: 120_000, loopStart: 768, loopEnd: 768)
        #expect(chunkSizes(r) == [0])
        // 140 BPM, one bar: 60/140*4*44100 = 75600 frames, less one when the accumulation
        // truncates below it
        r = ExportRange(tempo: 140_000, loopStart: 0, loopEnd: 768)
        let n = frameCount(r)
        #expect(n == 75_600 || n == 75_599, "\(n)")
    }

    @Test func exportOfSilenceIsZero() {
        let e = Engine(sharedTables, Devices.placeholders())
        let r = ExportRange(tempo: 120_000, loopStart: 0, loopEnd: 768)
        let s = RBEngine.export(e, r, 160)
        #expect(s.count == 2 * frameCount(r))
        #expect(s.allSatisfy { $0 == 0 })
        // the final 0-frame call dropped the last chunk's leftover
        #expect(e.output.leftoverPos <= 0)
        // msg 33 ran after the chunks
        #expect(e.frame.state.master == 0.0)
    }

    /// Without the delay's part.
    @Test func theLiveMessageEntryPoints() {
        let e = Engine(sharedTables, Devices.implemented())
        // msg 145 {0,v} and msg 147 {c,0,v}: the master and a channel's enabled byte, live
        e.frame.devices.mixer.setMaster(33)
        e.frame.devices.mixer.setEnabled(2, 0)
        e.frame.devices.mixer.setEnabled(9, 0)
        let live = e.frame.devices.mixer.live
        #expect(live.master == 33)
        #expect(live.channels.map(\.enabled) == [1, 1, 0, 1])
        #expect(e.frame.devices.mixer.pattern == MixerParams())
        // slot 11 through Engine.setParam
        e.setParam(.mixer, 7, 5)
        #expect(e.frame.devices.mixer.live.channels[0].pan == 5)
        e.setParam(.delay, 3, 99)
        #expect(e.frame.devices.delay.live[3] == 99)
        // msg 35 id 21
        e.setVintage(1)
        #expect(e.frame.vintage && e.frame.seq.globals.vintage == 1)
        e.setVintage(0)
        #expect(!e.frame.vintage)
        // the msg 35 setters
        e.setTempo(99_000)
        e.setShuffle(7)
        e.setLoopOn(1)
        e.setLoopStart(768)
        e.setLoopEnd(1536)
        let g = e.frame.seq.globals
        #expect(g.tempo == 99_000 && g.shuffle == 7 && g.loopOn == 1 && g.loopStart == 768 && g.loopEnd == 1536)
        // play, then halt: no bar locate
        e.setSongMode(1)
        e.play()
        #expect(e.playing)
        var buf = [Int16](repeating: 0, count: 2 * 1024)
        e.render(&buf, 1024)
        let t = e.frame.seq.tickPos
        #expect(t > 0)
        e.halt()
        #expect(!e.playing)
        #expect(e.frame.seq.tickPos == t)
    }

    @Test func theStaleSlotThroughRenderCalls() {
        var (e, seen) = slotEngine(true)
        // blocks 1..3 of the call see the delay's last output pointer of the block before; the
        // mixer update of the third (counter 16) leaves the compressor id
        e.frame.state.counter = 14
        var buf = [Int16](repeating: 0, count: 2 * 4 * blockLen)
        e.render(&buf, 4 * blockLen)
        func out(_ k: Int32) -> Int32? {
            outRight + 4 * (64 * k + 63)
        }
        #expect(seen.value == [lockWord, out(0), 1, out(2)])
        #expect(e.frame.stackWord == out(3))
        // the partial block renders into the leftover block (a heap address): unknown after it
        seen.value = []
        e.render(&buf, 32)
        #expect(seen.value == [lockWord])
        #expect(e.frame.stackWord == nil)
        // a 0-frame call takes the lock too
        e.render(&buf, 0)
        #expect(e.frame.stackWord == lockWord)
        // with the delay off, the 909 audio's return address is the block's last word
        (e, seen) = slotEngine(false)
        e.render(&buf, 3 * blockLen)
        #expect(seen.value == [lockWord, w909, w909])
    }

    @Test func theClockAndAnEarlierInsertWriteTheSlot() {
        let (e, seen) = slotEngine(false)
        e.frame.seq.setTempo(130_000)
        e.play()
        // a block whose clock reaches a new tick (the step loop) leaves the tempo
        var ticked: [Bool] = []
        for _ in 0..<12 {
            let t = e.frame.seq.tickPos
            e.frame.stackWord = lockWord
            blockOnce(e)
            ticked.append(e.frame.seq.tickPos != t)
        }
        let want: [Int32?] = ticked.map { $0 ? 130_000 : lockWord }
        #expect(ticked.contains(true) && ticked.contains(false))
        #expect(seen.value == want)
        // the compressor on channel 0 (enabled) writes its release factor before the PCF on
        // channel 1
        let seen2 = Cell<[Int32?]>([])
        e.frame.devices.comp = SlotProbe(Cell([]), 0x3F7F_9724)
        e.frame.devices.pcf = SlotProbe(seen2, nil)
        e.frame.devices.mixer.live.compId = 2
        e.frame.devices.mixer.live.pcfId = 2
        e.frame.mixerUpdate()
        blockOnce(e)
        #expect(seen2.value == [0x3F7F_9724])
    }

    @Test func songsBuiltOnOneProcessStateShareIt() {
        let a = Devices.implemented()
        let b = Devices.implementedWith(a.process)
        #expect(a.process.same(b.process))
        #expect(!a.process.same(Devices.implemented().process))
        b.process.refillDelayLine()
        #expect(a.process.delayLine.gate)
    }

    @Test func theGateHelpers() {
        let off = Gate()
        let closed = Gate(on: true, open: false, pattern: 3)
        func open(_ pattern: UInt8) -> Gate {
            Gate(on: true, open: true, pattern: pattern)
        }
        #expect(!off.closed && closed.closed && !open(3).closed)
        // the latch takes the controller's pattern unless the gate is open
        #expect(off.latch(7) == 7 && closed.latch(7) == 7 && open(9).latch(7) == 9)
        #expect(open(1).starts(off) && open(1).starts(closed) && open(2).starts(open(1)))
        #expect(!open(1).starts(open(1)) && !closed.starts(off))
        #expect(closed.stops(off) && closed.stops(open(1)) && !closed.stops(closed))
        #expect(!off.stops(open(1)))
        // the step at the position triggers at once unless the next one starts within `lead`
        // ticks; a shuffled pattern uses the shuffled tick; a pattern of no length triggers
        func at(_ now: Int32, _ shuffled: Int32, _ lead: Double) -> GateClock {
            GateClock(now: now, shuffled: shuffled, tempo: 120_000, playing: true, lead: lead)
        }
        let p: [UInt8] = [0, 16]
        #expect(gateArm(p[...], 0, at(96 + 40, 0, 2.5)) == nil)
        #expect(gateArm(p[...], 0, at(96 + 46, 0, 2.5)) == 142)
        #expect(gateArm(p[...], 0, at(96 + 45, 0, 2.5)) == nil)
        #expect(gateArm(p[...], 0, at(96, 0, 2.5)) == nil)
        #expect(gateArm(p[...], 0, at(768 + 47, 0, 1.0)) == 47)
        #expect(gateArm([1, 16][...], 0, at(47, 30, 2.5)) == nil)
        #expect(gateArm([0, 0][...], 0, at(47, 47, 2.5)) == nil)
    }

    @Test func theNoteClockGivesTheStoppedSongsBlocksTheirTick() {
        let seen = Cell<[Int32]>([])
        let d = Devices.placeholders()
        d.channels[0] = Ticks(seen)
        let e = Engine(sharedTables, d)
        e.setTempo(120_000)
        let inc = 120_000.0 * tempoStep
        func run(_ n: Int) -> [Int32] {
            seen.value = []
            for _ in 0..<n {
                blockOnce(e)
            }
            return seen.value
        }
        // off (every song's start): the stopped song's tick
        #expect(e.frame.noteClock == nil)
        #expect(run(4) == [0, 0, 0, 0])
        // free-running from the song's position, the song clock's advance per block
        e.setNoteClock(.run)
        var c = 0.0
        var want: [Int32] = []
        for _ in 0..<200 {
            c += inc
            want.append(trunc(c))
        }
        #expect(run(200) == want)
        #expect(e.frame.noteClock == c)
        #expect(e.frame.seq.tickPos == 0, "the song stays where it is")
        // Run keeps a running clock
        e.setNoteClock(.run)
        #expect(e.frame.noteClock == c)
        // At sets it before the block, which then adds its advance (as Position does)
        e.setNoteClock(.at(1000.25))
        #expect(run(1) == [trunc(1000.25 + inc)])
        // the playing song's own tick wins, and the clock does not run
        e.play()
        let before = e.frame.noteClock
        let t = run(3)
        #expect(t[2] == e.frame.seq.tickPos)
        #expect(e.frame.noteClock == before)
        // off: the song's tick again
        e.stop()
        e.setNoteClock(.off)
        let p = e.frame.seq.tickPos
        #expect(run(3) == [p, p, p])
    }
}
