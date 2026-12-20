// `SongSession`, with the tests of the Rust change's tasks
// 1.1 to 1.4 (crates/orb-ios/src/lib.rs `the_songs_state`, `save_and_save_to`,
// `new_song_is_the_starting_song`, `write_copy_and_restore`,
// `saving_while_playing_keeps_overruns_at_zero`). The C interface's buffers are left out (Swift
// calls the session directly), and the overruns are the snapshot's late calls. A knob is turned through the model, as the panel's touch ends.

import Foundation
import RBEngine
import RBLibrary
import RBMod
import RBPlayer
import RBSong
import RBTestKit
import Testing

@testable import RBPanel

let sessionTables = Tables()

/// A shipped song of the corpus that uses the built-in kit. (`song_path`)
let hasteURL = engineRepoRoot.appendingPathComponent("Corpus/songs/shipped/A Taste of Haste.rbs")

/// A fresh temporary folder.
func tempFolder() throws -> URL {
    let d = FileManager.default.temporaryDirectory
        .appendingPathComponent("rb-session-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

/// The shipped song copied into `dir` under `name`. (`song_copy`)
func songCopy(_ dir: URL, _ name: String) throws -> URL {
    let p = dir.appendingPathComponent(name)
    try FileManager.default.copyItem(at: hasteURL, to: p)
    return p
}

/// A session on a new player with the built-in kit, its audio driven by the test one engine
/// call at a time, started as the app starts (the template's new song).
final class SessionHarness {
    let session: SongSession
    let audio: Audio
    var panel = Panel()

    /// Whether the test runs the engine: the C interface's tests of the Rust app never pull its
    /// audio, so its panel never follows a snapshot (no song-mode blocks: a save writes the
    /// panel's values). Those tests are ported with `engineRuns` false.
    let engineRuns: Bool

    init(engineRuns: Bool = true) {
        let (l, a) = Link.make(sessionTables, kit)
        session = SongSession(link: l)
        audio = a
        self.engineRuns = engineRuns
        session.new_song(kit, &panel)
        if engineRuns {
            calls(1)
        }
    }

    var link: Link { session.link }

    /// The end of a frame. (`App::show`)
    func frame() {
        session.sync(&panel)
    }

    /// `n` engine calls, then a frame that takes the snapshot.
    @discardableResult
    func calls(_ n: Int) -> [Int16] {
        var out: [Int16] = []
        var buf = [Int16](repeating: 0, count: 2 * audio.callFrames)
        for _ in 0..<n {
            audio.renderI16(&buf)
            out += buf
        }
        frame()
        return out
    }

    /// Opens the song file at `url` as the library does (the built-in kit for the songs here),
    /// and lets the engine take it.
    func open(_ url: URL) throws {
        try session.open(try openSong(url: url), path: url, samples: kit, &panel)
        if engineRuns {
            calls(2)
        }
    }

    /// Turns the first 303's cutoff to another value; returns the value the panel then holds.
    /// (`turn_a_knob`)
    @discardableResult
    func turnAKnob() -> UInt8 {
        let id = "tb303_1.cutoff"
        let before = panel.knob(id)
        panel.set_knob(id, before > 500 ? before - 300 : before + 300)
        frame()
        if engineRuns {
            calls(2)
        }
        return cutoff()
    }

    /// (`cutoff`)
    func cutoff() -> UInt8 {
        panel.value("tb303_1.cutoff")!
    }

    func bytes() throws -> [UInt8] {
        try session.song_bytes(panel, file: "x.rbs")
    }
}

@Suite struct SongSessionTests {
    /// A song opened is not modified and has its file's name; a knob turned on the panel makes
    /// it modified; a new song is Untitled with no file (Rust test `the_songs_state`).
    @Test func the_songs_state() throws {
        let d = try tempFolder()
        let song = try songCopy(d, "Haste.rbs")
        let h = SessionHarness(engineRuns: false)
        #expect(!h.session.modified)
        #expect(h.session.path == nil)
        #expect(h.session.name == "Untitled")

        try h.open(song)
        #expect(!h.session.modified)
        #expect(h.session.path == song)
        #expect(h.session.name == "Haste.rbs")
        h.turnAKnob()
        #expect(h.session.modified)
    }

    /// Play, Stop and a locate are not edits. (menu.rs `note_edits`)
    @Test func the_transport_is_no_edit() throws {
        let d = try tempFolder()
        let h = SessionHarness()
        try h.open(try songCopy(d, "Haste.rbs"))
        h.panel.press("transport.play", 0)
        h.frame()
        h.calls(4)
        h.panel.press("transport.stop", 0)
        h.frame()
        h.calls(2)
        h.panel.set_event("transport.position", 768)
        h.frame()
        #expect(!h.session.modified)
    }

    /// A changed song saved to another file opens again with the change and its mod name; it
    /// then belongs to that file and is not modified; Save with no file writes nothing; a write
    /// into a missing folder fails with a message naming the file, not the folder (Rust test `save_and_save_to`).
    @Test func save_and_save_to() throws {
        let d = try tempFolder()
        let original = try songCopy(d, "Haste.rbs")
        let originalBytes = try Data(contentsOf: original)
        let h = SessionHarness(engineRuns: false)
        try h.open(original)
        let modName = h.session.doc.mod_name
        var turned = h.turnAKnob()

        let out = d.appendingPathComponent("Night Ride.rbs")
        try h.session.save_to(out, h.panel)
        #expect(h.session.path == out)
        #expect(!h.session.modified)
        #expect(try Data(contentsOf: original) == originalBytes)
        #expect((try? RBSong.Song.parse([UInt8](try Data(contentsOf: out)))) != nil)

        let b = SessionHarness(engineRuns: false)
        try b.open(out)
        #expect(b.cutoff() == turned)
        #expect(b.session.doc.mod_name == modName)

        // Save to the song's own file
        turned = h.turnAKnob()
        #expect(try h.session.save(h.panel))
        #expect(!h.session.modified)
        let c = SessionHarness(engineRuns: false)
        try c.open(out)
        #expect(c.cutoff() == turned)

        // a write that fails: the file's name only, the song keeps its changes and its file
        h.turnAKnob()
        let missing = d.appendingPathComponent("Missing").appendingPathComponent("x.rbs")
        #expect(throws: WriteError.self) { try h.session.save_to(missing, h.panel) }
        do {
            try h.session.save_to(missing, h.panel)
        } catch {
            #expect(error.description.hasPrefix("x.rbs: cannot write"), "\(error)")
            #expect(!error.description.contains(d.path), "\(error)")
        }
        #expect(h.session.modified)
        #expect(h.session.path == out)

        // Save with no file: false, nothing written
        let e = SessionHarness(engineRuns: false)
        e.turnAKnob()
        let listed = { try FileManager.default.contentsOfDirectory(atPath: d.path).count }
        let files = try listed()
        #expect(try !e.session.save(e.panel))
        #expect(try listed() == files)
        #expect(e.session.modified)
    }

    /// New gives the song the app starts with: the same bytes as a new session's song, the
    /// built-in kit, Untitled, not modified; Play makes it heard (Rust test `new_song_is_the_starting_song`).
    @Test func new_song_is_the_starting_song() throws {
        let fresh = SessionHarness()
        let want = try fresh.bytes()

        let d = try tempFolder()
        let h = SessionHarness()
        try h.open(try songCopy(d, "Haste.rbs"))
        h.turnAKnob()
        h.session.new_song(kit, &h.panel)
        #expect(try h.bytes() == want)
        #expect(h.session.doc.mod_name == standardName)
        #expect(h.session.name == "Untitled")
        #expect(h.session.path == nil)
        #expect(!h.session.modified)
        // the template, not the empty song
        #expect(try h.bytes() != (try RBSong.Song.empty().write()))

        h.calls(2)
        h.panel.press("transport.play", 0)
        h.frame()
        let out = h.calls(44)
        #expect(out.contains { $0 != 0 }, "the new song is silent")
        #expect(!h.session.modified, "Play is no edit")
    }

    /// A copy of a changed song, restored with its original's path, has the change, is
    /// modified and belongs to the original, whose file is unchanged; a copy that cannot be read
    /// leaves the song and says so in the original's name (Rust test `write_copy_and_restore`).
    @Test func write_copy_and_restore() throws {
        let d = try tempFolder()
        let original = try songCopy(d, "Haste.rbs")
        let originalBytes = try Data(contentsOf: original)
        let recovery = d.appendingPathComponent(".Recovery")
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        let copy = recovery.appendingPathComponent("song.rbs")

        let h = SessionHarness(engineRuns: false)
        try h.open(original)
        let turned = h.turnAKnob()
        try h.session.write_copy(copy, h.panel)
        #expect(h.session.modified, "the copy leaves the song changed")
        #expect(h.session.path == original)
        #expect(try Data(contentsOf: original) == originalBytes)

        let a = SessionHarness(engineRuns: false)
        let builtin = { (_: OpenedSong) in Kit.builtin() }
        _ = try a.session.restore(copy: copy, original: original, kit: builtin, &a.panel)
        #expect(a.session.modified)
        #expect(a.session.path == original)
        #expect(a.session.name == "Haste.rbs")
        #expect(a.cutoff() == turned)
        #expect(try Data(contentsOf: original) == originalBytes)
        // saved: the original's file holds the change
        #expect(try a.session.save(a.panel))
        let b = SessionHarness(engineRuns: false)
        try b.open(original)
        #expect(b.cutoff() == turned)

        // restored with no file: Untitled, modified
        _ = try a.session.restore(copy: copy, original: nil, kit: builtin, &a.panel)
        #expect(a.session.modified && a.session.path == nil)
        #expect(a.session.name == "Untitled")

        // a copy that is no song: an error, the song stays, the message names the original
        try Data("not a song".utf8).write(to: copy)
        try a.open(original)
        do {
            _ = try a.session.restore(copy: copy, original: original, kit: builtin, &a.panel)
            Issue.record("a copy that is no song was restored")
        } catch {
            #expect(error.description.hasPrefix("The unsaved changes to Haste.rbs:"), "\(error)")
            #expect(!error.description.contains(".Recovery"), "\(error)")
        }
        #expect(a.session.path == original)
        #expect(!a.session.modified)
    }

    /// Saving while the song plays, on the main thread while another thread renders in
    /// device-sized calls, makes no late call: a second before the saves and a second after
    /// (Rust test `saving_while_playing_keeps_overruns_at_zero`). In a release build: a debug
    /// build's engine is slower than the audio it makes, so its calls are late without a save.
    @Test(.enabled(if: !debugBuild, "the engine runs in real time in a release build")) func saving_while_playing_keeps_late_calls_at_zero() throws {
        let d = try tempFolder()
        let h = SessionHarness()
        try h.open(try songCopy(d, "Haste.rbs"))
        h.panel.press("transport.play", 0)
        h.frame()
        let audio = h.audio
        let done = Flag()
        let render = Thread {
            var out = [Int16](repeating: 0, count: 2 * 512)
            while !done.value {
                audio.renderI16(&out)
                // paced as a device asks: about one call per 512 frames' time
                Thread.sleep(forTimeInterval: 0.010)
            }
            done.finished = true
        }
        render.start()
        func waitFor(_ frames: UInt64) {
            while h.link.player_().snapshot().frames < frames {
                h.frame()
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        waitFor(44_100)
        let start = h.link.player_().snapshot().frames
        for k in 0..<5 {
            h.panel.set_knob("tb303_1.cutoff", 100 * k + 100)
            h.frame()
            try h.session.save_to(d.appendingPathComponent("saved \(k).rbs"), h.panel)
            try h.session.write_copy(d.appendingPathComponent("copy.rbs"), h.panel)
        }
        waitFor(start + 44_100)
        done.value = true
        while !done.finished {
            Thread.sleep(forTimeInterval: 0.005)
        }
        h.frame()
        #expect(h.link.player_().snapshot().playing, "the song still plays")
        #expect(h.link.player_().snapshot().lateCalls == 0)
    }
}

/// A flag two threads share.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    private var f = false
    var value: Bool {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
    var finished: Bool {
        get { lock.withLock { f } }
        set { lock.withLock { f = newValue } }
    }
}
