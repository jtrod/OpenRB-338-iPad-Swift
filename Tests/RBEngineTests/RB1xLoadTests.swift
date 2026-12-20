// the 1.x import, the tests of crates/orb-engine/src/load/rb1x.rs
// `mod tests` ported by name (load/tests.rs holds no 1.x test). `tracks_map_and_flush`'s
// message-stream checks (`Loaded::messages`) are left out with the stream, which is not ported
// (Load.swift); the 909's `4/74` is checked through `Engine.load` instead.

import Testing
@testable import RBEngine
import RBSong

@Suite struct RB1xLoadTests {
    func cc(_ time: UInt32, _ ctrl: UInt8, _ value: UInt8) -> Event1x {
        Event1x(time: time, kind: .cc(ctrl: ctrl, value: value))
    }

    func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    func block() -> Block1x {
        var b = [UInt8](repeating: 0, count: blockLen1x)
        b.replaceSubrange(0..<5, with: [0xBC, 3, 1, 0, 0])
        b.replaceSubrange(5..<9, with: Array("TinY".utf8))
        b[9] = 90  // master
        b.replaceSubrange(10..<14, with: be32(2))  // loop start bar
        b.replaceSubrange(14..<18, with: be32(4))  // loop length
        b[0x12] = 1  // song mode
        b.replaceSubrange(0x2A..<0x2E, with: be32(128_000))
        b[0x2E] = 1
        b[0x2F] = 0x83  // delay: 3 steps, sixteenths
        b[0x33] = 70
        b[0x34] = 60
        b[0x35] = 1
        b[0x36] = 50  // dist amount
        b[0x37] = 1  // dist on 303 #2
        b[0x38] = 1
        b.replaceSubrange(0x39..<0x3F, with: [11, 12, 13, 14, 15, 1])
        b[0x3F] = 1
        b[0x40] = 2  // PCF on the 808
        for j in 0..<3 {
            let r = 0x100 + 32 * j
            b[r + 1] = UInt8(j) + 4  // pattern
            b.replaceSubrange((r + 2)..<(r + 5), with: [100, 64, 20])
            b[r + 5] = j == 1 ? 1 : 0  // 303 #2 muted
            b[r + 7] = 0x3F  // lengths 4, 16
            b[r + 0x17] = 1
            let p = 352 + 4096 * j
            b.replaceSubrange((p + 16)..<(p + 43), with: (0..<27).map { UInt8($0) * 4 })
        }
        // 303 #1 pattern 0 step 0: note 13 (an octave up), slide + down; step 1 a rest
        b.replaceSubrange((352 + 30)..<(352 + 34), with: [13, 0, 0b1001, 0])
        b.replaceSubrange((352 + 34)..<(352 + 38), with: [3, 0, 0b0110, 1])
        // 808 pattern 0: bytes 0x80 (AC step 0), then 0x40 at byte 4 (BD step 1)
        b[352 + 8192 + 48] = 0x40
        b[352 + 8192 + 48 + 4] = 0x10
        return Block1x(bytes: b)
    }

    func song(_ tracks: [[Event1x]]) throws -> Song1x {
        var all: [[Event1x]] = [
            [Event1x(time: 0, kind: .meta(kind: 2, data: Array("File version 3.1.0".utf8)))],
            [Event1x(time: 0, kind: .sysex(block().encode()))],
        ]
        all += tracks
        return try Song1x.parse(
            Song1x(format: 1, division: 32, tracks: all, version: (3, 1)).write())
    }

    @Test func blockFields() throws {
        let s = try convert1x(try song([]))
        let g = s.globals
        #expect(g.songMode == 1 && g.loopOn == 1 && g.tempo == 128_000)
        #expect(g.loopStart == 1536 && g.loopEnd == 4608)
        #expect(g.shuffle == 64 && g.vintage == 1 && g.byte22 == 1)
        #expect(Array(s.mixer.payload()[..<5]) == [90, 0, 3, 0, 0])
        #expect(s.mixer.channels[1].dist == 1)
        #expect(s.mixer.channels[0].dist == 0)
        #expect(s.mixer.channels[3].level == 100)
        #expect(s.delay.params == [1, 3, 1, 70, 60, 0])
        #expect(s.dist.params == [1, 50, 0, 0])
        #expect(s.pcf.params == [1, 11, 12, 13, 14, 15, 1, 0])
        #expect(Array(s.tb303[0].params[..<3]) == [1, 4, 0])
        #expect(s.tb303[1].params[0] == 0)
        #expect(s.tb303[0].patterns[0].length == 4)
        #expect(s.tb303[0].patterns[1].length == 16)
        let st = s.tb303[0].patterns[0].steps
        #expect([st[0].note, st[0].up, st[0].slide, st[0].down] == [1, 1, 1, 1])
        #expect([st[1].note, st[1].accent, st[1].up, st[1].rest] == [3, 1, 1, 1])
        // params[2 + i] = p[16 + i] = 4i; the LT tuning (10) is p[24] = 32 -> 32/2 + 64
        #expect(s.tr808.params[10] == 80)
        #expect(s.tr808.params[11] == 36)
        // value k of the unpacked pattern is step k % 16 of column k / 16: byte 0 = 0x40 sets
        // value 0 (AC, step 0), byte 4 = 0x10 sets value 17 (BD, step 1)
        let p = s.tr808.patterns[0].steps
        #expect([p[0][0], p[1][1], p[1][0], p[0][1]] == [1, 1, 0, 0])
        #expect(s.comp.params == CompDevice.defaults)
        #expect(s.form == .rb1x)
    }

    @Test func tracksMapAndFlush() throws {
        var t2: [Event1x] = (0..<1300).map { cc($0, 14, 1) }
        t2.append(cc(2000, 7, 99))
        let t5 = [cc(10, 17, 2), cc(10, 31, 3), cc(11, 20, 77)]
        let t4 = [cc(5, 24, 100)]  // 808 LT tuning (ctrl 10)
        let x = try load1x(try song([t2, [], t4, t5]))
        // 303 #1 flushed once at 1284 during the walk, before the mixer's and the rest
        #expect(x.order[0] == (1, 0))
        #expect(x.batches[1][0].events.count == 1284)
        #expect(x.batches[1][1].first == 1284 && x.batches[1][1].last == 1300)
        let m = x.song.tracks[0]
        #expect(m[0] == TrackEvent(tick: 48_000, ctrl: 6, value: 99))
        #expect(m[1..<5].map { [$0.ctrl, $0.value] } == [[9, 0], [15, 0], [21, 1], [27, 0]])
        #expect(m[5].ctrl == 2 && m[5].value == 0 && m[5].tick == 240)
        #expect(x.song.tracks[5] == [TrackEvent(tick: 264, ctrl: 3, value: 77)])
        #expect(x.song.tracks[3] == [TrackEvent(tick: 120, ctrl: 10, value: 114)])
        #expect(x.song.tracks[4] == [TrackEvent(tick: 0, ctrl: 0, value: 0)])
        // the send plan follows the flush order: the early 303 batch, then tracks 0..8
        #expect(x.song.batches.map(\.track) == x.order.map { UInt8($0.0) })
        #expect(x.order.map(\.0) == [1, 0, 1, 3, 4, 5])
    }

    /// `Engine.load` of a 1.x song: the 909's live enabled byte is 0 (msg 74) while its
    /// pattern-mode copy keeps the ctor's 1, and the compressor keeps its ctor block.
    @Test func engineLoadSwitchesThe909Off() throws {
        let s = try convert1x(try song([]))
        let kit = try SampleSet((0..<sampleCount).map { _ in Sample(audio: [0, 0, 0, 0]) })
        let e = Engine(sharedTables, Devices.implemented(samples: kit))
        try e.load(s)
        let d = e.frame.devices
        #expect(d.device(.tr909).live[0] == 0)
        // (bytes 3 and 4 are the meters, which the ctor's mixer update already wrote)
        #expect(Array(d.device(.compressor).live[..<3]) == Array(CompDevice.defaults[..<3]))
        // song mode: the track's tick-0 event (0, 0, 0) replaced the ctor's, so the chase at
        // msg 32 keeps it at 0
        #expect(s.globals.songMode == 1)
        #expect(e.frame.seq.events(4).contains { $0.tick == 0 && $0.ctrl == 0 && $0.value == 0 })
    }

    @Test func refusals() throws {
        var s = try song([[cc(0, 99, 1)]])
        #expect {
            try load1x(s)
        } throws: { e in
            if case .rb1x = e as? LoadError { true } else { false }
        }
        s = try song([])
        s.version = (3, 0)
        #expect(throws: LoadError.self) { try load1x(s) }
        s.version = (3, 1)
        s.format = 0
        #expect(throws: LoadError.self) { try load1x(s) }
        s.format = 1
        s.tracks.remove(at: 1)
        #expect(throws: LoadError.self) { try load1x(s) }
    }

    @Test func ccMapMatchesTheExeTables() {
        func m(_ t: Int, _ c: UInt8) -> String {
            mapCc(t, c).map { "\($0.0) \($0.1)" } ?? "nil"
        }
        #expect(m(2, 7) == "mixer 6")
        #expect(m(4, 12) == "mixer 20")
        #expect(m(3, 22) == "tb303_2 8")
        #expect(m(3, 23) == "nil")
        #expect(m(4, 42) == "tr808 28")
        #expect(m(4, 43) == "nil")
        #expect(m(5, 17) == "nil")
        #expect(m(5, 30) == "pcf 0")
        #expect(m(5, 24) == "pcf 1")
        #expect(m(6, 7) == "nil")
        #expect(m(1, 7) == "nil")
    }
}
