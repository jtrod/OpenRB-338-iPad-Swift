// the engine's song model (the tests of
// crates/orb-engine/src/song.rs) and the RBS conversion (the RBS cases of load/tests.rs, on
// edited copies of a shipped song; `batch_payload` and `message_stream` test the message
// stream, which is not ported).

import Foundation
import Testing
@testable import RBEngine
import RBTestKit
import RBSong

@Suite struct SongModelTests {
    @Test func globalsPayloadRoundTrip() {
        let g = Globals(
            songMode: 1, play: 0, byte2: 2, loopOn: 1, tempo: 123_456, locate: 0x0102_0304,
            loopStart: 768, loopEnd: 0xFFFF_FFF0, shuffle: 77, vintage: 3, byte22: 1)
        #expect(Globals.fromPayload(g.payload()) == g)
    }

    @Test func units() {
        #expect(ticksPerBar == 768)
        #expect(maxTick == 768_000)
        #expect(32 * ticksPerPos == ticksPerBar)
    }

    @Test func payloadLengths() {
        #expect(Tb303.payloadLen == 3148)
        #expect(tr808PayloadLen == 6240)
        #expect(tr909PayloadLen == 6241)
        #expect(Device.all.map(\.dataLen) == [29, 3148, 3148, 6240, 6241, 6, 4, 8, 5])
        #expect(Device.all.map(\.dataSub) == [143, 39, 39, 56, 73, 86, 94, 116, 104])
        for d in Device.all {
            #expect(Device.fromId(d.id) == d)
        }
        #expect(Device.fromId(9) == nil)
    }

    @Test func mixerPayloadLayout() {
        var m = Mixer(master: 100, compId: 3, pcfId: 4, channels: [MixerChannel](repeating: MixerChannel(), count: 4))
        for c in 0..<4 {
            let c8 = UInt8(c)
            m.channels[c] = MixerChannel(enabled: 1, level: 10 + c8, pan: 20 + c8, delaySend: 30 + c8, dist: c8 & 1)
        }
        let p = m.payload()
        #expect(Array(p[..<5]) == [100, 3, 4, 0, 0])
        #expect(Array(p[5..<11]) == [1, 10, 20, 30, 0, 0])
        #expect(Array(p[23..<29]) == [1, 13, 23, 33, 1, 0])
        #expect(Mixer.channelCtrl(0, 0) == 6)
        #expect(Mixer.channelCtrl(3, 2) == 0x1A)
        #expect(Mixer.channelCtrl(3, 3) == 0x1B)
    }

    @Test func globalsPayloadLayout() {
        let g = Globals(
            songMode: 1, play: 0, byte2: 0, loopOn: 1, tempo: 0x0001_D4C0, locate: 0,
            loopStart: 768, loopEnd: 0x0102_0304, shuffle: 50, vintage: 1, byte22: 1)
        #expect(g.payload() == [1, 0, 0, 1, 0, 1, 0xD4, 0xC0, 0, 0, 0, 0, 0, 0, 3, 0, 1, 2, 3, 4, 50, 1, 1])
        #expect(g.isVintage)
    }
}

/// The silent default song (file version 4.1.0) at version `minor`.`revision`.
/// (load/tests.rs `song`)
func silentSong(_ minor: UInt8, _ revision: UInt8) -> RBSong.Song {
    let url = engineRepoRoot.appendingPathComponent("Corpus/songs/shipped/Silent Default Song.rbs")
    var s = try! RBSong.Song.parse([UInt8](try! Data(contentsOf: url)))
    precondition((s.head.major, s.head.minor, s.head.revision) == (4, 1, 0))
    s.head.minor = minor
    s.head.revision = revision
    return s
}

func ev(_ pos: UInt32, _ ctrl: UInt8, _ value: UInt8) -> RBSong.Event {
    RBSong.Event(pos: pos, ctrl: ctrl, value: value)
}

func te(_ tick: UInt32, _ ctrl: UInt8, _ value: UInt8) -> TrackEvent {
    TrackEvent(tick: tick, ctrl: ctrl, value: value)
}

/// All accepted events of one track. (load/tests.rs `events`)
func events(_ track: UInt8, _ evs: [RBSong.Event], _ reader: TrackReader) -> [TrackEvent] {
    trackBatches(track, evs, reader).flatMap(\.events)
}

func conv(_ s: RBSong.Song) -> RBEngine.Song {
    try! convert(s)
}

func setChannels(_ s: inout RBSong.Song) {
    s.mixer.master = 90
    s.mixer.compId = 1
    s.mixer.pcfId = 3
    for c in 0..<4 {
        let c8 = UInt8(c)
        s.mixer.channels[c] = RBSong.MixChannel(
            enabled: c8 & 1, level: 10 + c8, pan: 20 + c8, delaySend: 30 + c8, dist: c == 2 ? 1 : 0)
    }
}

/// Writes `s`, patches the MIXR body bytes, and parses it back. (load/tests.rs `patch_mixr`)
func patchMixr(_ s: RBSong.Song, _ patches: [(Int, UInt8)]) -> RBSong.Song {
    var b = try! s.write()
    let tag = Array("MIXR".utf8)
    let at = (0...(b.count - 4)).first { Array(b[$0..<($0 + 4)]) == tag }! + 8
    for (i, v) in patches {
        b[at + i] = v
    }
    return try! RBSong.Song.parse(b)
}

/// The PCF and comp flag bytes (5, 6) of the four 7-byte channels of a 4.0 MIXR, all 0.
let noFlags: [(Int, UInt8)] = [
    (16 + 5, 0), (16 + 6, 0), (28 + 5, 0), (28 + 6, 0), (40 + 5, 0), (40 + 6, 0), (52 + 5, 0), (52 + 6, 0),
]

@Suite struct LoadTests {
    @Test func globalsFromGlob() {
        var s = silentSong(2, 0)
        s.glob.songMode = 1
        s.glob.loopOn = 1
        s.glob.tempo = 133_250
        s.glob.loopStart = 2 * 768
        s.glob.loopEnd = 10 * 768
        s.glob.shuffle = 77
        s.glob.vintage = 1
        #expect(
            conv(s).globals
                == Globals(
                    songMode: 1, play: 0, byte2: 0, loopOn: 1, tempo: 133_250, locate: 0,
                    loopStart: 1536, loopEnd: 7680, shuffle: 77, vintage: 1, byte22: 1))
        // The vintage byte is GLOB[482] from 4.2.0 on (any revision), 0 before.
        s.head.revision = 3
        #expect(conv(s).globals.vintage == 1)
        s.glob.vintage = 7
        #expect(conv(s).globals.vintage == 7)
        for minor: UInt8 in [0, 1] {
            s.head.minor = minor
            s.head.revision = 0
            #expect(conv(s).globals.vintage == 0)
        }
    }

    @Test func versionMajorMustBe4() {
        var s = silentSong(2, 0)
        s.head.major = 3
        #expect(throws: LoadError.version(major: 3, minor: 2, revision: 0)) { try convert(s) }
    }

    @Test func mixer4_2AsStored() {
        var s = silentSong(2, 0)
        setChannels(&s)
        let m = conv(s).mixer
        #expect((m.master, m.compId, m.pcfId) == (90, 1, 3))
        #expect(m.channels.map(\.enabled) == [0, 1, 0, 1])
        #expect(m.channels[2] == MixerChannel(enabled: 0, level: 12, pan: 22, delaySend: 32, dist: 1))
    }

    @Test func mixer4_1EnablesForced() {
        var s = silentSong(1, 0)
        setChannels(&s)
        var m = conv(s).mixer
        #expect(m.channels.allSatisfy { $0.enabled == 1 })
        #expect(m.channels[3].level == 13)
        // Only exactly 4.1.0 (sub_47DA82 is an equality).
        s.head.revision = 1
        m = conv(s).mixer
        #expect(m.channels.map(\.enabled) == [0, 1, 0, 1])
    }

    @Test func mixer4_0Converter() {
        var s = silentSong(0, 0)
        setChannels(&s)
        s.mixer.compId = 0
        // Channel bytes 5 (PCF flag) and 6 (comp flag) of the 7-byte channels at 16 + 12c.
        var flags = noFlags
        flags[0].1 = 1  // channel 0 PCF
        flags[4].1 = 1  // channel 2 PCF
        flags[3].1 = 1  // channel 1 comp
        var m = conv(patchMixr(s, flags)).mixer
        #expect(m.master == 90)
        // The last channel with a PCF flag wins (channel 2, id 3); channel 1's comp flag gives id 3.
        #expect((m.compId, m.pcfId) == (3, 3))
        #expect(m.channels.allSatisfy { $0.enabled == 1 })
        #expect(m.channels[1] == MixerChannel(enabled: 1, level: 11, pan: 21, delaySend: 31, dist: 0))
        // No flags: comp id = (MIXR[1] != 0), PCF id 0.
        s = silentSong(0, 0)
        setChannels(&s)
        s.mixer.compId = 9
        s = patchMixr(s, noFlags)
        m = conv(s).mixer
        #expect((m.compId, m.pcfId) == (1, 0))
        s.mixer.compId = 0
        #expect(conv(s).mixer.compId == 0)
        // 4.0.1 is not "4.0": the 5-byte path, enables as stored.
        s.head.revision = 1
        m = conv(s).mixer
        #expect((m.compId, m.pcfId, m.channels[0].enabled) == (0, 3, 0))
    }

    @Test func effectBlocks() {
        var s = silentSong(2, 0)
        s.delay.values = [1, 3, 0, 80, 64]
        s.pcf.values = [1, 70, 64, 40, 24, 90, 1]
        s.dist.values = [1, 70, 5]
        s.comp.values = [1, 70, 64]
        let x = conv(s)
        #expect(x.delay.payload() == [1, 3, 0, 80, 64, 0])
        #expect(x.pcf.payload() == [1, 70, 64, 40, 24, 90, 1, 0])
        #expect(x.dist.payload() == [1, 70, 5, 0])
        #expect(x.comp.payload() == [1, 70, 64, 127, 0])
        s.comp.values.removeLast()
        #expect(throws: LoadError.model("COMP: 4 parameter bytes")) { try convert(s) }
    }

    @Test func tb303Block() {
        var s = silentSong(2, 0)
        s.tb303[1].params = [1, 5, 64, 70, 80, 90, 100, 110, 1]
        s.tb303[1].patterns[31].shuffle = 1
        s.tb303[1].patterns[31].length = 13
        s.tb303[1].patterns[31].steps[15] = RBSong.Step303(
            note: 12, slide: 1, accent: 0, up: 1, down: 0, rest: 1, flagsHi: 7)
        let b = conv(s).tb303[1].payload()
        #expect(b.count == 3148)
        #expect(Array(b[..<12]) == [1, 5, 64, 70, 80, 90, 100, 110, 1, 0, 0, 0])
        let o = 12 + 98 * 31
        #expect(Array(b[o..<(o + 2)]) == [1, 13])
        #expect(Array(b[(o + 2 + 6 * 15)..<(o + 98)]) == [12, 1, 0, 1, 0, 1])
    }

    @Test func tr808Block() {
        var s = silentSong(1, 0)
        s.tr808.params[10] = 100
        s.tr808.params[13] = 127
        s.tr808.params[16] = 1
        s.tr808.params[28] = 99
        s.tr808.patterns[2].steps[3] = [2, 1, 0, 255, 0, 0, 0, 0, 0, 0, 0, 1]
        s.tr808.patterns[2].length = 9
        let b = conv(s).tr808.payload()
        #expect(b.count == 6240)
        #expect((b[10], b[13], b[16]) == (82, 95, 32))
        #expect(Array(b[28..<32]) == [99, 0, 0, 0])
        let o = 32 + 194 * 2
        #expect(b[o + 1] == 9)
        #expect(Array(b[(o + 2 + 12 * 3)..<(o + 2 + 12 * 4)]) == [1, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1])
        // 4.2: the tunings are as stored.
        s.head.minor = 2
        let t = conv(s).tr808
        #expect((t.params[10], t.params[13], t.params[16]) == (100, 127, 1))
    }

    @Test func tr909Block() {
        var s = silentSong(2, 0)
        s.tr909.params[13] = 33
        s.tr909.params[16] = 99
        s.tr909.params[20] = 1
        s.tr909.params[21] = 2
        s.tr909.params[22] = 3
        s.tr909.params[29] = 44
        s.tr909.patterns[31].steps[15] = [2, 3, 1, 0, 0, 0, 0, 0, 0, 0, 0, 3]
        let b = conv(s).tr909.payload()
        #expect(b.count == 6241)
        // MidTomDecay (16) is LowTomDecay (13); 20..22 keep the RBS order.
        #expect((b[13], b[16]) == (33, 33))
        #expect(Array(b[20..<23]) == [1, 2, 3])
        #expect(Array(b[29..<33]) == [44, 0, 0, 0])
        let o = 33 + 194 * 31 + 2 + 12 * 15
        #expect(Array(b[o..<(o + 12)]) == [2, 3, 1, 0, 0, 0, 0, 0, 0, 0, 0, 3])
    }

    @Test func ranges() {
        // Docs/song_load.md section 5.
        var mixer: [(UInt8, (UInt8, UInt8))] = [(1, (0, 5)), (2, (0, 4))]
        for c in UInt8(0)..<4 {
            let b = 6 + 6 * c
            mixer += [(b, (0, 127)), (b + 1, (0, 127)), (b + 2, (0, 127)), (b + 3, (0, 1))]
        }
        var t303: [(UInt8, (UInt8, UInt8))] = [(0, (0, 1)), (1, (0, 31)), (8, (0, 1))]
        t303 += (UInt8(2)...7).map { ($0, (0, 127)) }
        func drums(_ last: UInt8) -> [(UInt8, (UInt8, UInt8))] {
            [(0, (0, 1)), (1, (0, 31))] + (UInt8(2)...last).map { ($0, (0, 127)) }
        }
        let table: [[(UInt8, (UInt8, UInt8))]] = [
            mixer, t303, t303, drums(28), drums(29),
            [(0, (0, 1)), (1, (1, 32)), (2, (0, 1)), (3, (0, 127)), (4, (0, 127))],
            [(0, (0, 1)), (1, (0, 127)), (2, (0, 127))],
            [(0, (0, 1)), (1, (0, 127)), (2, (0, 127)), (3, (0, 127)), (4, (0, 127)), (5, (0, 127)), (6, (0, 1))],
            [(0, (0, 1)), (1, (0, 127)), (2, (0, 127))],
        ]
        for (t, want) in table.enumerated() {
            for ctrl in UInt8(0)...255 {
                let w = want.first { $0.0 == ctrl }?.1
                let got = controlRange(UInt8(t), ctrl)
                #expect(got?.0 == w?.0 && got?.1 == w?.1, "track \(t) ctrl \(ctrl)")
            }
        }
        for ctrl in UInt8(0)...255 {
            #expect(controlRange(9, ctrl) == nil)
        }
    }

    @Test func ticksArePosTimes24() {
        let e = events(5, [ev(0, 0, 1), ev(8, 1, 3), ev(32, 3, 80), ev(31999, 4, 64)], .plain)
        #expect(e == [te(0, 0, 1), te(192, 1, 3), te(768, 3, 80), te(767_976, 4, 64)])
    }

    @Test func invalidTickDroppedWithoutAdvancing() {
        // pos 32005 is at tick 768120 >= 768000: dropped, and its delta is not added, so the
        // next event (delta 5) lands at position 15.
        let e = events(6, [ev(10, 1, 1), ev(32005, 1, 2), ev(32010, 1, 3)], .plain)
        #expect(e == [te(240, 1, 1), te(360, 1, 3)])
    }

    @Test func tickWrapsInU32() {
        // (abs * 192) >> 3 in u32: 2^26 * 192 wraps to 0; 22369622 * 192 wraps to 128 -> tick
        // 16, not a multiple of 24.
        var e = events(8, [ev(1 << 26, 1, 5), ev((1 << 26) + 1, 1, 6)], .plain)
        #expect(e == [te(0, 1, 5), te(24, 1, 6)])
        e = events(8, [ev(22_369_622, 1, 5)], .plain)
        #expect(e.isEmpty)
    }

    @Test func controllerAndRangeChecks() {
        var e = events(
            5,
            [
                ev(0, 1, 0),  // steps below 1
                ev(0, 1, 33),  // steps above 32
                ev(0, 1, 32),  // ok
                ev(0, 5, 0),  // no controller 5
                ev(0, 2, 2),  // mode above 1
                ev(1, 3, 127),  // ok
            ], .plain)
        #expect(e == [te(0, 1, 32), te(24, 3, 127)])
        // A dropped event with a valid tick still advances the position.
        e = events(0, [ev(4, 5, 0), ev(6, 6, 1)], .plain)
        #expect(e == [te(144, 6, 1)])
    }

    @Test func old808TomTuneBeforeRangeCheck() {
        let evs = [ev(0, 10, 190), ev(0, 13, 192), ev(0, 16, 0), ev(0, 11, 190), ev(0, 12, 100)]
        #expect(events(3, evs, .old808) == [te(0, 10, 127), te(0, 16, 32), te(0, 12, 100)])
        #expect(events(3, evs, .plain) == [te(0, 16, 0), te(0, 12, 100)])
        // The reader follows the file version.
        var s = silentSong(1, 0)
        s.tracks[3].events = evs
        #expect(conv(s).tracks[3][0] == te(0, 10, 127))
        s.head.minor = 2
        #expect(conv(s).tracks[3][0] == te(0, 16, 0))
    }

    @Test func mixer4_0TrackConverter() {
        let e = events(
            0,
            [
                ev(0, 10, 1),  // 303 #1 comp flag -> comp id 2
                ev(0, 18, 0),  // comp off at tick 0, not after the last comp event: dropped
                ev(1, 1, 0),  // master comp off at 24 > 0 -> comp id 0
                ev(1, 9, 0),  // PCF off at 24 > 0 -> PCF id 0
                ev(1, 33, 5),  // 909 PCF flag -> PCF id 4
                ev(1, 1, 3),  // master comp flag -> comp id 1
                ev(1, 34, 1),  // 909 comp flag -> comp id 5
                ev(2, 5, 100),  // level 303 #1 -> 6
                ev(2, 8, 1),  // dist 303 #1 -> 9
                ev(2, 29, 50),  // level 909 -> 24
                ev(2, 32, 1),  // dist 909 -> 27
                ev(2, 4, 1),  // old "enabled" -> 5: not a controller
                ev(2, 19, 64),  // unchanged: 19 is the 808 pan
                ev(2, 3, 0),  // unchanged, not a controller
                ev(2, 0, 0),  // 0, not a controller
            ], .mixer40)
        #expect(
            e == [
                te(0, 1, 2), te(24, 1, 0), te(24, 2, 0), te(24, 2, 4), te(24, 1, 1), te(24, 1, 5),
                te(48, 6, 100), te(48, 9, 1), te(48, 24, 50), te(48, 27, 1), te(48, 19, 64),
            ])
    }

    @Test func mixer4_0TrackersSeeDroppedTicks() {
        // The comp event at an invalid tick still sets the last comp tick (768024), so the
        // later comp off at tick 48 is dropped; the PCF tracker is separate.
        let e = events(0, [ev(1, 10, 1), ev(32001, 1, 1), ev(32002, 1, 0), ev(32002, 9, 0)], .mixer40)
        #expect(e == [te(24, 1, 2), te(48, 2, 0)])
        // The 4.0 file uses this reader for track 0 only.
        var s = silentSong(0, 0)
        s.tracks[0].events = [ev(0, 5, 100)]
        s.tracks[1].events = [ev(0, 5, 100)]
        let x = conv(s)
        #expect(x.tracks[0] == [te(0, 6, 100)])
        #expect(x.tracks[1] == [te(0, 5, 100)])
    }

    @Test func batchesOf1284FileEvents() {
        var evs = (UInt32(0)..<1300).map { ev($0, 1, UInt8($0 % 128)) }
        // Two dropped events in the first batch.
        evs[3].ctrl = 99
        evs[1000].value = 200
        var b = trackBatches(7, evs, .plain)
        #expect(b.count == 2)
        #expect((b[0].track, b[0].first, b[0].last) == (7, 0, 1282))
        #expect(b[0].events.count == 1282)
        #expect((b[1].first, b[1].last) == (1282, 1298))
        #expect(b[1].events[0] == te(1284 * 24, 1, UInt8(1284 % 128)))
        // A batch without an accepted event is not sent; the counts go on.
        evs = (UInt32(0)..<1284).map { ev($0, 99, 0) }
        evs += (UInt32(0)..<3).map { ev(2000 + $0, 2, 1) }
        b = trackBatches(7, evs, .plain)
        #expect(b.count == 1)
        #expect((b[0].first, b[0].last) == (0, 3))
        #expect(trackBatches(7, [], .plain).isEmpty)
    }

    /// The song's batch plan is the batches' accepted counts (`last - first`) in send order.
    @Test func theSongKeepsTheBatchPlan() throws {
        var s = silentSong(2, 0)
        s.tracks = [RBSong.Track](repeating: RBSong.Track(), count: 9)
        var evs = (UInt32(0)..<1300).map { ev($0, 1, UInt8($0 % 128)) }
        evs[3].ctrl = 99
        s.tracks[7].events = evs
        s.tracks[2].events = [ev(0, 2, 5)]
        let x = try load(s)
        #expect(x.song.batches == [Batch(track: 2, len: 1), Batch(track: 7, len: 1283), Batch(track: 7, len: 16)])
    }

    /// Swift only: a model of the wrong shape is an error, not a trap.
    @Test func malformedModelsAreErrors() {
        var s = silentSong(2, 0)
        s.tracks.removeLast()
        #expect(throws: LoadError.model("8 tracks")) { try convert(s) }
        s = silentSong(2, 0)
        s.tb303[0].patterns.removeLast()
        #expect(throws: LoadError.model("303: 31 patterns")) { try convert(s) }
        s = silentSong(2, 0)
        s.tb303[0].patterns[0].steps.removeLast()
        #expect(throws: LoadError.model("303: 15 steps")) { try convert(s) }
        s = silentSong(2, 0)
        s.mixer.channels.removeLast()
        #expect(throws: LoadError.model("MIXR: 3 channels")) { try convert(s) }
    }
}
