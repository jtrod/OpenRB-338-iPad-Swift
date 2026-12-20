// crates/orb-engine/src/tr808/tests.rs and tr808/note_tests.rs.
//
// `set_samples_silences_then_replaces_the_table` is ported without its `Retired` assertions: the old table and the voices' samples are not handed to a player's list here.

import Testing
@testable import RBEngine
import RBTestKit

fileprivate typealias D = Tr808Device

/// A sample set whose resource `id` holds `frames(id)` frames of the value `id - 999` (the
/// built-in kit's slot number), so every voice's sample can be told apart. (tests `set`: `id - 900`
/// frames; note_tests `set(frames)`)
fileprivate func slotSet(_ frames: (Int) -> Int) -> SampleSet {
    try! SampleSet(
        (0..<sampleCount).map { i in
            let id = Int(firstSampleID) + i
            return Sample(audio: [Int16](repeating: Int16(id - 999), count: frames(id)))
        })
}

fileprivate func set() -> SampleSet {
    slotSet { $0 - 900 }
}

/// The slot a voice's sample came from. (`slot_of`)
fileprivate func slotOf(_ s: Sample?) -> Int16 {
    s!.audio.first!
}

/// A msg 56 payload with pattern 0 = `steps` (length 16, no shuffle), the rest empty. (`payload`)
fileprivate func payload(_ params: Tr808Params, _ steps: [[UInt8]]) -> [UInt8] {
    var b = params
    for p in 0..<D.patternCount {
        b += [0, 16]
        for s in 0..<16 {
            b += p == 0 && s < steps.count ? steps[s] : [UInt8](repeating: 0, count: 12)
        }
    }
    return b
}

/// (tests `device`)
fileprivate func device(_ params: Tr808Params, _ steps: [[UInt8]]) -> Tr808Device {
    let d = Tr808Device(set(), ProcessState())
    d.data(payload(params, steps), false)
    d.relocate(0, 0)
    d.start(0)
    return d
}

/// (`row`)
fileprivate func row(_ cols: [Int]) -> [UInt8] {
    var r = [UInt8](repeating: 0, count: 12)
    for c in cols {
        r[c] = 1
    }
    return r
}

fileprivate let k64 = Double(K808.k)

fileprivate func ctx808() -> BlockContext {
    BlockContext(tables: sharedTables, meterIndex: 0, tempo: 120_000, tick: 0, stackWord: nil)
}

@Suite struct Tr808Tests {
    /// (`ctor_state`)
    @Test func ctorState() {
        let d = Tr808Device(set(), ProcessState())
        #expect(d.live == D.defaultParams && d.params == D.defaultParams)
        #expect(d.curPattern == 0 && d.enabled == 1 && !d.wrapped && d.lastPos == 0)
        let p = Array(d.pattern(31))
        #expect([p[0], p[1], p[2], p[193]] == [0, 16, 0, 0])
        #expect(!d.simple[0].v.active && !d.dual.v.active)
        // T808[64] = 256 (unit speed)
        #expect(d.tomStep[64] == 256)
    }

    /// (`accent_and_the_simple_instruments`)
    @Test func accentAndTheSimpleInstruments() throws {
        var p = D.defaultParams
        p[D.ctrlAccent] = 127
        p[D.rsLevel] = 100
        p[D.cbLevel] = 50
        let d = device(p, [row([D.ac, D.rs, D.cp, D.cb]), row([D.rs])])
        try d.step(0, 0, 0)
        // f32(1 * 127 * 0.03125 + 1)
        #expect(d.accent == 4.96875)
        let lev = { (l: Double) in Float((((k64 * l) * l) * Double(K808.levelScale)) * 4.96875) }
        // the trigger folds in 2^-15
        let g = { (l: Double) in Float(Double(lev(l)) / 32768.0) }
        #expect(d.simple[0].v.g == g(100) && d.simple[1].v.g == g(100) && d.simple[2].v.g == g(50))
        // the selectors are 0: CL and MA
        #expect(slotOf(d.simple[0].v.sample) == Int16(D.Slot.cl))
        #expect(slotOf(d.simple[1].v.sample) == Int16(D.Slot.ma))
        #expect(slotOf(d.simple[2].v.sample) == Int16(D.Slot.cb))
        #expect(d.simple[0].v.m == 1.0 && d.simple[0].v.hold == 0)
        // the same step again does not retrigger; the next one does, without the accent
        d.simple[0].v.g = 0.0
        try d.step(24, 24, 0)
        #expect(d.simple[0].v.g == 0.0)
        d.live[D.rsSelect] = 1
        try d.step(48, 48, 0)
        #expect(d.accent == 1.0)
        #expect(slotOf(d.simple[0].v.sample) == Int16(D.Slot.rs))
    }

    /// (`open_hihat_holds_and_the_closed_hihat_chokes_it`)
    @Test func openHihatHoldsAndTheClosedHihatChokesIt() throws {
        var p = D.defaultParams
        p[D.ohLevel] = 101
        p[D.ohDecay] = 10
        p[D.chLevel] = 100
        let d = device(p, [row([D.oh]), row([D.oh, D.ch])])
        try d.step(0, 0, 0)
        let oh = d.simple[3].v
        #expect(oh.hold == 40 && oh.m == K808.ohDecayM && slotOf(oh.sample) == Int16(D.Slot.oh))
        // level 101 >> 1 = 50
        var g = Float(((k64 * 50.0) * 50.0) * Double(K808.levelScale))
        #expect(oh.g == Float(Double(g) / 32768.0))
        // OH then CH on one step: CH clears every SIMPLE voice's hold, OH's included
        try d.step(48, 48, 0)
        #expect(d.simple[3].v.hold == 0 && d.simple[3].v.active)
        let ch = d.simple[4].v
        // (2 * 100) / 3 = 66
        g = Float(((k64 * 66.0) * 66.0) * Double(K808.levelScale))
        #expect(ch.g == Float(Double(g) / 32768.0) && ch.m == 1.0 && slotOf(ch.sample) == 12)
    }

    /// (`bass_drum_alternates_voices_through_the_global_flag`)
    @Test func bassDrumAlternatesVoicesThroughTheGlobalFlag() throws {
        var p = D.defaultParams
        p[D.bdLevel] = 100
        p[D.bdTone] = 64
        p[D.bdDecay] = 64
        var d = device(p, [row([D.bd]), row([D.bd]), row([D.bd])])
        let pr = d.process
        try d.step(0, 0, 0)
        let c = tr808Tone[4]
        let x = ((k64 * 100.0) * 100.0) * Double(K808.levelScale)
        let g = Float((1.0 - Double(c)) * x)
        let a = d.filter[0]
        #expect(a.v.active && a.c == c && a.v.m == tr808Decay[8])
        #expect(a.v.g == Float(Double(g) / 32768.0))
        #expect(d.filter[1].v.m == K808.bdFade && pr.bd808 == 1)
        try d.step(48, 48, 0)
        #expect(d.filter[1].v.active && d.filter[0].v.m == K808.bdFade && pr.bd808 == 0)
        // a preset flag picks voice B first
        d = device(p, [row([D.bd])])
        d.process.bd808 = 1
        try d.step(0, 0, 0)
        #expect(d.filter[1].v.active && !d.filter[0].v.active)
    }

    /// (`snare_noise_follows_seq808_at_the_global_counter`)
    @Test func snareNoiseFollowsSeq808AtTheGlobalCounter() throws {
        var p = D.defaultParams
        p[D.sdLevel] = 127
        p[D.sdTone] = 127
        p[D.sdSnappy] = 64
        let d = device(p, (0..<16).map { _ in row([D.sd]) })
        var noise: [Int16] = []
        for s in Int32(0)..<5 {
            try d.step(48 * s, 48 * s, 0)
            noise.append(slotOf(d.dual.b))
        }
        // counter 1..5: SEQ808 = 1, 2, 3, 1, 0 -> noise slots 8, 9, 10, 8, 7
        #expect(noise == [8, 9, 10, 8, 7])
        #expect(d.process.drumCounters.snare808 == 5)
        // tone 127: (127*5) >> 7 = 4 -> SD5 (slot 6)
        #expect(slotOf(d.dual.v.sample) == 6)
        let g1 = Float(((k64 * 127.0) * 127.0) * Double(K808.sdScale))
        let sk = 64.0 * k64
        #expect(d.dual.v.g == Float(Double(g1) / 32768.0) && d.dual.g2 == Float(sk * sk))
    }

    /// (`toms_pick_the_tom_or_the_conga_and_the_tune_step`)
    @Test func tomsPickTheTomOrTheCongaAndTheTuneStep() throws {
        var p = D.defaultParams
        p[D.ltLevel + 1] = 0
        p[D.mtLevel + 2] = 1
        p[D.htLevel] = 80
        p[D.htLevel + 1] = 127
        let d = device(p, [row([D.lt, D.mt, D.ht])])
        try d.step(0, 0, 0)
        let t = tr808TomStep()
        let slots = d.pitched.map { slotOf($0.v.sample) }
        #expect(slots == [Int16(D.Slot.lc), Int16(D.Slot.mt), Int16(D.Slot.hc)])
        #expect(d.pitched[0].step == UInt32(t[0]) && d.pitched[2].step == UInt32(t[127]))
        let g = Float(((k64 * 80.0) * 80.0) * k64)
        #expect(d.pitched[2].v.g == Float(Double(g) / 32768.0))
    }

    /// (`disabled_or_pattern_change_at_the_bar_line`)
    @Test func disabledOrPatternChangeAtTheBarLine() throws {
        let d = device(D.defaultParams, [row([D.cb])])
        d.live[D.ctrlEnabled] = 0
        // the enable is latched only at the bar line
        try d.step(0, 0, 0)
        #expect(!d.simple[2].v.active)
        d.live[D.ctrlEnabled] = 1
        d.live[D.ctrlPattern] = 1
        // step 15, then the wrap to step 0 at the next bar line
        try d.step(720, 720, 0)
        #expect(d.curPattern == 0)
        try d.step(768, 768, 0)
        #expect(!d.wrapped)
        #expect(d.curPattern == 1 && d.patStart == 768 && d.enabled == 1)
        // pattern 1 is empty
        #expect(!d.simple[2].v.active)
    }

    /// (`audio_zeroes_the_bus_and_sums_in_order`)
    @Test func audioZeroesTheBusAndSumsInOrder() throws {
        var p = D.defaultParams
        p[D.cbLevel] = 127
        let d = device(p, [row([D.cb])])
        let ctx = ctx808()
        var bus = Block(repeating: 5.0, count: blockLen)
        d.process(&bus, ctx)
        #expect(bus == Block(repeating: 0.0, count: blockLen))
        try d.step(0, 0, 0)
        d.process(&bus, ctx)
        let g = d.simple[2].v.g
        #expect(bus[0] == Float(Double(g) * Double(D.Slot.cb)))
        d.silence()
        d.process(&bus, ctx)
        #expect(bus == Block(repeating: 0.0, count: blockLen))
    }

    /// (`init_track_inserts_the_29_controllers`)
    @Test func initTrackInsertsThe29Controllers() {
        let d = Tr808Device(set(), ProcessState())
        let tr = Solo(.tr808)
        var tm = TrackMut(track: tr.track, pool: tr.pool)
        d.initTrack(&tm)
        tr.track = tm.track
        tr.pool = tm.pool
        #expect(tr.events.count == 29)
        #expect(tr.events.allSatisfy { $0.tick == 0 })
        var vals = [UInt8](repeating: 0, count: 29)
        for e in tr.events {
            vals[Int(e.ctrl)] = e.value
        }
        #expect(vals == Array(D.defaultParams[0..<29]))
        // controllers 0 and 1 are quantised to a bar
        #expect(tr.insert(24, 1, 5))
        #expect(tr.events.contains { $0.tick == 768 && $0.ctrl == 1 })
    }

    /// (`song_mode_and_data_copy_all_32_bytes`)
    @Test func songModeAndDataCopyAll32Bytes() {
        let d = Tr808Device(set(), ProcessState())
        var p = D.defaultParams
        p[29] = 7
        d.data(payload(p, []), true)
        // song mode: the block stays in the pattern-mode copy
        #expect(d.params[29] == 7 && d.live[29] == 0)
        d.setSongMode(false)
        #expect(d.live == p)
        d.live[D.chLevel] = 1
        d.setSongMode(true)
        #expect(d.params[D.chLevel] == 1)
        d.setParam(28, 9)
        d.setParam(29, 9)
        #expect(d.live[28] == 9 && d.live[29] == 7)
    }

    /// The ctor's tick-0 events are the defaults of `sub_10018FB0` as read in the disassembly
    /// (Docs/song_load.md section 4.9, task-034), controllers 0..28.
    /// (`init_track_holds_the_ctor_defaults`)
    @Test func initTrackHoldsTheCtorDefaults() {
        let d = Tr808Device(set(), ProcessState())
        let tr = Solo(.tr808)
        var tm = TrackMut(track: tr.track, pool: tr.pool)
        d.initTrack(&tm)
        tr.track = tm.track
        tr.pool = tm.pool
        var vals = [UInt8](repeating: 0xFF, count: 29)
        for e in tr.events {
            vals[Int(e.ctrl)] = e.value
        }
        #expect(
            vals == [
                1, 0, 40, 100, 64, 64, 100, 64, 64, 100, 64, 0, 100, 64, 0, 100, 64, 0, 100, 0, 100, 0,
                100, 100, 0, 100, 100, 100, 100,
            ])
    }

    /// Song msg 19 on the 808 (`sub_10028290`): slot 6, then the table; the next trigger takes its
    /// sample from the new table. (`set_samples_silences_then_replaces_the_table`)
    @Test func setSamplesSilencesThenReplacesTheTable() throws {
        var p = D.defaultParams
        p[D.rsLevel] = 100
        let d = device(p, [row([D.bd, D.sd, D.lt, D.rs]), row([D.rs])])
        try d.step(0, 0, 0)
        #expect(d.simple[0].v.active && d.dual.v.active && d.pitched[0].v.active)
        // a set whose resource `id` holds 300 frames of `999 - id` (minus the 808 slot number)
        let new = try SampleSet(
            (0..<sampleCount).map { i in Sample(audio: [Int16](repeating: -Int16(i) - 1, count: 300)) })
        let old = d.samples
        var r = Retired()
        d.setSamples(new, &r)
        #expect(!d.simple[0].v.active && !d.dual.v.active && !d.pitched[0].v.active)
        #expect(!d.filter.contains { $0.v.active })
        #expect(d.simple[0].v.sample == nil && d.dual.b == nil)
        #expect(d.samples == new)
        // the old table, and the samples of BD (one FILTER voice), SD (A and B), LT and RS/CL
        #expect(r.sets == [old])
        #expect(r.samples.count == 5)
        // the next step: CL (selector 0) from the new table
        try d.step(48, 48, 0)
        #expect(d.simple[0].v.active)
        #expect(slotOf(d.simple[0].v.sample) == -Int16(D.Slot.cl))
    }

    /// Not in the Rust tests: `Engine.setSamples` (song msg 19) hands the set to both drum
    /// channels: the 808 and the 909 take it, silencing their voices.
    @Test func theEngineSwapsTheDrumSamples() throws {
        let eng = Engine(sharedTables, Devices.implemented(samples: kit))
        let d = eng.frame.devices.channels[2] as! Tr808Device
        let e = eng.frame.devices.channels[3] as! Tr909Device
        #expect(d.samples == kit && e.samples == kit)
        d.patterns[2 + D.cb] = 1
        e.patterns[2 + Tr909Device.rs] = 1
        for c in [d, e] as [ChannelDevice] {
            c.relocate(0, 0)
            c.start(0)
            try c.step(0, 0, 0)
        }
        #expect(d.simple[D.simpleCB].v.active)
        #expect(e.simple[Tr909Device.simpleRS].v.active)
        let new = set()
        // the samples the voices hold before the change
        func held(_ s: [SimpleVoice], _ f: [FilterVoice], _ p: [PitchedVoice], _ u: DualVoice) -> Int {
            s.filter { $0.v.sample != nil }.count + f.filter { $0.v.sample != nil }.count
                + p.filter { $0.v.sample != nil }.count + (u.v.sample != nil ? 1 : 0) + (u.b != nil ? 1 : 0)
        }
        let n = held(d.simple, d.filter, d.pitched, d.dual) + held(e.simple, e.filter, e.pitched, e.dual)
        #expect(n > 0)
        var r = Retired()
        eng.setSamples(new, &r)
        // both old tables, and every sample a voice held
        #expect(r.sets == [kit, kit])
        #expect(r.samples.count == n)
        #expect(held(d.simple, d.filter, d.pitched, d.dual) + held(e.simple, e.filter, e.pitched, e.dual) == 0)
        #expect(d.samples == new && e.samples == new)
        #expect(!d.simple[D.simpleCB].v.active)
        #expect(!e.simple[Tr909Device.simpleRS].v.active)
    }

    /// A length of 0 is the step function's `div` fault (task-337, OB-27), before anything is
    /// stored. (`a_zero_length_faults_before_any_store`)
    @Test func aZeroLengthFaultsBeforeAnyStore() {
        let d = device(D.defaultParams, [])
        d.patterns[1] = 0
        let before = (d.live, d.lastPos, d.wrapped)
        #expect(throws: ZeroLength(pattern: 0)) { try d.step(0, 0, 120_000) }
        #expect(d.live == before.0 && d.lastPos == before.1 && d.wrapped == before.2)
    }

    /// A step past the 16th reads the bytes after its pattern (task-337, OB-27): step 16 is the
    /// next pattern's header (AC = its shuffle flag, BD = its length) and its step 0 two bytes
    /// off; after pattern 31 the live block (`+0x1890`), then 0.
    /// (`steps_past_the_16th_read_after_the_pattern`)
    @Test func stepsPastThe16thReadAfterThePattern() {
        let d = device(D.defaultParams, [])
        let row = { (p: Int, s: Int) -> [UInt8] in
            (0..<12).map { d.objectByte(p * D.patternLen + 2 + 12 * s + $0) }
        }
        d.patterns[D.patternLen + 2] = 3
        #expect(row(0, 16) == [0, 16, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        let l = d.live
        #expect(row(31, 16) == Array(l[0..<12]))
        #expect(row(31, 17) == Array(l[12..<24]))
        let r = row(31, 18)
        #expect(Array(r[0..<(l.count - 24)]) == Array(l[24...]))
        #expect(r[(l.count - 24)...].allSatisfy { $0 == 0 })
        #expect(row(31, 19) == [UInt8](repeating: 0, count: 12))
    }

    /// A pattern number above 31 (a song file's pattern byte, OB-29, task-341) reads its header
    /// past the 32 patterns as the step function does: pattern 32's is the first two bytes of the
    /// live block, from 33 on the zeros past it (task-339 A), a length of 0 and so the step's
    /// divide error. (`pattern_numbers_past_31_read_after_the_patterns`)
    @Test func patternNumbersPast31ReadAfterThePatterns() {
        let d = device(D.defaultParams, [])
        d.patterns[D.patternLen * 31 + 1] = 9
        #expect(d.header(31) == [0, 9])
        let l = d.live
        #expect(d.header(32) == [l[0], l[1]])
        for p: UInt8 in [33, 128, 255] {
            #expect(d.header(p) == [0, 0], "pattern \(p)")
            d.curPattern = p
            #expect(throws: ZeroLength(pattern: p)) { try d.step(0, 0, 120_000) }
        }
    }
}

// tr808/note_tests.rs: note mode (task-200): General MIDI drum notes trigger the instruments as a
// step would, and the sounding mask.

/// (note_tests `device`)
fileprivate func noteDevice(_ frames: Int) -> Tr808Device {
    let d = Tr808Device(slotSet { _ in frames }, ProcessState())
    d.relocate(0, 0)
    d.start(0)
    return d
}

/// One voice's gain, multiplier, hold, activity and sample slot.
fileprivate struct VoiceState: Equatable {
    var g: UInt32
    var m: UInt32
    var hold: UInt32
    var active: Bool
    var slot: Int16
}

/// Every voice's gain, multiplier, hold, activity and sample slot. (`voices`)
fileprivate func voices(_ d: Tr808Device) -> [VoiceState] {
    let v = { (v: DrumVoice) in
        VoiceState(
            g: v.g.bitPattern, m: v.m.bitPattern, hold: v.hold, active: v.active,
            slot: v.sample == nil ? -1 : slotOf(v.sample))
    }
    var out = d.simple.map { v($0.v) }
    out += d.pitched.map { v($0.v) }
    out += d.filter.map { v($0.v) }
    out.append(v(d.dual.v))
    out.append(VoiceState(g: d.dual.g2.bitPattern, m: 0, hold: 0, active: false, slot: 0))
    return out
}

/// Every General MIDI note of Docs/midi.md section 5.4: the note, its column, the switch value
/// that makes a step play the same sound, the voice's sample slot. (`NOTES`)
fileprivate let notes: [(UInt8, Int, UInt8?, Int)] = [
    (36, D.bd, nil, D.Slot.bd),
    (37, D.rs, 1, D.Slot.rs),
    (38, D.sd, nil, 0),
    (39, D.cp, 1, D.Slot.cp),
    (42, D.ch, nil, D.Slot.ch),
    (43, D.lt, 1, D.Slot.lt),
    (46, D.oh, nil, D.Slot.oh),
    (47, D.mt, 1, D.Slot.mt),
    (49, D.cy, nil, D.Slot.cy),
    (50, D.ht, 1, D.Slot.ht),
    (56, D.cb, nil, D.Slot.cb),
    (62, D.ht, 0, D.Slot.hc),
    (63, D.mt, 0, D.Slot.mc),
    (64, D.lt, 0, D.Slot.lc),
    (70, D.cp, 0, D.Slot.ma),
    (75, D.rs, 0, D.Slot.cl),
]

/// The live byte of the switch of column `c`'s shared slot. (`switch`)
fileprivate func switchByte(_ c: Int) -> Int {
    switch c {
    case D.lt: D.ltLevel + 2
    case D.mt: D.mtLevel + 2
    case D.ht: D.htLevel + 2
    case D.rs: D.rsSelect
    default: D.cpSelect
    }
}

/// Blocks of audio until `sound` stops sounding (at most `max`). (`sounding_blocks`)
fileprivate func soundingBlocks(_ d: Tr808Device, _ sound: UInt32, _ max: Int) -> Int {
    let ctx = ctx808()
    for k in 0..<max {
        if d.sounding.mask & (1 << sound) == 0 {
            return k
        }
        var bus = Block(repeating: 0.0, count: blockLen)
        d.process(&bus, ctx)
    }
    return max
}

@Suite struct Tr808NoteTests {
    /// (`each_gm_note_plays_as_a_step_of_its_instrument`)
    @Test func eachGmNotePlaysAsAStepOfItsInstrument() throws {
        for (note, col, sel, sample) in notes {
            for (velocity, ac): (UInt8, UInt8) in [(1, 0), (99, 0), (100, 1), (127, 1)] {
                // the step path: one step with the instrument (and AC), the switch as the note says
                let a = noteDevice(100)
                a.live[D.ctrlAccent] = 77
                if let s = sel {
                    a.live[switchByte(col)] = s
                }
                a.patterns[2 + col] = 1
                a.patterns[2 + D.ac] = ac
                try a.step(0, 0, 0)
                // note mode, the switch the other way round: the note names the sound
                let b = noteDevice(100)
                b.live[D.ctrlAccent] = 77
                if let s = sel {
                    b.live[switchByte(col)] = 1 - s
                }
                b.keyOn(note, velocity)
                #expect(b.accent == a.accent, "note \(note) velocity \(velocity)")
                #expect(voices(b) == voices(a), "note \(note) velocity \(velocity)")
                // the switch is not changed
                if let s = sel {
                    #expect(b.live[switchByte(col)] == 1 - s)
                }
                let bits = b.sounding
                if col != D.sd {
                    let played: Int16 =
                        switch col {
                        case D.bd: slotOf(b.filter[D.filterBdA].v.sample)
                        case D.cy: slotOf(b.filter[D.filterCY].v.sample)
                        case D.lt, D.mt, D.ht: slotOf(b.pitched[col - D.lt].v.sample)
                        case D.rs: slotOf(b.simple[D.simpleRS].v.sample)
                        case D.cp: slotOf(b.simple[D.simpleCP].v.sample)
                        case D.cb: slotOf(b.simple[D.simpleCB].v.sample)
                        case D.oh: slotOf(b.simple[D.simpleOH].v.sample)
                        default: slotOf(b.simple[D.simpleCH].v.sample)
                        }
                    #expect(played == Int16(sample), "note \(note)")
                }
                #expect(bits.mask.nonzeroBitCount == 1, "note \(note)")
                #expect(bits.ac == (ac != 0 ? bits.mask : 0), "note \(note)")
            }
        }
    }

    /// (`the_accent_band_gains`)
    @Test func theAccentBandGains() {
        // AC at velocity 100 and up: x(1 + knob/32); below it x1
        let d = noteDevice(100)
        for (knob, velocity, accent): (UInt8, UInt8, Float) in [
            (40, 99, 1.0), (40, 100, 2.25), (32, 127, 2.0), (0, 127, 1.0), (127, 127, 4.96875),
        ] {
            d.live[D.ctrlAccent] = knob
            d.keyOn(56, velocity)
            #expect(d.accent == accent)
            let l = Double(d.live[D.cbLevel])
            let g = Float((((k64 * l) * l) * Double(K808.levelScale)) * Double(accent))
            #expect(d.simple[D.simpleCB].v.g == Float(Double(g) / 32768.0))
        }
    }

    /// (`other_notes_do_nothing`)
    @Test func otherNotesDoNothing() {
        let d = noteDevice(100)
        let before = voices(d)
        for note in UInt8(0)...127 where D.gmNote(note) == nil {
            d.keyOn(note, 127)
            d.liveNoteOff(note)
        }
        #expect(voices(d) == before)
        #expect(d.sounding == Sounding())
    }

    /// (`the_bass_drum_alternates_and_the_closed_hihat_chokes`)
    @Test func theBassDrumAlternatesAndTheClosedHihatChokes() {
        let d = noteDevice(44_100)
        d.keyOn(36, 64)
        d.keyOn(36, 64)
        // the two voices, the first fading
        #expect(d.filter[D.filterBdA].v.active && d.filter[D.filterBdB].v.active)
        #expect(d.filter[D.filterBdA].v.m == K808.bdFade)
        // OH holds; CH clears its hold
        d.live[D.ohDecay] = 100
        d.keyOn(46, 64)
        #expect(d.simple[D.simpleOH].v.hold == 400)
        d.keyOn(42, 64)
        #expect(d.simple[D.simpleOH].v.hold == 0)
    }

    /// (`the_sounding_mask_follows_the_voices`)
    @Test func theSoundingMaskFollowsTheVoices() {
        typealias S = D.Sound
        // a short sample: sounding until its end (100 frames: two blocks)
        var d = noteDevice(100)
        d.keyOn(64, 127)
        var s = d.sounding
        #expect(s.mask == 1 << S.lc && s.ac == 1 << S.lc)
        #expect(soundingBlocks(d, S.lc, 10) == 2)
        // the AC flag stays with the sound's last hit; the tom of the same slot takes it
        d.keyOn(43, 50)
        s = d.sounding
        #expect(s.mask == 1 << S.lt && s.ac == 1 << S.lc)
        // a decaying voice: the OH (m 0.998 a pair after its hold) until -60 dB
        d = noteDevice(44_100)
        d.live[D.ohDecay] = 0
        d.keyOn(46, 64)
        let n = soundingBlocks(d, S.oh, 1000)
        #expect(n > 10 && n < 1000, "\(n)")
        // -60 dB is about where the voice's own end test (g < 3e-8 after the 2^-15) stops it
        #expect(d.simple[D.simpleOH].v.peak() < audible)
        #expect(d.simple[D.simpleOH].v.peak() > Double(drumSilent) * 32768.0 * 0.9)
        // either bass drum voice lights the BD
        d = noteDevice(44_100)
        d.keyOn(36, 127)
        d.keyOn(36, 64)
        d.filter[D.filterBdB].silence()
        s = d.sounding
        #expect(s.mask == 1 << S.bd && s.ac == 0)
        // a level of 0 does not sound
        d = noteDevice(44_100)
        d.live[D.cbLevel] = 0
        d.keyOn(56, 64)
        #expect(d.simple[D.simpleCB].v.active)
        #expect(d.sounding.mask == 0)
    }

    /// (`every_hit_is_counted_retriggers_too`)
    @Test func everyHitIsCountedRetriggersToo() {
        typealias S = D.Sound
        let d = noteDevice(100)
        #expect(d.sounding.hits == [UInt32](repeating: 0, count: 16))
        d.keyOn(64, 127)
        d.keyOn(64, 127)
        d.keyOn(36, 64)
        // the voice ends, the count stays: a reader that missed the mask still sees the hits
        #expect(soundingBlocks(d, S.lc, 10) == 2)
        let h = d.sounding.hits
        #expect(h[Int(S.lc)] == 2 && h[Int(S.bd)] == 1)
        #expect(h.reduce(0, +) == 3)
    }

    /// (`pattern_steps_set_the_mask_and_the_ac_flags_too`)
    @Test func patternStepsSetTheMaskAndTheAcFlagsToo() throws {
        typealias S = D.Sound
        let d = noteDevice(44_100)
        d.patterns[2 + D.ac] = 1
        d.patterns[2 + D.rs] = 1
        d.patterns[2 + D.bd] = 1
        try d.step(0, 0, 0)
        // RS_SELECT is 0 by default: the claves
        let s = d.sounding
        #expect(s.mask == (1 << S.bd | 1 << S.cl))
        #expect(s.ac == s.mask)
    }
}
