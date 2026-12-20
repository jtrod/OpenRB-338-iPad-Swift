// crates/orb-engine/src/tb303/tests.rs and tb303/note_tests.rs, and the
// cases of frame/tests.rs that wait for the TB-303 (FrameTests.swift's header): tracks 1 and 2 of
// `constructor_tracks_hold_the_defaults`, `the_snap_window_is_5_ms_and_at_most_a_quarter_step`
// and `a_closed_gate_silences_its_section_and_does_not_step`. Those two set pattern 0 with the
// panel's msg 44 (frame/edit.rs, a non-goal); here they write the device's patterns directly.

import Testing
@testable import RBEngine
import RBTestKit

typealias T3 = Tb303Device

/// A pattern payload (msg 39) with pattern 0 = `steps` (len 16, no shuffle) and pattern 1.. all
/// rests of length 16. (`payload`)
func tb303Payload(_ params: Tb303Params, _ steps: [[UInt8]]) -> [UInt8] {
    var b = params
    for p in 0..<T3.patternCount {
        b += [0, 16]
        for s in 0..<16 {
            b += p == 0 && s < steps.count ? steps[s] : [0, 0, 0, 0, 0, 1]
        }
    }
    return b
}

let note303: [UInt8] = [0, 0, 0, 0, 0, 0]
let rest303: [UInt8] = [0, 0, 0, 0, 0, 1]
let slide303: [UInt8] = [0, 1, 0, 0, 0, 0]

func tb303Device(_ steps: [[UInt8]]) -> Tb303Device {
    let d = Tb303Device()
    d.data(tb303Payload(T3.defaultParams, steps), false)
    d.relocate(0, 0)
    return d
}

func tb303Ctx() -> BlockContext {
    BlockContext(tables: sharedTables, meterIndex: 0, tempo: 120_000, tick: 0, stackWord: nil)
}

@Suite struct Tb303Tests {
    @Test func ctorState() {
        let d = Tb303Device()
        #expect(d.live == T3.defaultParams)
        #expect(d.params == T3.defaultParams)
        #expect(d.cs1 == 0.5 && d.cs2 == 0.5)
        #expect(d.gateOff == -1 && d.enabled == 1 && d.curPattern == 0)
        #expect(d.ampIn == 0 && d.ampFb == 0 && d.amp == 0 && d.env == 0)
        let p = Array(d.pattern(31))
        #expect(p[0] == 0 && p[1] == 16 && p[2 + 6 * 15 + 5] == 1)
    }

    @Test func pitchOfANote() {
        let d = Tb303Device()
        // tune 64 is table entry 16 = 0 semitones: index 3072, times 16
        d.noteOn([0, 0, 0, 0, 0, 0])
        #expect(d.pitchTarget == 49152 && d.pitch == 49152)
        // note 3, octave up, tune 0 (-12): (3 + 12 - 12)*64 + 3072
        d.live[T3.ctrlTune] = 0
        d.noteOn([3, 0, 0, 1, 0, 0])
        #expect(d.pitchTarget == UInt32((3 * 64 + 3072) * 16))
        // up and down cancel; tune 127 is +12
        d.live[T3.ctrlTune] = 127
        d.noteOn([12, 0, 0, 1, 1, 0])
        #expect(d.pitchTarget == UInt32(((12 + 12) * 64 + 3072) * 16))
    }

    /// task-335: a tone past the pitch table reads on as the original's load does: FILT, then
    /// zeros; a Tune byte of 128..255 reads the i16 after the tune table.
    @Test func pitchPastTheTable() {
        let t = sharedTables
        let filt = t.tb303Filter.flatMap { $0.flatMap { [$0[0], $0[1], $0[2], $0[3]] } }
        #expect(t.tb303Inc(6143).bitPattern == t.tb303Pitch[6143].bitPattern)
        #expect(t.tb303Inc(6144).bitPattern == filt[0].bitPattern)
        #expect(t.tb303Inc(6144 + 32767).bitPattern == filt[32767].bitPattern)
        #expect(t.tb303Inc(6144 + 32768) == 0.0)
        #expect(t.tb303Inc(UInt32.max >> 4) == 0.0)
        // tone 200 with up at tune 0 (-12): index (200 + 12 - 12)*64 + 3072 = 15872, FILT[9728]
        let d = Tb303Device()
        d.live[T3.ctrlTune] = 0
        d.noteOn([200, 0, 0, 1, 0, 0])
        #expect(d.pitchTarget == 15872 * 16)
        #expect(Float(d.glide(t)).bitPattern == filt[15872 - 6144].bitPattern)
        // tone 255 with up at tune 127 (+12): index 279*64 + 3072 = 20928, still in FILT
        d.live[T3.ctrlTune] = 127
        d.noteOn([255, 0, 0, 1, 0, 0])
        #expect(d.pitchTarget >> 4 == 20928)
        // down from note 0 at tune 0: -24 semitones, index 1536, in the table
        d.live[T3.ctrlTune] = 0
        d.noteOn([0, 0, 0, 0, 1, 0])
        #expect(d.pitchTarget >> 4 == 1536)
        // a Tune byte of 128 reads the vtable's first low half, 0x4070 semitones: past FILT
        d.live[T3.ctrlTune] = 128
        d.noteOn([0, 0, 0, 0, 0, 0])
        #expect(d.pitchTarget >> 4 == UInt32(0x4070 * 64 + 3072))
        #expect(d.glide(t) == 0.0)
        // a pitch below 0 (a crafted down byte) wraps to a huge index: zeros, no trap
        d.live[T3.ctrlTune] = 0
        d.noteOn([0, 0, 0, 0, 255, 0])
        #expect(d.pitchTarget == UInt32(bitPattern: (((-12 - 3060) << 6) + 0xC00) << 4))
        #expect(d.glide(t) == 0.0)
    }

    @Test func noteOnCoefficientsBySoundModel() {
        let d = Tb303Device()
        d.live[T3.ctrlResonance] = 64
        d.live[T3.ctrlDecay] = 100
        d.noteOn(note303)
        let c = Float((64.0 * Double(bitPattern: 0x3F14_A429_9AE3_DC33) + Double(bitPattern: 0x3FEF_AE14_7AE1_47AE))
            * Double(bitPattern: 0x3FEF_F7CE_D916_872B))
        var v = Double(c)
        for _ in 0..<6 {
            v = v * v
        }
        #expect(d.accCoef == Float(v))
        #expect(d.ampIn == 1.0 && d.ampFb == 0.0 && d.env == 1.0 && d.retrig)
        let w = Tb303Device()
        w.vintage = true
        w.live = d.live
        w.noteOn(note303)
        v = Double(c)
        v = v * v
        v = v * v
        #expect(w.accCoef == Float(v))
        #expect(w.ampIn == Float(bitPattern: 0x3DCC_CCCD) && w.ampFb == Float(bitPattern: 0x3F66_6666))
        // the accent replaces the decay and sets the amount
        d.noteOn([0, 0, 1, 0, 0, 0])
        #expect(d.envDecay == squareN(Float(bitPattern: 0x3F7F_EBAF), 6))
        #expect(d.accAmount == Float(64.0 * Double(bitPattern: 0x3F98_3060_C183_060C)))
    }

    @Test func restSetsPitchButNotTheGate() {
        let d = Tb303Device()
        d.noteOn([5, 0, 0, 0, 0, 1])
        #expect(d.gateLevel == 0.0)
        #expect(!d.retrig)
        #expect(d.pitchTarget == UInt32((5 * 64 + 3072) * 16))
    }

    /// A length of 0 is the `div` fault at 0x10025423 (task-337, OB-27), before anything is
    /// stored.
    @Test func aZeroLengthFaultsBeforeAnyStore() throws {
        let d = tb303Device([note303, note303])
        d.start(0)
        try d.step(0, 0, 120_000)
        d.patterns[1] = 0
        let before = (d.live, d.lastPos, d.gateOff, d.wrapped, d.gateLevel)
        #expect(throws: ZeroLength(pattern: 0)) { try d.step(48, 48, 120_000) }
        #expect(d.live == before.0 && d.lastPos == before.1 && d.gateOff == before.2)
        #expect(d.wrapped == before.3 && d.gateLevel == before.4)
    }

    /// A step past the 16th reads the bytes after its pattern (task-337, OB-27): the next
    /// pattern's header and steps two bytes off, after pattern 31 the live block (`+0xC7C`), then 0.
    @Test func stepsPastThe16thReadAfterThePattern() throws {
        let d = tb303Device([])
        func step(_ p: Int, _ s: Int) -> [UInt8] {
            (0..<6).map { d.objectByte(p * T3.patternLen + 2 + 6 * s + $0) }
        }
        // pattern 1's header (shuffle 0, length 16), then its step 0 (a rest) from byte 0
        d.patterns[T3.patternLen + 2] = 5
        #expect(step(0, 16) == [0, 16, 5, 0, 0, 0])
        #expect(step(0, 17) == [0, 1, 0, 0, 0, 0])
        // pattern 31's steps 16 and 17 are the live block, step 18 is past it
        d.live[T3.lastStep] = 9
        let l = d.live
        #expect(step(31, 16) == Array(l[0..<6]))
        #expect(step(31, 17) == [l[6], l[7], l[8], 9, 0, 0])
        #expect(step(31, 18) == [0, 0, 0, 0, 0, 0])
        // a pattern of length 17 plays its step 16: note 0 with rest 0 opens the gate, the slide
        // byte 16 sets the slide
        d.patterns[1] = 17
        d.start(0)
        for s in Int32(0)...16 {
            try d.step(48 * s, 48 * s, 120_000)
        }
        #expect(d.live[T3.lastStep] == 16 && d.gateLevel == 1.0 && d.slide)
    }

    @Test func gateOffAfterHalfAStep() throws {
        let d = tb303Device([note303, note303])
        d.start(0)
        try d.step(0, 0, 120_000)
        #expect(d.gateLevel == 1.0 && d.gateOff == 24)
        try d.step(23, 23, 120_000)
        #expect(d.gateLevel == 1.0)
        try d.step(24, 24, 120_000)
        #expect(d.gateLevel == 0.0 && d.gateOff == -1)
        #expect(d.ampIn == Float(bitPattern: 0x3D81_0625) && d.ampFb == Float(bitPattern: 0x3F6F_DF3B))
        // the next step triggers again
        try d.step(48, 48, 120_000)
        #expect(d.gateLevel == 1.0 && d.gateOff == 72 && d.live[T3.lastStep] == 1)
    }

    /// The scenario "Slides".
    @Test func slideTiesIntoTheNextStep() throws {
        let d = tb303Device([slide303, note303, rest303])
        d.start(0)
        try d.step(0, 0, 120_000)
        try d.step(30, 30, 120_000)
        // the note-off is skipped: the gate stays open across the slide
        #expect(d.gateLevel == 1.0)
        d.env = 0.5
        try d.step(48, 48, 120_000)
        // the slid-into note does not restart the envelope or the pitch
        #expect(d.env == 0.5 && !d.slide)
        try d.step(72, 72, 120_000)
        #expect(d.gateLevel == 0.0)
    }

    @Test func patternChangesAtTheBarLine() throws {
        let d = tb303Device([[UInt8]](repeating: note303, count: 16))
        d.songMode = true
        d.start(0)
        try d.step(0, 0, 120_000)
        d.setParam(UInt8(T3.ctrlPattern), 1)
        try d.step(48, 48, 120_000)
        #expect(d.curPattern == 0)
        try d.step(768, 768, 120_000)
        #expect(d.curPattern == 1 && d.patStart == 768)
        // pattern 1 is all rests: the gate stays closed
        try d.step(800, 800, 120_000)
        try d.step(816, 816, 120_000)
        #expect(d.gateLevel == 0.0)
    }

    @Test func shuffleFlagSelectsTheShuffledTick() throws {
        let d = tb303Device([note303, note303])
        d.patterns[0] = 1
        d.start(0)
        try d.step(0, 0, 120_000)
        // tick 48 shuffled to 40 is still step 0
        try d.step(48, 40, 120_000)
        #expect(d.live[T3.lastStep] == 0)
        try d.step(60, 48, 120_000)
        #expect(d.live[T3.lastStep] == 1)
    }

    @Test func relocateReadsThePositionNotItsArgument() {
        let d = tb303Device([])
        d.live[T3.ctrlPattern] = 3
        d.live[T3.ctrlEnabled] = 0
        d.relocate(0, 1600)
        #expect(d.patStart == 1536 && d.curPattern == 3 && d.enabled == 0)
        d.start(800)
        #expect(d.patStart == 768 && d.wrapped)
    }

    @Test func songModeKeepsTheLiveParameters() {
        let d = Tb303Device()
        d.setSongMode(true)
        var p = T3.defaultParams
        p[T3.ctrlCutoff] = 99
        d.data(tb303Payload(p, []), true)
        #expect(d.live[T3.ctrlCutoff] == 20 && d.params[T3.ctrlCutoff] == 99)
        d.setParam(UInt8(T3.ctrlCutoff), 50)
        d.setSongMode(false)
        #expect(d.live[T3.ctrlCutoff] == 99)
    }

    @Test func resetKeepsTheCoefficients() {
        let d = Tb303Device()
        d.coefs = SIMD4<Float>(1.0, 2.0, 3.0, 4.0)
        d.retrig = true
        d.phase = 0.25
        d.cs1 = 0.1
        d.slide = true
        d.reset()
        #expect(d.coefs == SIMD4<Float>(1.0, 2.0, 3.0, 4.0) && d.retrig)
        #expect(d.phase == 0.0 && d.cs1 == 0.5 && d.cs2 == 0.5 && d.gateOff == -1)
        // slot 6 after the reset: the release constants
        #expect(!d.slide && d.ampIn == Float(bitPattern: 0x3D81_0625) && d.ampFb == Float(bitPattern: 0x3F6F_DF3B))
    }

    @Test func initTrackQuantisesThePatternControllers() {
        let d = Tb303Device()
        let tr = Solo(.tb303_1)
        var tm = TrackMut(track: tr.track, pool: tr.pool)
        d.initTrack(&tm)
        tr.track = tm.track
        tr.pool = tm.pool
        let ev = tr.events
        #expect(ev.count == 9)
        #expect(ev.allSatisfy { $0.tick == 0 && $0.value == T3.defaultParams[Int($0.ctrl)] })
        tr.insert(24, UInt8(T3.ctrlEnabled), 0)
        tr.insert(24, UInt8(T3.ctrlCutoff), 5)
        let late = tr.events.dropFirst(9).map { [$0.tick, Int32($0.ctrl)] }
        #expect(late == [[24, Int32(T3.ctrlCutoff)], [768, Int32(T3.ctrlEnabled)]])
    }

    @Test func idleOutputIsZeroAndThePhaseRuns() {
        let ctx = tb303Ctx()
        for vintage in [false, true] {
            let d = Tb303Device()
            d.vintage = vintage
            var bus = Block(repeating: 1.0, count: blockLen)
            d.process(&bus, ctx)
            #expect(bus.allSatisfy { $0 == 0.0 })
            let inc = Double(sharedTables.tb303Pitch[0])
            var ph = 0.0
            for _ in 0..<blockLen {
                ph += inc
            }
            #expect(d.phase == Float(ph))
        }
    }

    @Test func aNoteSoundsInBothModels() throws {
        let ctx = tb303Ctx()
        for vintage in [false, true] {
            let d = tb303Device([note303])
            d.vintage = vintage
            d.start(0)
            try d.step(0, 0, 120_000)
            var peak: Float = 0
            for _ in 0..<20 {
                var bus = Block(repeating: 0, count: blockLen)
                d.process(&bus, ctx)
                peak = bus.reduce(peak) { max($0, abs($1)) }
            }
            #expect(peak > 0.05, "vintage \(vintage): peak \(peak)")
            // the 2.0 engine started its coefficients without a ramp and cleared the flag; the
            // Vintage loop does not read it
            #expect(d.retrig == vintage)
        }
    }

    /// The scenario "A pattern number past the last pattern": a pattern number above 31 (a song
    /// file's pattern byte, OB-29, task-341) reads its header past the 32 patterns as the step
    /// function does: pattern 32's is the first two bytes of the live block, from 33 on the zeros
    /// past it (task-339 A), a length of 0 and so the step's divide error.
    @Test func patternNumbersPast31ReadAfterThePatterns() {
        let d = tb303Device([])
        d.patterns[T3.patternLen * 31 + 1] = 9
        #expect(d.header(31) == [0, 9])
        let l = d.live
        #expect(d.header(32) == [l[0], l[1]])
        for p: UInt8 in [33, 128, 255] {
            #expect(d.header(p) == [0, 0], "pattern \(p)")
            d.curPattern = p
            #expect(throws: ZeroLength(pattern: p)) { try d.step(0, 0, 120_000) }
        }
    }

    // ---------------------------------------------------------------- the frame's cases

    /// The ctor defaults of the 303s' tracks (`sub_10018C20`; frame/tests.rs
    /// `constructor_tracks_hold_the_defaults`).
    @Test func constructorTracksHoldThe303Defaults() {
        let e = Engine(sharedTables, Devices.implemented())
        let want: [[UInt8]] = [1, 0, 64, 20, 90, 20, 100, 64, 0].enumerated().map { [UInt8($0.offset), $0.element] }
        for t in [1, 2] {
            #expect(ctorEvents(e, t) == want)
        }
    }

    @Test func theSnapWindowIs5MsAndAtMostAQuarterStep() {
        // 5 ms is 1.92 ticks at 120 BPM (a block advances 0.56) and 16 ticks at 999 BPM (a block
        // 4.64), capped at 12. A gate opening `before` ticks before step 2 (tick 96) plays step 1
        // at once (sound in the next block) or waits for step 2 (the next block is silent).
        for (tempo, before, waits): (UInt32, Double, Bool) in [
            (120_000, 1.5, true), (120_000, 2.5, false), (999_000, 11.5, true), (999_000, 13.5, false),
        ] {
            let e = Engine(sharedTables, Devices.implemented())
            let d = e.frame.devices.channels[0] as! Tb303Device
            var pat = [UInt8](repeating: 0, count: 98)
            pat[1] = 16
            d.patterns.replaceSubrange(0..<98, with: pat)
            e.setTempo(tempo)
            let closed = Gate(on: true, open: false, pattern: 0)
            e.setGate(.tb303_1, closed)
            e.play()
            // the mixer's gains settle, the section closed
            var buf = [Int16](repeating: 0, count: 2 * 4096)
            e.render(&buf, 4096)
            let at = 96.0 - before
            e.locate(UInt32(at))
            e.frame.seq.pos = at
            e.setGate(.tb303_1, Gate(on: true, open: true, pattern: 0))
            var block = [Int16](repeating: 0, count: 2 * 64)
            e.render(&block, 64)
            #expect(block.allSatisfy { $0 == 0 } == waits, "\(tempo) \(before): waits \(waits)")
        }
    }

    @Test func aClosedGateSilencesItsSectionAndDoesNotStep() {
        let e = Engine(sharedTables, Devices.implemented())
        let d = e.frame.devices.channels[0] as! Tb303Device
        // 303 #1: every step a note, no rest; the mixer's gains settle while it plays
        var pat = [UInt8](repeating: 0, count: 98)
        pat[1] = 16
        d.patterns.replaceSubrange(0..<98, with: pat)
        e.play()
        var buf = [Int16](repeating: 0, count: 2 * 4096)
        e.render(&buf, 4096)
        #expect(buf.contains { $0 != 0 }, "it plays")
        let closed = Gate(on: true, open: false, pattern: 0)
        e.setGate(.tb303_1, closed)
        let step = d.live[9]
        e.render(&buf, 4096)
        // the one-block fade, then silence
        #expect(buf[(2 * 64)...].allSatisfy { $0 == 0 }, "the bus is zeroed")
        #expect(d.live[9] == step, "no step")
        // open on pattern 0 at once: the step at the position, then it steps on
        e.setGate(.tb303_1, Gate(on: true, open: true, pattern: 0))
        e.render(&buf, 4096)
        #expect(buf.contains { $0 != 0 }, "it plays again")
        #expect(Int32(d.live[9]) == e.frame.seq.tickPos / 48 % 16)
        // off: the original's path
        e.setGate(.tb303_1, Gate())
        #expect(d.gate == Gate())
    }
}

// ---------------------------------------------------------------- note mode (note_tests.rs)

/// A step `{note, slide, accent, up, down, rest}` that plays.
func playStep(_ note: UInt8, _ slide: Bool, _ accent: Bool, _ up: Bool, _ down: Bool) -> [UInt8] {
    [note, slide ? 1 : 0, accent ? 1 : 0, up ? 1 : 0, down ? 1 : 0, 0]
}

/// The ticks per block: a step (48 ticks) is 4 blocks, its gate-off (24) at the third.
let ticksPerTestBlock: Int32 = 12
let blocksPerStep = 4

/// `blocks` blocks of the step path playing `steps` (from the bar's start) and of note mode with
/// `events` (block, MIDI note, velocity; 0 a note-off), each applied before its block's audio as
/// the sequencer's step is; both at Tune `tune`. Returns both outputs. (`both`)
func both(_ steps: [[UInt8]], _ events: [(Int, UInt8, UInt8)], _ blocks: Int, _ tune: UInt8, _ vintage: Bool)
    -> ([Float], [Float])
{
    let ctx = tb303Ctx()
    var params = T3.defaultParams
    params[T3.ctrlTune] = tune
    let a = Tb303Device()
    a.data(tb303Payload(params, steps), false)
    a.setSoundModel(vintage)
    a.relocate(0, 0)
    a.start(0)
    let b = Tb303Device()
    b.data(tb303Payload(params, []), false)
    b.setSoundModel(vintage)
    var oa: [Float] = []
    var ob: [Float] = []
    for k in 0..<blocks {
        try! a.step(Int32(k) * ticksPerTestBlock, Int32(k) * ticksPerTestBlock, 120_000)
        for (at, note, velocity) in events where at == k {
            if velocity == 0 {
                b.liveNoteOff(note)
            } else {
                b.liveNoteOn(note, velocity)
            }
        }
        var bus = Block(repeating: 0, count: blockLen)
        a.process(&bus, ctx)
        oa += bus
        bus = Block(repeating: 0, count: blockLen)
        b.process(&bus, ctx)
        ob += bus
    }
    return (oa, ob)
}

/// The step path and note mode give the same samples, which are not silence. (`check`)
func checkNotes(_ steps: [[UInt8]], _ events: [(Int, UInt8, UInt8)], _ tune: UInt8) {
    let blocks = steps.count * blocksPerStep
    for vintage in [false, true] {
        let (a, b) = both(steps, events, blocks, tune, vintage)
        #expect(a.contains { $0 != 0.0 })
        let first = a.indices.first { a[$0].bitPattern != b[$0].bitPattern }
        #expect(first == nil, "vintage \(vintage): first difference")
    }
}

/// The note-on and note-off of each step `(block of the step, MIDI note, velocity)` with the
/// note-off at the step's gate-off (the step's third block). (`notes`)
func stepNotes(_ steps: [(UInt8, UInt8)]) -> [(Int, UInt8, UInt8)] {
    var e: [(Int, UInt8, UInt8)] = []
    for (k, (note, velocity)) in steps.enumerated() {
        let at = k * blocksPerStep
        e.append((at, note, velocity))
        e.append((at + 2, note, 0))
    }
    return e
}

/// The pitch target of MIDI note `m` at Tune center.
func target(_ m: Int) -> UInt32 {
    UInt32((64 * (m - 36) + 3072) * 16)
}

@Suite struct Tb303NoteTests {
    @Test func pitchAccentAndGateAsTheSteps() {
        // C, E with accent, G an octave up, C' an octave down: MIDI 36 + note + 12*up - 12*down
        let steps = [
            playStep(0, false, false, false, false), playStep(4, false, true, false, false),
            playStep(7, false, false, true, false), playStep(12, false, true, false, true),
        ]
        let events = stepNotes([(36, 80), (40, 100), (55, 99), (36, 127)])
        checkNotes(steps, events, 64)
        // the Tune knob adds its semitones at the note-on, in both paths
        checkNotes(steps, events, 0)
        checkNotes(steps, events, 100)
    }

    @Test func anOverlappingNoteSlidesAsASlidingStep() {
        // C slides into G (no attack, the glide), G slides down into D#
        let steps = [
            playStep(0, true, false, false, false), playStep(7, true, true, false, false),
            playStep(3, false, false, false, false),
        ]
        let events: [(Int, UInt8, UInt8)] = [
            (0, 36, 64),
            // the next note comes while the held one sounds; the held one is let go after it
            (4, 43, 110), (4, 36, 0), (8, 39, 64), (9, 43, 0), (10, 39, 0),
        ]
        checkNotes(steps, events, 64)
    }

    @Test func aSamePitchOverlapIsATie() {
        // C slides into C with accent: one note, the accent changing at the second step
        let steps = [playStep(0, true, false, false, false), playStep(0, false, true, false, false)]
        // the key pressed again while held, then one note-off: a key is held once (task-258)
        checkNotes(steps, [(0, 36, 80), (4, 36, 120), (6, 36, 0)], 64)
    }

    @Test func aKeyIsHeldOnce() {
        let d = Tb303Device()
        d.keyOn(36, 64)
        d.keyOn(40, 64)
        // 36 again: its old entry goes and it is the newest, slid to from 40 (no attack)
        d.retrig = false
        d.keyOn(36, 64)
        #expect(d.heldLen == 2 && !d.retrig && d.pitchTarget == target(36))
        // one note-off lets it go: back to 40
        d.keyOff(36)
        #expect(d.heldLen == 1 && d.pitchTarget == target(40) && d.gateLevel == 1.0)
        // a second note-off of it is stray: nothing
        d.keyOff(36)
        #expect(d.heldLen == 1 && d.pitchTarget == target(40) && d.gateLevel == 1.0)
        d.keyOff(40)
        #expect(d.heldLen == 0 && d.gateLevel == 0.0)
    }

    @Test func aLostNoteOffHealsAtTheKeysNextNoteOff() {
        // 36's note-off is lost: 40 slides from it, and 40's release slides back to it
        let d = Tb303Device()
        d.keyOn(36, 64)
        d.retrig = false
        d.keyOn(40, 64)
        #expect(!d.retrig)
        d.keyOff(40)
        #expect(d.heldLen == 1 && d.gateLevel == 1.0 && d.pitchTarget == target(36))
        // 36 played and let go again: nothing is held, the gate closes
        d.keyOn(36, 64)
        d.keyOff(36)
        #expect(d.heldLen == 0 && d.gateLevel == 0.0)
        // the next note attacks
        d.keyOn(43, 64)
        #expect(d.retrig)
    }

    @Test func allOffLetsEveryKeyGo() {
        let d = Tb303Device()
        // nothing held: nothing changes
        d.keyAllOff()
        #expect(d.heldLen == 0 && d.gateLevel == 0.0 && d.ampIn == 0.0)
        d.keyOn(36, 64)
        d.keyOn(40, 127)
        let e = d.copy()
        d.keyAllOff()
        #expect(d.heldLen == 0 && d.gateLevel == 0.0 && !d.slide)
        // as the note-offs of both keys
        e.keyOff(36)
        e.keyOff(40)
        #expect(d.gateLevel == e.gateLevel && d.ampIn == e.ampIn && d.ampFb == e.ampFb)
        #expect(d.pitchTarget == e.pitchTarget)
        // the next note attacks
        d.retrig = false
        d.keyOn(43, 64)
        #expect(d.retrig)
    }

    @Test func thePitchOfAMidiNote() {
        let d = Tb303Device()
        // MIDI 36 is the pattern's C at Tune center: index 3072, times 16
        d.keyOn(36, 64)
        #expect(d.pitchTarget == 49152 && d.pitch == 49152 && d.gateLevel == 1.0)
        d.keyOff(36)
        #expect(d.gateLevel == 0.0)
        // A4 (69) is 440 Hz: the phase runs from -1 to 1, so f = tab * 22050
        d.keyOn(69, 64)
        let f = Double(sharedTables.tb303Pitch[Int(d.pitchTarget >> 4)]) * 22050.0
        #expect(abs(f - 440.0) < 1e-3, "\(f)")
    }

    @Test func notesOutsideThePitchTableAreIgnored() {
        let d = Tb303Device()
        // Tune center: MIDI 0..83
        for (note, plays): (UInt8, Bool) in [(0, true), (83, true), (84, false), (127, false)] {
            d.keyOn(note, 64)
            #expect((d.heldLen == 1) == plays, "note \(note)")
            #expect(d.gateLevel == (plays ? 1.0 : 0.0), "note \(note)")
            d.keyOff(note)
            #expect(d.heldLen == 0 && d.gateLevel == 0.0)
        }
        // Tune -12 (knob 0): up to 95; Tune +12 (127): up to 71
        d.live[T3.ctrlTune] = 0
        d.keyOn(95, 64)
        #expect(d.pitchTarget == UInt32((64 * 47 + 3072) * 16))
        d.keyOff(95)
        d.keyOn(96, 64)
        #expect(d.heldLen == 0)
        d.live[T3.ctrlTune] = 127
        d.keyOn(72, 64)
        #expect(d.heldLen == 0)
        d.keyOn(71, 64)
        #expect(d.heldLen == 1)
    }

    @Test func accentFromVelocity100() {
        let d = Tb303Device()
        d.keyOn(36, 99)
        #expect(d.accAmount == 0.0)
        d.keyOff(36)
        d.keyOn(36, 100)
        #expect(d.accAmount == Float(64.0 * Double(bitPattern: 0x3F98_3060_C183_060C)))
    }

    @Test func lastNotePriorityAndLegato() {
        let d = Tb303Device()
        d.keyOn(36, 64)
        #expect(d.retrig)
        d.retrig = false
        d.env = 0.5
        d.keyOn(43, 64)
        d.keyOn(48, 127)
        // the newest sounds, slid to: no new attack
        #expect(d.pitchTarget == target(48) && !d.retrig && d.env == 0.5)
        #expect(d.pitch != d.pitchTarget)
        // releasing a note that does not sound changes nothing
        d.keyOff(43)
        #expect(d.pitchTarget == target(48) && d.heldLen == 2)
        // releasing the sounding note slides back to the newest still held, with its accent
        d.keyOff(48)
        #expect(d.pitchTarget == target(36) && d.accAmount == 0.0 && d.gateLevel == 1.0)
        #expect(d.env == 0.5 && !d.retrig)
        // the last release closes the gate
        d.keyOff(36)
        #expect(d.gateLevel == 0.0 && d.heldLen == 0)
        // a note-off of a note not held does nothing
        d.keyOff(50)
        #expect(d.gateLevel == 0.0)
    }

    @Test func playAndSilenceForgetTheHeldNotes() {
        let d = Tb303Device()
        d.keyOn(36, 64)
        d.start(0)
        #expect(d.heldLen == 0)
        d.keyOn(36, 64)
        d.silence()
        #expect(d.heldLen == 0 && d.gateLevel == 0.0)
        // a fresh note after it attacks
        d.retrig = false
        d.keyOn(40, 64)
        #expect(d.retrig)
    }
}
