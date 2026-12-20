// the Rust tests of saving that the iPad uses,
// ported by name onto `SongSession`:
//
// - crates/orb-ui/src/document.rs: `save_after_save_as_writes_to_the_chosen_file`, on the
//   session's path (the web page's `SaveSlot` is left out: the iPad saves to its file);
// - crates/orb-ui/tests/song_mode_save.rs: its three tests;
// - crates/orb-ui/tests/menu.rs: the save tests that need no Edit menu, browser or MIDI. The
//   browser's Save As is `save_to`, and "Save asks for a file" is `save` returning false.
//
// In `a_mod_changes_the_kit_and_is_saved` the mod is a test kit (the built-in samples turned
// upside down, with an INFO name and URLs) in place of the CD's PBE2.rbm, which this repo does
// not have; the export's part is left out with the export (out of scope).

import Foundation
import RBEngine
import RBLibrary
import RBMod
import RBPlayer
import RBSong
import RBTestKit
import Testing

@testable import RBPanel

private func diag(_ name: String) -> URL {
    engineRepoRoot.appendingPathComponent("Corpus/songs/diag/songs/\(name)")
}

private func readRbs(_ url: URL) throws -> RBSong.Song {
    try RBSong.Song.parse([UInt8](try Data(contentsOf: url)))
}

private func writeRbs(_ s: RBSong.Song, _ url: URL) throws {
    try Data(try s.write()).write(to: url)
}

/// The engine's track lists of the current song.
private func engineTracks(_ audio: Audio) -> [[RBEngine.Event]] {
    (0..<trackCount).map { Array(audio.currentSong.frame.seq.events($0)) }
}

/// (menu.rs `assert_engine_tracks`)
private func expectEngineTracks(
    _ song: RBSong.Song, _ audio: Audio, sourceLocation: SourceLocation = #_sourceLocation
) {
    var expected = RBSong.Song.empty()
    set_engine_tracks(&expected, engineTracks(audio))
    #expect(song.tracks == expected.tracks, sourceLocation: sourceLocation)
}

/// Each track's events as (tick, controller, value), sorted: a save and a reopen keep the
/// events but reverse the order of a tick's events, as the original does. (menu.rs
/// `track_sets`)
private func trackSets(_ audio: Audio) -> [[[Int32]]] {
    engineTracks(audio).map { t in
        t.map { [$0.tick, Int32($0.ctrl), Int32($0.value)] }
            .sorted { $0.lexicographicallyPrecedes($1) }
    }
}

/// A song rendered as `orb render` renders it (the built-in kit, the default idle blocks).
private func render(_ song: RBEngine.Song) throws -> [Int16] {
    try exportSong(Engine(sessionTables, Devices.implemented(samples: kit)), song, 9088)
}

private func engineSong(_ url: URL) throws -> RBEngine.Song {
    try convert(try readRbs(url))
}

@Suite struct DocumentSaveTests {
    /// New -> Save (a name asked) -> Save: the second Save writes to the chosen file without
    /// asking, and the name is the chosen file's; another song does not inherit the file.
    /// (document.rs `save_after_save_as_writes_to_the_chosen_file`)
    @Test func save_after_save_as_writes_to_the_chosen_file() throws {
        let d = try tempFolder()
        let h = SessionHarness()
        #expect(h.session.name == "Untitled")
        // before a Save As, Save asks (the song has no file)
        #expect(try !h.session.save(h.panel))
        let path = d.appendingPathComponent("Mine.rbs")
        try h.session.save_to(path, h.panel)
        #expect(h.session.name == "Mine.rbs")
        #expect(!h.session.modified)
        // Save again: to the same file, no question
        h.turnAKnob()
        #expect(try h.session.save(h.panel))
        #expect(h.session.path == path)
        // another song (New) has no file
        h.session.new_song(kit, &h.panel)
        #expect(h.session.path == nil)
    }
}

// MARK: - song_mode_save.rs

/// Corpus/songs/diag/songs/303_accent0.rbs (song mode) with device chunks that differ from the
/// tracks' tick-0 events: the 303's cutoff 10 and waveform 1 against the events 50 and 0, the
/// mixer's PCF id, channel 1 level and channel 2 pan against the mixer track's, the delay's
/// feedback. `song_mode` sets the mode byte. (song_mode_save.rs `song`)
private func modeSong(_ song_mode: UInt8) throws -> (RBSong.Song, [UInt8]) {
    var s = try readRbs(diag("303_accent0.rbs"))
    s.glob.songMode = song_mode
    func t0(_ s: RBSong.Song, _ track: Int, _ ctrl: UInt8) -> UInt8? {
        s.tracks[track].events.first { $0.pos == 0 && $0.ctrl == ctrl }?.value
    }
    // the 303's tick-0 events are cutoff 50 and waveform 0
    #expect(t0(s, 1, 3) == 50 && t0(s, 1, 8) == 0)
    s.tb303[0].params[3] = 10
    s.tb303[0].params[8] = 1
    // the chunk's values differ from the mixer track's and the delay track's tick-0 events
    // (or the ctor's, for a controller the song does not set)
    func other(_ v: UInt8?, _ a: UInt8, _ b: UInt8) -> UInt8 { v == a ? b : a }
    s.mixer.pcfId = other(t0(s, 0, 2), 3, 2)
    s.mixer.channels[0].level = other(t0(s, 0, 6), 33, 34)
    s.mixer.channels[1].pan = other(t0(s, 0, 13), 7, 8)
    s.delay.values[3] = other(t0(s, 5, 3), 11, 12)
    return (s, try s.write())
}

extension SessionHarness {
    /// The song `bytes` open from a file in a fresh folder. (song_mode_save.rs `Harness::open`)
    static func opening(_ bytes: [UInt8]) throws -> SessionHarness {
        let url = try tempFolder().appendingPathComponent("song.rbs")
        try Data(bytes).write(to: url)
        let h = SessionHarness()
        try h.session.open(try openSong(url: url), path: url, samples: kit, &h.panel)
        return h
    }

    /// `n` engine calls, each followed by a frame. (song_mode_save.rs `Harness::frames`)
    func frames(_ n: Int) {
        for _ in 0..<n {
            calls(1)
        }
    }

    func saved() throws -> RBSong.Song {
        try RBSong.Song.parse(try bytes())
    }
}

@Suite struct SongModeSaveTests {
    /// The device bytes are preserved while the panel shows the tracks' values. Tracks are
    /// excluded from this comparison because they are written from the engine.
    @Test func an_unedited_song_mode_song_preserves_device_bytes_after_frames() throws {
        let (_, bytes) = try modeSong(1)
        let h = try SessionHarness.opening(bytes)
        h.frames(4)
        #expect(h.panel.value("tb303_1.cutoff") == 50)
        #expect(h.panel.switch_("tb303_1.wave") == 0)
        let source = try RBSong.Song.parse(bytes)
        func check(_ b: [UInt8]) throws {
            var saved = try RBSong.Song.parse(b)
            saved.tracks = source.tracks
            #expect(try saved.write() == (try source.write()))
        }
        try check(try h.bytes())
        h.panel.press("transport.play", 0)
        h.frames(60)
        #expect(h.panel.transport.playing)
        try check(try h.bytes())
    }

    /// A pattern-mode edit goes with the song into song mode (slot 9 copies the live block into
    /// the pattern copy) and is saved there; a song-mode edit without record changes only the
    /// live value, which the save does not write; back in pattern mode the pattern copy is
    /// live again.
    @Test func the_pattern_mode_values_are_saved_in_song_mode() throws {
        let (_, bytes) = try modeSong(0)
        let h = try SessionHarness.opening(bytes)
        h.frames(4)
        #expect(h.panel.value("tb303_1.cutoff") == 10)
        // pattern mode: cutoff 127 and channel 1 level 127, then song mode
        h.panel.set_knob("tb303_1.cutoff", 1000)
        h.panel.set_fader("mixer1.level", 1000)
        h.frames(4)
        h.panel.set_switch("transport.mode", 1)
        h.frames(4)
        #expect(h.panel.transport.song_mode)
        // the panel shows the tracks' values, the save the pattern-mode ones
        #expect(h.panel.value("tb303_1.cutoff") == 50)
        var s = try h.saved()
        #expect(s.glob.songMode == 1)
        #expect(s.tb303[0].params[3] == 127)
        #expect(s.mixer.channels[0].level == 127)
        // a song-mode edit: heard and shown, not saved
        h.panel.set_knob("tb303_1.cutoff", 0)
        h.panel.set_fader("mixer1.level", 0)
        h.frames(4)
        #expect(h.panel.value("tb303_1.cutoff") == 0)
        s = try h.saved()
        #expect(s.tb303[0].params[3] == 127)
        #expect(s.mixer.channels[0].level == 127)
        // back in pattern mode the pattern-mode values are live, shown and saved
        h.panel.set_switch("transport.mode", 0)
        h.frames(4)
        #expect(h.panel.value("tb303_1.cutoff") == 127)
        s = try h.saved()
        #expect(s.glob.songMode == 0)
        #expect(s.tb303[0].params[3] == 127)
        #expect(s.mixer.channels[0].level == 127)
    }

    /// The mixer's master and channel enables have no controller: in song mode the save writes
    /// their live values (query 138 copies them into the pattern copy first, 0x10015635), so a
    /// song-mode edit of them is saved.
    @Test func the_mixer_master_and_mutes_are_saved_live_in_song_mode() throws {
        let (s0, bytes) = try modeSong(1)
        let h = try SessionHarness.opening(bytes)
        h.frames(4)
        h.panel.set_fader("master.fader", 0)
        h.panel.press("mixer2.mute", 0)
        h.frames(4)
        let s = try h.saved()
        #expect(s.mixer.master == 0)
        #expect(s.mixer.channels[1].enabled == 1 - s0.mixer.channels[1].enabled)
        // the controllers stay the pattern-mode copy's
        #expect(s.mixer.channels[0].level == s0.mixer.channels[0].level)
        #expect(s.mixer.pcfId == s0.mixer.pcfId)
    }
}

// MARK: - menu.rs

@Suite struct MenuSaveTests {
    /// task-057: a song recorded in song mode (knob moves while playing, then record off, which
    /// merges them into the tracks) is modified, saves the engine's tracks, reopens with them,
    /// saves back unchanged, and renders as the recorded engine state does.
    @Test func a_recorded_song_saves_its_tracks() throws {
        let src = diag("303_saw_lowcut.rbs")
        let dir = try tempFolder()
        let out = dir.appendingPathComponent("recorded.rbs")
        let h = SessionHarness()
        try h.open(src)
        if !h.panel.transport.song_mode {
            h.panel.press("transport.mode", 0)
        }
        h.panel.press("transport.record", 0)
        h.panel.press("transport.play", 0)
        h.frame()
        h.calls(20)
        #expect(h.panel.transport.recording)
        for (k, v) in [200, 700, 450].enumerated() {
            h.panel.set_knob("tb303_1.cutoff", v)
            h.panel.set_knob("tb303_1.resonance", 1000 - v)
            h.frame()
            h.calls(10 + k)
        }
        #expect(h.link.recorded_tracks() == nil)
        h.panel.press("transport.record", 0)
        h.frame()
        h.calls(2)
        #expect(!h.panel.transport.recording)
        let recorded = try #require(h.link.recorded_tracks(), "the merge's tracks")
        #expect(recorded[1].contains { $0.tick > 0 && $0.ctrl == 3 })
        #expect(h.session.modified, "recording is an edit")
        try h.session.save_to(out, h.panel)
        let saved = try readRbs(out)
        let a = try readRbs(src)
        #expect(saved.tracks != a.tracks)
        let live = trackSets(h.audio)

        let h2 = SessionHarness()
        try h2.open(out)
        #expect(trackSets(h2.audio) == live, "the reopened tracks")
        let again = dir.appendingPathComponent("again.rbs")
        try h2.session.save_to(again, h2.panel)
        #expect(try Data(contentsOf: again) == (try Data(contentsOf: out)))

        // the saved song renders as the source song with the recorded tracks (in the engine's
        // list order) does
        var want = try engineSong(src)
        for (t, tr) in engineTracks(h.audio).enumerated() {
            want.tracks[t] = tr.map {
                TrackEvent(tick: UInt32(bitPattern: $0.tick), ctrl: $0.ctrl, value: $0.value)
            }
        }
        want.batches = []
        let got = try engineSong(out)
        let g = try render(got)
        #expect(g == (try render(want)), "the saved song renders otherwise")
        #expect(g != (try render(try engineSong(src))), "the recording is not heard in the export")
    }

    @Test func every_controller_has_a_panel_value() {
        let panel = Panel()
        for id in link_controls().keys {
            #expect(panel.value(id) != nil, "no value for \(id)")
        }
        for id in ["master.fader", "transport.shuffle", "mixer1.mute", "mixer2.level",
                   "mixer3.pan", "mixer4.delay", "mixer1.dist"] {
            #expect(panel.value(id) != nil, "no value for \(id)")
        }
    }

    @Test(arguments: [false, true])
    func save_uses_loaded_tracks_and_the_latest_stop_prune(_ follow_stop: Bool) throws {
        let dir = try tempFolder()
        let src = dir.appendingPathComponent("source.rbs")
        let out = dir.appendingPathComponent("saved.rbs")
        var song = RBSong.Song.empty()
        song.tracks[1].events = [
            RBSong.Event(pos: 1, ctrl: 3, value: 11),
            RBSong.Event(pos: 1, ctrl: 3, value: 22),
            RBSong.Event(pos: 1, ctrl: 4, value: 31),
            RBSong.Event(pos: 2, ctrl: 3, value: 22),
            RBSong.Event(pos: 32000, ctrl: 3, value: 33),
        ]
        try writeRbs(song, src)

        let h = SessionHarness()
        try h.session.open(try openSong(url: src), path: src, samples: kit, &h.panel)
        // Saving before the callback adopts the load must still use the new song's tracks.
        try h.session.save_to(out, h.panel)
        let before = try readRbs(out)
        let events = before.tracks[1].events
        #expect(events.contains { $0.pos == 0 && $0.ctrl == 3 })
        #expect(events.filter { $0.pos == 1 && $0.ctrl == 3 }.map(\.value) == [22])
        #expect(events.filter { $0.pos == 1 }.map(\.ctrl) == [4, 3])
        #expect(events.contains { $0.pos == 2 && $0.ctrl == 3 && $0.value == 22 })
        #expect(!events.contains { $0.pos >= 32000 })

        h.calls(2)
        #expect(!h.session.modified)
        h.panel.press("transport.play", 0)
        h.frame()
        h.calls(2)
        h.panel.press("transport.stop", 0)
        h.frame()
        // The callback has run the stop, but the UI has not followed its publication.
        var buf = [Int16](repeating: 0, count: 2 * h.audio.callFrames * 2)
        h.audio.renderI16(&buf)
        if follow_stop {
            h.frame()
            #expect(!h.session.modified, "a stop's prune is not an edit")
        }
        try h.session.save_to(out, h.panel)
        let after = try readRbs(out)
        #expect(!after.tracks[1].events.contains { $0.pos == 2 && $0.ctrl == 3 })
        expectEngineTracks(after, h.audio)
        h.frame()
        #expect(!h.session.modified, "a stop's prune is not an edit")
    }

    @Test func pending_song_changes_never_save_an_older_generations_tracks() throws {
        let dir = try tempFolder()
        let first = dir.appendingPathComponent("first.rbs")
        let last = dir.appendingPathComponent("last.rbs")
        let out = dir.appendingPathComponent("out.rbs")
        var song = RBSong.Song.empty()
        song.tracks[1].events.append(RBSong.Event(pos: 1, ctrl: 3, value: 77))
        try writeRbs(song, first)
        song.tracks[1].events[0].value = 88
        try writeRbs(song, last)

        let h = SessionHarness()
        // More loads than the callback's garbage queue can retire in one call.
        for _ in 0..<80 {
            try h.session.open(try openSong(url: first), path: first, samples: kit, &h.panel)
        }
        try h.session.open(try openSong(url: last), path: last, samples: kit, &h.panel)
        var buf = [Int16](repeating: 0, count: 2 * h.audio.callFrames)
        h.audio.renderI16(&buf)
        h.frame()
        let generation = h.link.player_().tracks().generation
        #expect(generation < 81, "all loads unexpectedly ran at once: \(generation)")
        try h.session.save_to(out, h.panel)
        let saved = try readRbs(out)
        #expect(saved.tracks[1].events.contains { $0.pos == 1 && $0.ctrl == 3 && $0.value == 88 })

        h.session.new_song(kit, &h.panel)
        try h.session.save_to(out, h.panel)
        let new = try readRbs(out)
        #expect(new.tracks[1].events.contains { $0.pos == 0 })
        #expect(!new.tracks[1].events.contains { $0.pos == 1 })
    }

    @Test func save_and_save_as_reopen_identically() throws {
        let src = diag("303_saw_lowcut.rbs")
        let dir = try tempFolder()
        let h = SessionHarness()
        try h.open(src)
        #expect(h.session.path == src)
        #expect(!h.session.modified)

        // Save As: a copy, and it becomes the song's file
        let copy = dir.appendingPathComponent("copy.rbs")
        try h.session.save_to(copy, h.panel)
        #expect(h.session.path == copy)
        expectEngineTracks(try readRbs(copy), h.audio)

        // an edit is saved by Save, over the same file, and re-opens as it was (in pattern
        // mode: a song-mode edit of a controller changes only the live value, which the save
        // does not write, and the switch to pattern mode puts the pattern-mode values back
        // live; task-159)
        h.panel.set_switch("transport.mode", 0)
        h.frame()
        h.calls(2)
        h.panel.set_knob("tb303_1.cutoff", 900)
        h.panel.set_fader("master.fader", 400)
        h.frame()
        #expect(h.session.modified)
        #expect(try h.session.save(h.panel))
        #expect(!h.session.modified)
        let saved = try readRbs(copy)
        #expect(saved.tb303[0].params[3] == 114, "cutoff 900 -> 114")
        #expect(saved.mixer.master == 51)
        #expect(saved.glob.songMode == 0)

        let h2 = SessionHarness()
        try h2.open(copy)
        // (the knob's position is the engine's value 114 spread over 0..1000)
        #expect(h2.panel.value("tb303_1.cutoff") == 114)
        #expect(h2.panel.value("master.fader") == 51)
        #expect(!h2.panel.transport.song_mode)
        // Saving again writes the reopened engine's lists, including its same-tick order.
        let again = dir.appendingPathComponent("again.rbs")
        try h2.session.save_to(again, h2.panel)
        expectEngineTracks(try readRbs(again), h2.audio)
    }

    @Test func save_without_a_file_asks_for_one_and_a_failed_write_is_shown() throws {
        let h = SessionHarness()
        #expect(h.session.path == nil)
        #expect(try !h.session.save(h.panel), "Save on a new song is Save As")

        let dir = try tempFolder()
        let bad = dir.appendingPathComponent("no/such/dir/x.rbs")
        do {
            try h.session.save_to(bad, h.panel)
            Issue.record("the write did not fail")
        } catch {
            #expect(error.description.contains("cannot write"), "\(error)")
        }
        #expect(h.session.path == nil)

        // a new song saves too, and re-opens as the panel showed it
        let ok = dir.appendingPathComponent("new.rbs")
        try h.session.save_to(ok, h.panel)
        let s = try readRbs(ok)
        #expect(s.head.version == "4.2")
        #expect(s.glob.modName == standardName)
        #expect(s.tb303[0].patterns.count == 32)
        let h2 = SessionHarness()
        try h2.open(ok)
    }

    @Test func an_edit_of_each_kind_is_saved() throws {
        let src = diag("303_saw_lowcut.rbs")
        let dir = try tempFolder()
        let out = dir.appendingPathComponent("edited.rbs")
        let h = SessionHarness()
        try h.open(src)
        // the edits in pattern mode: in song mode the save writes the pattern-mode values
        // (task-159)
        h.panel.set_switch("transport.mode", 0)
        h.frame()
        h.calls(2)
        h.panel.set_knob("tr808.bd_level", 1000)
        h.panel.set_knob("tr909.flam", 500)
        h.panel.set_knob("delay.feedback", 250)
        h.panel.set_fader("mixer2.level", 600)
        h.panel.press("tb303_2.accent", 0)
        h.panel.press("mixer3.mute", 0)
        h.frame()
        try h.session.save_to(out, h.panel)
        let a = try readRbs(src)
        let b = try readRbs(out)
        #expect(b.tr808.params[3] == 127)
        #expect(b.tr909.params[29] == 64)
        #expect(b.delay.values[3] == 32)
        #expect(b.mixer.channels[1].level == 76)
        #expect(b.mixer.channels[2].enabled == 1 - a.mixer.channels[2].enabled)
        expectEngineTracks(b, h.audio)
        #expect(a.usri == b.usri)
        #expect(a.head == b.head)
    }

    @Test func the_vintage_flag_toggles_the_sound_model_and_is_saved() throws {
        let src = diag("303_saw_lowcut.rbs")
        let dir = try tempFolder()
        let h = SessionHarness()
        try h.open(src)
        #expect(!h.panel.vintage)
        #expect(!h.audio.currentSong.frame.vintage)

        h.panel.set_vintage(!h.panel.vintage)
        h.frame()
        h.calls(2)
        #expect(h.panel.vintage)
        #expect(h.audio.currentSong.frame.vintage, "the engine's sound model")
        #expect(h.session.modified)
        let out = dir.appendingPathComponent("vintage.rbs")
        try h.session.save_to(out, h.panel)
        #expect(try readRbs(out).glob.vintage == 1)

        // it opens vintage, and toggles back
        let h2 = SessionHarness()
        try h2.open(out)
        #expect(h2.panel.vintage)
        #expect(h2.audio.currentSong.frame.vintage)
        h2.panel.set_vintage(!h2.panel.vintage)
        h2.frame()
        h2.calls(2)
        #expect(!h2.audio.currentSong.frame.vintage)
        let back = dir.appendingPathComponent("back.rbs")
        try h2.session.save_to(back, h2.panel)
        #expect(try readRbs(back).glob.vintage == 0)
    }

    @Test func a_mod_changes_the_kit_and_is_saved() throws {
        // the test kit: the built-in samples upside down
        let samples = try SampleSet((firstSampleID...lastSampleID).map { id in
            Sample(audio: kit.get(id).audio.map { $0 == Int16.min ? Int16.max : -$0 })
        })
        let testKit = Kit(
            samples: samples, name: "Test Kit", splash: nil, url: nil,
            ftp: "ftp://test.example/kit", web: "http://test.example/kit")
        let src = diag("drums_kit.rbs")
        let dir = try tempFolder()
        func play(_ h: SessionHarness) -> [Int16] {
            h.panel.press("transport.play", 0)
            // (the frame sends Play; the engine calls after it play)
            h.frame()
            return h.calls(40)
        }

        let stdH = SessionHarness()
        try stdH.open(src)
        let stdOut = play(stdH)
        #expect(stdOut.contains { $0 != 0 }, "the song is silent")

        let modH = SessionHarness()
        try modH.open(src)
        modH.session.set_mod(testKit, &modH.panel)
        #expect(modH.session.modified)
        #expect(modH.session.doc.mod_name == "Test Kit")
        let modOut = play(modH)
        #expect(stdOut != modOut, "the mod's kit sounds like the standard one")

        // the save names it, with its URLs, and the song opens with it
        let saved = dir.appendingPathComponent("with_mod.rbs")
        try modH.session.save_to(saved, modH.panel)
        let s = try readRbs(saved)
        #expect(s.glob.modName == "Test Kit")
        #expect(s.glob.modFtp == testKit.ftp && s.glob.modWww == testKit.web)
        let openH = SessionHarness()
        let opened = try openSong(url: saved)
        #expect(opened.modName == "Test Kit")
        try openH.session.open(opened, path: saved, samples: testKit.samples, &openH.panel)
        openH.calls(2)
        #expect(play(openH) == modOut, "opened with its own mod")

        // the same mod again: no change
        let unchanged = SessionHarness()
        try unchanged.session.open(opened, path: saved, samples: testKit.samples, &unchanged.panel)
        unchanged.session.set_mod(testKit, &unchanged.panel)
        #expect(!unchanged.session.modified)

        // back to the standard kit
        modH.session.set_mod(Kit.builtin(), &modH.panel)
        #expect(modH.session.doc.mod_name == standardName)
        try modH.session.save_to(saved, modH.panel)
        let back = try readRbs(saved)
        #expect(back.glob.modName == standardName)
        #expect(back.glob.modFtp.isEmpty && back.glob.modWww.isEmpty)
        let backH = SessionHarness()
        try backH.open(saved)
        #expect(play(backH) == stdOut)
    }
}
