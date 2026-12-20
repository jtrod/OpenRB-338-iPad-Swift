// crates/orb-engine/src/tr909/tests.rs and tr909/note_tests.rs.
//
// `set_samples_silences_then_replaces_the_table` is ported without its `Retired` assertions
// (out of this port's scope): the old table and the voices' samples are not handed to a player's list
// here.

import Testing
@testable import RBEngine
import RBTestKit

fileprivate typealias D = Tr909Device

/// A sample set whose resource `id` holds `frames(id)` frames of the value `id - 1000` (the 909
/// kit's slot number), so every voice's sample can be told apart. (tests `set`: `id - 900`
/// frames; note_tests `set(frames)`)
fileprivate func slotSet(_ frames: (Int) -> Int) -> SampleSet {
    try! SampleSet(
        (0..<sampleCount).map { i in
            let id = Int(firstSampleID) + i
            return Sample(audio: [Int16](repeating: Int16(id - 1000), count: frames(id)))
        })
}

fileprivate func set() -> SampleSet {
    slotSet { $0 - 900 }
}

/// The slot a voice's sample came from. (`slot_of`)
fileprivate func slotOf(_ s: Sample?) -> Int16 {
    s!.audio.first!
}

/// A msg 73 payload (RBS order) with pattern 0 = `steps` (length 16, no shuffle). (`payload`)
fileprivate func payload(_ params: Tr909Params, _ steps: [[UInt8]]) -> [UInt8] {
    var b = params
    for p in 0..<D.patternCount {
        b += [0, 16]
        for s in 0..<16 {
            b += p == 0 && s < steps.count ? steps[s] : [UInt8](repeating: 0, count: 12)
        }
    }
    return b
}

/// The defaults in RBS order (all three permuted bytes are 100, so the order does not matter).
/// (`rbs_defaults`)
fileprivate func rbsDefaults() -> Tr909Params {
    D.defaultParams
}

/// (`device_with`)
fileprivate func device(_ process: ProcessState, _ params: Tr909Params, _ steps: [[UInt8]]) -> Tr909Device {
    let d = Tr909Device(set(), process)
    d.data(payload(params, steps), false)
    d.relocate(0, 0)
    d.start(0)
    return d
}

/// (`device`)
fileprivate func device(_ params: Tr909Params, _ steps: [[UInt8]]) -> Tr909Device {
    device(ProcessState(), params, steps)
}

/// A step with column `c` at value `v` for each `(c, v)`. (`row`)
fileprivate func row(_ cols: [(Int, UInt8)]) -> [UInt8] {
    var r = [UInt8](repeating: 0, count: 12)
    for (c, v) in cols {
        r[c] = v
    }
    return r
}

fileprivate let empty = [UInt8](repeating: 0, count: 12)

/// The tick-0 events of `d`'s slot 8, through `initTrack`.
fileprivate func initEvents(_ d: Tr909Device) -> [Event] {
    let tr = Solo(.tr909)
    var tm = TrackMut(track: tr.track, pool: tr.pool)
    d.initTrack(&tm)
    tr.track = tm.track
    tr.pool = tm.pool
    return Array(tr.events)
}

@Suite struct Tr909Tests {
    /// (`ctor_state`)
    @Test func ctorState() {
        let d = Tr909Device(set(), ProcessState())
        #expect(d.live == D.defaultParams && d.params == D.defaultParams)
        #expect(d.curPattern == 0 && d.enabled == 1 && !d.wrapped && d.lastPos == 0)
        #expect(!d.flamPending)
        let p = Array(d.pattern(31))
        #expect([p[0], p[1], p[2], p[193]] == [0, 16, 0, 0])
        // T909[64] = 256 (unit speed), DT[15] = 1
        #expect(d.tomStep[64] == 256)
        #expect(d.decay[15] == 1.0)
    }

    /// (`msg_73_permutes_bytes_20_to_22_and_set_param_follows`)
    @Test func msg73PermutesBytes20To22AndSetParamFollows() {
        var p = rbsDefaults()
        // RBS order: 20 rim shot, 21 clap, 22 hi-hat
        p[20] = 11
        p[21] = 22
        p[22] = 33
        p[D.flam] = 5
        let d = device(p, [])
        #expect([d.live[D.rsLevel], d.live[D.cpLevel], d.live[D.hhLevel]] == [11, 22, 33])
        #expect(Array(d.paramsRbsOrder()[20..<23]) == [11, 22, 33])
        // the controllers are in RBS order too, 29 included
        d.setParam(20, 1)
        d.setParam(21, 2)
        d.setParam(22, 3)
        d.setParam(29, 4)
        d.setParam(30, 9)
        #expect([d.live[D.rsLevel], d.live[D.cpLevel], d.live[D.hhLevel], d.live[D.flam]] == [1, 2, 3, 4])
        #expect(d.live[D.lastStep] == 0)
        // slot 8: the tick-0 events of controllers 0..29, in RBS order
        let ev = initEvents(d)
        #expect(ev.count == 30)
        let v = { (c: UInt8) in ev.first { $0.ctrl == c }!.value }
        #expect([v(20), v(21), v(22), v(29)] == [11, 22, 33, 5])
    }

    /// (`step_values_and_the_accent`)
    @Test func stepValuesAndTheAccent() throws {
        var p = rbsDefaults()
        p[D.ctrlAccent] = 127
        // value 1, 2 and 3 on three SIMPLE instruments; 4 never comes from a file; 5 plays nothing
        let d = device(p, [row([(D.ac, 2), (D.rs, 1), (D.cp, 2), (D.ch, 3), (D.oh, 5)])])
        try d.step(0, 0, 120_000)
        // f32(2 * 127 * 0.03125 + 1)
        #expect(d.accent == 8.9375)
        // the last instrument triggered (descending) is RS at value 1: f32(8.9375 * 0.8)
        #expect(d.gain == Float(7.15))
        let l = 100.0
        let g = { (c: Float, gain: Float) -> Float in
            let x = Float((((Double(K909.levelScale) * l) * l) * Double(c)) * Double(gain))
            return Float(Double(x) / 32768.0)
        }
        #expect(d.simple[D.simpleRS].v.g == g(K909.cRsOh, 7.15))
        // value 2: 8.9375 * 2
        #expect(d.simple[D.simpleCP].v.g == g(K909.cCp, 17.875))
        // value 3 plays at the value-1 gain
        #expect(d.simple[D.simpleCH].v.g == g(K909.cCh, 7.15))
        #expect(!d.simple[D.simpleOH].v.active)
        #expect(slotOf(d.simple[D.simpleRS].v.sample) == Int16(D.Slot.rs))
        #expect(slotOf(d.simple[D.simpleCP].v.sample) == Int16(D.Slot.cp))
    }

    /// (`descending_order_lets_the_closed_hihat_choke_the_open_one`)
    @Test func descendingOrderLetsTheClosedHihatChokeTheOpenOne() throws {
        var p = rbsDefaults()
        p[23] = 127  // closed hi-hat decay: DT[15] = 1, so its m = 1^8
        p[24] = 0  // open hi-hat decay: DT[0]
        var d = device(p, [row([(D.ch, 1), (D.oh, 1)])])
        try d.step(0, 0, 120_000)
        // OH (column 9) triggers first with m = DT[0]; CH (8) then sets it to 0.996f
        #expect(d.simple[D.simpleOH].v.active)
        #expect(d.simple[D.simpleOH].v.m.bitPattern == 0x3F7E_F9DB)
        #expect(d.simple[D.simpleCH].v.m == 1.0)
        // OH alone keeps DT[0]: 1 - 15 * 2.5e-5 accumulated in f64
        d = device(p, [row([(D.oh, 1)])])
        try d.step(0, 0, 120_000)
        #expect(d.simple[D.simpleOH].v.m == d.decay[0])
        #expect(abs(Double(d.decay[0]) - (1.0 - 15.0 * 2.5e-5)) < 1e-7)
    }

    /// (`closed_hihat_decay_is_dt_to_the_eighth`)
    @Test func closedHihatDecayIsDtToTheEighth() throws {
        var p = rbsDefaults()
        p[23] = 64  // DT[64 >> 3] = DT[8]
        let d = device(p, [row([(D.ch, 1)])])
        try d.step(0, 0, 120_000)
        let x = Double(d.decay[8])
        #expect(d.simple[D.simpleCH].v.m == Float((x * x) * (x * x) * ((x * x) * (x * x))))
        // DT[8] = 1 - 7 * 2.5e-5, so m is about 1 - 56 * 2.5e-5
        #expect(abs(Double(d.simple[D.simpleCH].v.m) - (1.0 - 56.0 * 2.5e-5)) < 1e-6)
    }

    /// (`flam_retriggers_values_above_2_once_past_the_flam_tick`)
    @Test func flamRetriggersValuesAbove2OncePastTheFlamTick() throws {
        var p = rbsDefaults()
        p[D.flam] = 64
        let ps = ProcessState()
        // SD flam, BD plain on step 0
        let d = device(ps, p, [row([(D.bd, 1), (D.sd, 3)])])
        try d.step(0, 0, 120_000)
        // 0 + (64 * 120000) / 700000 + 1 = 10 + 1
        #expect(d.flamTick == 11)
        #expect(d.flamPending)
        // accent 1: SD at 0.8, BD at 0.8
        #expect(d.gain == 0.8)
        var c = ps.drumCounters
        #expect(c.snare909 == 1 && c.bd909 == 1)
        // not past the flam tick yet
        for t: Int32 in [1, 11] {
            try d.step(t, t, 120_000)
            #expect(ps.drumCounters.snare909 == 1)
        }
        // tick 12 > 11: SD alone retriggers at 1.5
        try d.step(12, 12, 120_000)
        #expect(!d.flamPending)
        #expect(d.gain == 1.5)
        c = ps.drumCounters
        #expect(c.snare909 == 2 && c.bd909 == 1)
        // once only
        try d.step(13, 13, 120_000)
        #expect(ps.drumCounters.snare909 == 2)
        // the next step arms it again
        try d.step(48, 48, 120_000)
        #expect(d.flamPending)
        #expect(d.flamTick == 59)
    }

    /// (`flam_interval_0_retriggers_two_ticks_later`)
    @Test func flamInterval0RetriggersTwoTicksLater() throws {
        var p = rbsDefaults()
        p[D.flam] = 0
        let ps = ProcessState()
        // step 2 (tick 96)
        let d = device(ps, p, [empty, empty, row([(D.sd, 3)])])
        try d.step(96, 96, 140_000)
        #expect(d.flamTick == 97)
        try d.step(97, 97, 140_000)
        #expect(ps.drumCounters.snare909 == 1)
        try d.step(98, 98, 140_000)
        #expect(ps.drumCounters.snare909 == 2)
    }

    /// (`bass_drum_alternates_its_voices_and_picks_the_sample_by_tune`)
    @Test func bassDrumAlternatesItsVoicesAndPicksTheSampleByTune() throws {
        var p = rbsDefaults()
        p[D.bdTune] = 127
        p[D.bdAttack] = 0
        let ps = ProcessState()
        let d = device(ps, p, [row([(D.bd, 1)]), row([(D.bd, 1)])])
        try d.step(0, 0, 120_000)
        // flag 0: voice A plays, B fades with 0.99, the flag becomes 1
        #expect(d.filter[D.filterBdA].v.active && !d.filter[D.filterBdB].v.active)
        #expect(d.filter[D.filterBdB].v.m.bitPattern == 0x3F7D_70A4)
        #expect(ps.drumCounters.bd909 == 1)
        // tune 127 >> 5 = 3: bd4; attack 0: c = C8[0] = 0.92
        #expect(slotOf(d.filter[D.filterBdA].v.sample) == 28)
        #expect(d.filter[D.filterBdA].c == 0.92)
        try d.step(48, 48, 120_000)
        #expect(d.filter[D.filterBdB].v.active)
        #expect(d.filter[D.filterBdA].v.m.bitPattern == 0x3F7D_70A4)
        #expect(ps.drumCounters.bd909 == 0)
    }

    /// (`snare_follows_seq909_from_the_global_counter`)
    @Test func snareFollowsSeq909FromTheGlobalCounter() throws {
        var p = rbsDefaults()
        p[D.sdTune] = 64  // (64*5) >> 7 = 2: SD909[2] = 6, slot 31 (sd3)
        p[D.sdTone] = 10
        p[D.sdSnappy] = 100
        let ps = ProcessState()
        ps.setDrumCounters(DrumCounters(snare909: 31))
        let d = device(ps, p, [row([(D.sd, 1)]), row([(D.sd, 1)])])
        try d.step(0, 0, 120_000)
        // 31 + 1 wraps to 0: SEQ909[0] = 0, SDN[0] = 9, slot 34 (sdn1)
        #expect(ps.drumCounters.snare909 == 0)
        #expect(slotOf(d.dual.v.sample) == 31)
        #expect(slotOf(d.dual.b) == 34)
        // hold tone + 30, m 0.998, g2 = f32(100 * 0.01f) = 1
        #expect(d.dual.v.hold == 40)
        #expect(d.dual.v.m.bitPattern == 0x3F7F_7CEE)
        #expect(d.dual.g2 == 1.0)
        try d.step(48, 48, 120_000)
        // SEQ909[1] = 1: SDN[1] = 10, slot 35 (sdn2)
        #expect(slotOf(d.dual.b) == 35)
    }

    /// (`toms_and_cymbals_use_their_kv_and_t909`)
    @Test func tomsAndCymbalsUseTheirKvAndT909() throws {
        var p = rbsDefaults()
        p[D.ltLevel] = 64
        p[D.ltLevel + 1] = 64  // tune 64: step 256
        p[D.ltLevel + 2] = 127  // DT[15] = 1
        p[D.ccLevel] = 64
        let d = device(p, [row([(D.lt, 2), (D.cc, 2)])])
        try d.step(0, 0, 120_000)
        // gain 2.0: ((64 * (64 * 6.2e-5f)) * kv) * 2
        let g = { (kv: Float) -> Float in
            let x = Float(((64.0 * (64.0 * Double(K909.levelScale))) * Double(kv)) * 2.0)
            return Float(Double(x) / 32768.0)
        }
        #expect(d.pitched[0].v.g == g(K909.kvLT))
        #expect(d.pitched[3].v.g == g(K909.kvCY))
        #expect(d.pitched[0].step == 256 && d.pitched[0].v.m == 1.0)
        #expect(slotOf(d.pitched[0].v.sample) == Int16(D.Slot.lt))
        #expect(slotOf(d.pitched[3].v.sample) == Int16(D.Slot.cc))
    }

    /// The ctor's tick-0 events are the defaults of `sub_100195A0` as read in the disassembly, in
    /// RBS order (Docs/song_load.md section 4.9, task-034), controllers 0..29.
    /// (`init_track_holds_the_ctor_defaults`)
    @Test func initTrackHoldsTheCtorDefaults() {
        let d = Tr909Device(set(), ProcessState())
        let ev = initEvents(d)
        #expect(ev.allSatisfy { $0.tick == 0 })
        var vals = [UInt8](repeating: 0xFF, count: 30)
        for e in ev {
            vals[Int(e.ctrl)] = e.value
        }
        #expect(
            vals == [
                1, 0, 32, 100, 64, 64, 127, 100, 64, 64, 64, 100, 64, 127, 100, 64, 127, 100, 64, 127,
                100, 100, 100, 32, 127, 100, 64, 100, 64, 64,
            ])
    }

    /// Song msg 19 on the 909 (`sub_1002B8C0`): slot 6, then the table; the next trigger takes its
    /// sample from the new table. (`set_samples_silences_then_replaces_the_table`)
    @Test func setSamplesSilencesThenReplacesTheTable() throws {
        var p = rbsDefaults()
        p[D.rsLevel] = 100
        p[D.cpLevel] = 100
        let d = device(p, [row([(D.rs, 1), (D.cp, 1)]), row([(D.rs, 1)])])
        try d.step(0, 0, 0)
        #expect(d.simple.filter { $0.v.active }.count == 2)
        // resource 1000 + n holds -(n + 1): minus the 909 slot number, minus 1
        let new = try SampleSet(
            (0..<sampleCount).map { i in Sample(audio: [Int16](repeating: -Int16(i) - 1, count: 300)) })
        let old = d.samples
        var r = Retired()
        d.setSamples(new, &r)
        #expect(!d.simple.contains { $0.v.active })
        #expect(d.samples == new)
        #expect(r.sets == [old])
        #expect(r.samples.count == 2)
        try d.step(48, 48, 0)
        let rs = d.simple.first { $0.v.active }!
        #expect(slotOf(rs.v.sample) == -Int16(D.Slot.rs) - 1)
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
    /// off; after pattern 31 the live block (`+0x1891`), then 0.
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

    /// Not in the Rust tests (the 808's `disabled_or_pattern_change_at_the_bar_line` on the 909,
    /// whose corpus songs change no pattern): the enable flag and a pattern change are latched
    /// only at the bar line.
    @Test func disabledOrPatternChangeAtTheBarLine() throws {
        let d = device(D.defaultParams, [row([(D.rs, 1)])])
        d.live[D.ctrlEnabled] = 0
        // tick 0 is a bar line: the enable 0 is latched
        try d.step(0, 0, 120_000)
        #expect(d.enabled == 0)
        #expect(!d.simple[D.simpleRS].v.active)
        d.live[D.ctrlEnabled] = 1
        d.live[D.ctrlPattern] = 1
        // step 15, then the wrap to step 0 at the next bar line
        try d.step(720, 720, 120_000)
        #expect(d.curPattern == 0 && d.enabled == 0)
        try d.step(768, 768, 120_000)
        #expect(!d.wrapped)
        #expect(d.curPattern == 1 && d.patStart == 768 && d.enabled == 1)
        // pattern 1 is empty
        #expect(!d.simple[D.simpleRS].v.active)
    }

    /// Not in the Rust tests: the pattern gate (task-218) on the 909. Opened mid-step, it plays
    /// the gate's pattern at once, its flam armed anew; opened just before a step boundary, it
    /// waits for that step and leaves no flam of the step it skipped.
    @Test func theGateStartsItsPatternAndItsFlam() throws {
        // mid-step: the gate's pattern 1 plays its step 0 at tick 10
        var d = device(D.defaultParams, [])
        d.patterns[D.patternLen + 2 + D.rs] = 3
        d.setGate(
            Gate(on: true, open: true, pattern: 1),
            GateClock(now: 10, shuffled: 10, tempo: 120_000, playing: true, lead: 0))
        #expect(d.curPattern == 1)
        #expect(d.simple[D.simpleRS].v.active)
        // 10 + (64 * 120000) / 700000 + 1
        #expect(d.flamPending && d.flamTick == 21)
        // 2 ticks before step 1: it waits, the step's flam disarmed
        d = device(D.defaultParams, [row([(D.rs, 3)])])
        try d.step(0, 0, 120_000)
        #expect(d.flamPending)
        d.simple[D.simpleRS].silence()
        d.setGate(
            Gate(on: true, open: true, pattern: 0),
            GateClock(now: 46, shuffled: 46, tempo: 120_000, playing: true, lead: 5))
        #expect(!d.flamPending && !d.wrapped)
        #expect(d.live[D.lastStep] == 0 && d.lastPos == 46)
        #expect(!d.simple[D.simpleRS].v.active)
        // a closed gate does not step
        d.setGate(
            Gate(on: true, open: false, pattern: 0),
            GateClock(now: 48, shuffled: 48, tempo: 120_000, playing: true, lead: 0))
        try d.step(48, 48, 120_000)
        #expect(d.live[D.lastStep] == 0)
    }
}

// tr909/note_tests.rs: note mode (task-200): General MIDI drum notes trigger the instruments as a
// step would, at the velocity band's step value and AC, and the sounding mask.

/// (note_tests `device`)
fileprivate func noteDevice(_ frames: Int) -> Tr909Device {
    let d = Tr909Device(slotSet { _ in frames }, ProcessState())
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
fileprivate func voices(_ d: Tr909Device) -> [VoiceState] {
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

/// The notes of Docs/midi.md section 5.4 and their columns. (`NOTES`)
fileprivate let notes: [(UInt8, Int)] = [
    (36, D.bd), (37, D.rs), (38, D.sd), (39, D.cp), (42, D.ch), (43, D.lt), (46, D.oh), (47, D.mt),
    (49, D.cc), (50, D.ht), (51, D.rc),
]

/// The edges of the eight velocity bands (Docs/midi.md 5.5): velocity, step value, AC byte.
/// (`BANDS`)
fileprivate let bands: [(UInt8, UInt8, UInt8)] = [
    (1, 3, 0), (7, 3, 0), (8, 1, 0), (47, 1, 0), (48, 4, 0), (55, 4, 0), (56, 2, 0), (95, 2, 0),
    (96, 3, 2), (99, 3, 2), (100, 1, 2), (111, 1, 2), (112, 4, 2), (115, 4, 2), (116, 2, 2),
    (127, 2, 2),
]

/// A context at `tick`, 120 BPM.
fileprivate func ctx909(_ tick: Int32) -> BlockContext {
    BlockContext(tables: sharedTables, meterIndex: 0, tempo: 120_000, tick: tick, stackWord: nil)
}

/// A block of `d` at `tick` (120 BPM). (`block`)
fileprivate func block(_ d: Tr909Device, _ tick: Int32) -> Block {
    var bus = Block(repeating: 0.0, count: blockLen)
    d.process(&bus, ctx909(tick))
    return bus
}

/// Blocks of audio until `sound` stops sounding (at most `max`). (`sounding_blocks`)
fileprivate func soundingBlocks(_ d: Tr909Device, _ sound: UInt32, _ max: Int) -> Int {
    let ctx = ctx909(0)
    for k in 0..<max {
        if d.sounding.mask & (1 << sound) == 0 {
            return k
        }
        var bus = Block(repeating: 0.0, count: blockLen)
        d.process(&bus, ctx)
    }
    return max
}

@Suite struct Tr909NoteTests {
    /// (`the_bands_cover_every_velocity_in_order`)
    @Test func theBandsCoverEveryVelocityInOrder() {
        var last = D.velocityBand(1)
        var changes = 0
        for v in UInt8(2)...127 {
            let b = D.velocityBand(v)
            if b != last {
                changes += 1
                #expect(bands.contains { $0.0 == v && ($0.1, $0.2) == b }, "\(v)")
            }
            last = b
        }
        #expect(changes == 7)
    }

    /// task-245: a flam band's note retriggers its instrument as the step's flam pass does, at the
    /// same block: a step with flam values played by the step function against its notes (in the
    /// step's descending column order, as the step triggers them) played in note mode, a tick a
    /// block, the samples bit for bit. (`a_flam_note_plays_as_a_flam_step`)
    @Test(arguments: [UInt8(0), 54, 127])
    func aFlamNotePlaysAsAFlamStep(flam: UInt8) throws {
        let cases: [[(Int, UInt8)]] = [
            [(D.cp, 3)],
            [(D.cp, 4), (D.bd, 1)],
            [(D.oh, 3), (D.ch, 4), (D.sd, 3)],
            [(D.rc, 4), (D.lt, 3), (D.bd, 3)],
        ]
        for ac: UInt8 in [0, 2] {
            for c in cases {
                let a = noteDevice(44_100)
                let b = noteDevice(44_100)
                for d in [a, b] {
                    d.live[D.flam] = flam
                    d.live[D.ctrlAccent] = 45
                }
                a.patterns[2 + D.ac] = ac
                for (col, v) in c {
                    a.patterns[2 + col] = v
                }
                // the band's velocity of the step value and AC
                let vel = { (v: UInt8) in bands.first { ($0.1, $0.2) == (v, ac) }!.0 }
                for (col, v) in c.sorted(by: { $0.0 > $1.0 }) {
                    let note = notes.first { $0.1 == col }!.0
                    b.keyOn(note, vel(v))
                }
                let what = "flam \(flam) AC \(ac) \(c)"
                var fired = false
                for t in Int32(0)..<47 {
                    try a.step(t, t, 120_000)
                    let x = block(a, t)
                    let y = block(b, t)
                    #expect(x.map(\.bitPattern) == y.map(\.bitPattern), "\(what) tick \(t)")
                    #expect(voices(b) == voices(a), "\(what) tick \(t)")
                    #expect(b.sounding == a.sounding, "\(what) tick \(t)")
                    fired = fired || (b.noteFlam.allSatisfy { $0 == nil } && !a.flamPending)
                }
                #expect(fired, "\(what): the flam fired")
            }
        }
    }

    /// (`a_plain_note_or_slot_6_forgets_a_flam`)
    @Test func aPlainNoteOrSlot6ForgetsAFlam() {
        let d = noteDevice(44_100)
        d.keyOn(39, 98)
        #expect(d.noteFlam[D.cp] != nil)
        d.keyOn(39, 104)
        #expect(d.noteFlam[D.cp] == nil)
        d.keyOn(39, 98)
        d.silence()
        #expect(d.noteFlam.allSatisfy { $0 == nil })
        d.keyOn(39, 98)
        d.start(0)
        #expect(d.noteFlam.allSatisfy { $0 == nil })
    }

    /// Velocity 0 is the note-off: no hit, no flam, and a pending flam stays.
    /// (`velocity_0_neither_plays_nor_arms_a_flam`)
    @Test func velocity0NeitherPlaysNorArmsAFlam() {
        let d = noteDevice(44_100)
        let before = voices(d)
        for (note, _) in notes {
            d.keyOn(note, 0)
        }
        #expect(voices(d) == before)
        #expect(d.noteFlam.allSatisfy { $0 == nil })
        #expect(d.sounding == Sounding())
        d.keyOn(39, 98)
        d.keyOn(39, 0)
        #expect(d.noteFlam[D.cp] == NoteFlam(ac: 2, tick: nil))
        #expect(d.sounding.hits[Int(D.Sound.cp)] == 1)
    }

    /// (`each_gm_note_plays_as_a_step_of_its_band`)
    @Test func eachGmNotePlaysAsAStepOfItsBand() throws {
        for (note, col) in notes {
            for (velocity, value, ac) in bands {
                #expect(D.velocityBand(velocity) == (value, ac))
                let a = noteDevice(100)
                a.live[D.ctrlAccent] = 45
                a.patterns[2 + col] = value
                a.patterns[2 + D.ac] = ac
                try a.step(0, 0, 120_000)
                let b = noteDevice(100)
                b.live[D.ctrlAccent] = 45
                b.keyOn(note, velocity)
                let what = "note \(note) velocity \(velocity)"
                #expect(b.accent == a.accent && b.gain == a.gain, "\(what)")
                #expect(voices(b) == voices(a), "\(what)")
                // a note leaves the step's flam alone and arms its own in a flam band
                #expect(!b.flamPending)
                let want = value > 2 ? NoteFlam(ac: ac, tick: nil) : nil
                #expect(b.noteFlam[col] == want, "\(what)")
                let s = b.sounding
                #expect(s.mask == 1 << UInt32(col - 1), "\(what)")
                #expect(s.ac == (ac != 0 ? s.mask : 0), "\(what)")
            }
        }
    }

    /// (`the_band_gains_at_the_default_accent`)
    @Test func theBandGainsAtTheDefaultAccent() {
        // knob 32, AC = 2: accent 3.0; gains 0.8, 2.0, 2.4, 6.0 (Docs/midi.md 5.5)
        let d = noteDevice(100)
        #expect(d.live[D.ctrlAccent] == 32)
        for (velocity, gain): (UInt8, Float) in [(30, 0.8), (60, 2.0), (100, 2.4), (120, 6.0)] {
            d.keyOn(36, velocity)
            #expect(d.gain == gain, "velocity \(velocity)")
        }
        // at knob 24 low + AC equals high: f32(2.5 * 0.8) = 2.0
        d.live[D.ctrlAccent] = 24
        d.keyOn(36, 100)
        #expect(d.gain == 2.0)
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

    /// (`the_closed_hihat_darkens_the_open_one`)
    @Test func theClosedHihatDarkensTheOpenOne() {
        // OH decay 127: multiplier DT[15] = 1, so it sounds until its sample ends
        var d = noteDevice(44_100)
        d.keyOn(46, 64)
        #expect(soundingBlocks(d, D.Sound.oh, 100) == 100)
        // CH chokes it (m 0.996 a pair): below -60 dB long before the sample ends
        d = noteDevice(44_100)
        d.keyOn(46, 64)
        d.keyOn(42, 64)
        let s = d.sounding
        #expect(s.mask == (1 << D.Sound.oh | 1 << D.Sound.ch))
        let n = soundingBlocks(d, D.Sound.oh, 1000)
        #expect(n > 10 && n < 100, "\(n)")
    }

    /// (`every_hit_is_counted_retriggers_too`)
    @Test func everyHitIsCountedRetriggersToo() {
        let d = noteDevice(44_100)
        d.keyOn(46, 64)
        d.keyOn(46, 64)
        d.keyOn(42, 64)
        let h = d.sounding.hits
        #expect(h[Int(D.Sound.oh)] == 2 && h[Int(D.Sound.ch)] == 1)
        #expect(h.reduce(0, +) == 3)
    }

    /// (`either_bass_drum_voice_lights_the_bd`)
    @Test func eitherBassDrumVoiceLightsTheBd() {
        let d = noteDevice(44_100)
        d.keyOn(36, 127)
        d.keyOn(36, 30)
        let s = d.sounding
        #expect(s.mask == 1 << D.Sound.bd && s.ac == 0)
        d.filter[D.filterBdB].silence()
        #expect(d.sounding.mask == 1 << D.Sound.bd)
        d.filter[D.filterBdA].silence()
        #expect(d.sounding.mask == 0)
    }
}
