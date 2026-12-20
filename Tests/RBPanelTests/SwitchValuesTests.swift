// crates/orb-ui/tests/switch_values.rs. A song whose switch
// controllers hold values out of 0..=1 (task-156: RB-AM.rbm's demo song has a 303 waveform of
// 127, which closed the app on a missing art part) opens, plays and draws frames: each switch
// shows the position the engine plays, keeps the song's value, and no part is missing.
//
// Here the song is opened as the app opens it (`Link.load` with the built-in kit, the kit the
// song names), from its bytes rather than from a temporary file, and "no part is missing" is
// checked on the draw list: every part each frame draws is in the part set.
//
// `out_of_range_device_switch_bytes_save_back_unchanged`, which saves the song, came with Save: the song opens through `SongSession` as the app opens it.

import Foundation
import RBEngine
import RBLibrary
import RBPlayer
import RBSong
import RBTestKit
import Testing
@testable import RBPanel

/// The values written into the song, with the position each switch must show.
private let SWITCHES: [(String, UInt8, UInt8)] = [
    ("tb303_1.wave", 127, 1),
    ("tb303_2.wave", 2, 1),
    ("tr808.slot3_switch", 255, 1),
    ("tr808.slot4_switch", 64, 1),
    ("tr808.slot5_switch", 0, 0),
    ("tr808.slot6_switch", 200, 1),
    ("tr808.slot7_switch", 9, 1),
    // the PCF's low-pass is the value 1 only (`cmp dl, 1` at 0x10016921)
    ("pcf.mode", 2, 0),
    ("delay.triplet", 127, 1),
]

/// The song with the values of `SWITCHES` and 909 steps 0, 4, 7, 255, in pattern mode (0) or
/// song mode (1).
private func song_bytes(_ song_mode: UInt8) -> [UInt8] {
    let src = engineRepoRoot.appendingPathComponent("Corpus/songs/diag/songs/303_accent0.rbs")
    var s = try! RBSong.Song.parse([UInt8](try! Data(contentsOf: src)))
    // the devices' values and the tracks' tick-0 events (in pattern mode the panel keeps the
    // devices' values; in song mode it follows the tracks)
    func set(_ track: Int, _ ctrl: UInt8, _ v: UInt8) {
        for i in s.tracks[track].events.indices where s.tracks[track].events[i].ctrl == ctrl {
            s.tracks[track].events[i].value = v
        }
        switch track {
        case 1, 2: s.tb303[track - 1].params[Int(ctrl)] = v
        case 3: s.tr808.params[Int(ctrl)] = v
        case 5: s.delay.values[Int(ctrl)] = v
        case 7: s.pcf.values[Int(ctrl)] = v
        default: fatalError()
        }
    }
    set(1, 8, 127)
    set(2, 8, 2)
    for (c, v) in [(11, 255), (14, 64), (17, 0), (19, 200), (21, 9)] as [(UInt8, UInt8)] {
        set(3, c, v)
    }
    set(7, 6, 2)
    set(5, 2, 127)
    s.glob.songMode = song_mode
    // 909 step bytes above the art's frames 0..=3
    for p in s.tr909.patterns.indices {
        for k in s.tr909.patterns[p].steps.indices {
            s.tr909.patterns[p].steps[k][0] = [0, 4, 7, 255][k % 4]
        }
    }
    return try! s.write()
}

/// The parts of a frame's draw list that are not in the part set.
private func missing(_ ctl: Controller, _ t: Double) -> [String] {
    let list = DrawList.modern
    return list.items(DrawFrame(panel: ctl.panel, pressed: ctl.pressed, now: t)).compactMap {
        if case .part(let name, _, _) = $0.content, list.parts.part(name) == nil {
            return name
        }
        return nil
    }
}

@Suite struct SwitchValuesTests {
    @Test func out_of_range_switch_values_open_play_and_draw() throws {
        let (link, audio) = Link.make(Tables(), kit)
        let ctl = Controller()
        ctl.link = link
        let song = try convert(try RBSong.Song.parse(song_bytes(0)))
        try link.load(song, kit, &ctl.panel)

        var buf = [Int16](repeating: 0, count: 2 * audio.callFrames)
        var t = 0.0
        var lost: Set<String> = []
        func frame(_ event: () -> Void = {}) {
            t += 0.016
            event()
            ctl.frame(time: t)
            link.sync(&ctl.panel)
            lost.formUnion(missing(ctl, t))
        }
        for _ in 0..<4 {
            audio.renderI16(&buf)
            frame()
        }
        let all = controls()
        for (id, v, pos) in SWITCHES {
            #expect(ctl.panel.switch_(id) == v, "\(id) keeps the song's value")
            #expect(ctl.panel.switch_position(id) == pos, "\(id) shows")
            let c = all.first { $0.id == id }!
            #expect(ctl.panel.part_name(c, false, t) == "\(c.family())\(pos)")
        }

        // play, show the 909 (its steps 0, 4, 7, 255 of the bass drum) and draw some frames
        ctl.panel.inst909 = 1
        ctl.panel.press("transport.play", t)
        for _ in 0..<30 {
            audio.renderI16(&buf)
            frame()
        }

        // a click flips the position shown: 127 (square) goes to 0 (saw)
        let c = all.first { $0.id == "tb303_1.wave" }!
        let p = Pos2(c.x + c.w / 2, c.y + c.h / 2)
        frame { ctl.pointerMoved(p, time: t) }
        frame { ctl.pointerDown(time: t) }
        frame { ctl.pointerUp(time: t) }
        #expect(ctl.panel.switch_("tb303_1.wave") == 0)

        #expect(lost.isEmpty, "missing parts: \(lost)")
    }

    /// A save, before and after the song plays, writes each switch byte as read: in pattern mode
    /// the panel keeps it, and in song mode the save writes the devices' pattern-mode copies, the
    /// file's bytes, as the original's does (task-159). Tracks are excluded from this comparison
    /// because they are written from the engine.
    @Test(arguments: [UInt8(0), 1])
    func out_of_range_device_switch_bytes_save_back_unchanged(_ song_mode: UInt8) throws {
        let bytes = song_bytes(song_mode)
        let (link, audio) = Link.make(Tables(), kit)
        let session = SongSession(link: link)
        var panel = Panel()
        try session.open(try openSong(data: bytes, label: "song.rbs"), path: nil, samples: kit, &panel)
        let source = try RBSong.Song.parse(bytes)
        func check(_ b: [UInt8]) throws {
            var saved = try RBSong.Song.parse(b)
            saved.tracks = source.tracks
            #expect(try saved.write() == (try source.write()))
        }
        try check(try session.song_bytes(panel, file: "song.rbs"))
        var buf = [Int16](repeating: 0, count: 2 * audio.callFrames)
        for i in 0..<40 {
            if i == 4 {
                try check(try session.song_bytes(panel, file: "song.rbs"))
                panel.press("transport.play", 0)
            }
            audio.renderI16(&buf)
            session.sync(&panel)
        }
        #expect(panel.transport.playing)
        if song_mode == 1 {
            // the panel follows the tracks (the switch events the load accepted, the defaults
            // for the ones it dropped)
            #expect(panel.switch_("tb303_2.wave") == 0)
            #expect(panel.switch_("pcf.mode") == 1)
        }
        try check(try session.song_bytes(panel, file: "song.rbs"))
    }
}
