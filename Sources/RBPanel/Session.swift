// the open song's session. Follows the saving
// parts of crates/orb-ui/src/menu.rs (`song_for_save`, `song_bytes`, `save_to_inner`,
// `note_edits` without its Undo part, `new_now` with `fresh` and `settle`, `adopt_as`'s record of
// the document, `set_song_mod`), the recorded-revision check of crates/orb-ui/src/app.rs
// (`App::show`), and the iPad's functions of crates/orb-ios (`OrbApp::save`, `save_to`,
// `new_song`, `write_copy`, `restore`, `is_modified`, `song_name`, `song_path`) as methods.
//
// The session is the only way the app reaches the link once a song is open: `Link.forward`
// drains the panel's events, and it runs inside `Link.sync`, `load`, `load_new` and `set_mod`,
// so each of those goes through here, after `note_edits` has seen the events.
//
// Left out: the desktop's message box and status line (a failure is thrown, and the app shows
// it), the prompt and `after_save` (the app's question), the document's serial and
// `kit` (the app holds the kit it plays), the plugin's and the web's paths, and Undo.

import Foundation
import RBEngine
import RBLibrary
import RBMod
import RBPlayer
import RBSong

/// The open song: the link that plays it and its document. Main thread only.
public final class SongSession {
    public let link: Link
    /// The open song's document. (`App::doc`)
    public private(set) var doc: Document

    /// A session on `link`, whose song is the app's start song: call `new_song` (or `open`)
    /// before the first save, as the app's start does.
    public init(link: Link) {
        self.link = link
        doc = Document.new()
    }

    /// Whether the song has changes that are not saved. (`OrbApp::is_modified`)
    public var modified: Bool { doc.modified }
    /// Its file's name, or "Untitled". (`OrbApp::song_name`)
    public var name: String { doc.name }
    /// The song's file, nil for a new song. (`OrbApp::song_path`)
    public var path: URL? { doc.path }

    // ---- edits ------------------------------------------------------------------------------

    /// Notes the edits the panel made since the last frame: an edit marks the song modified. The
    /// transport's play, stop, locate and record are not edits. (menu.rs `note_edits`, without
    /// Undo; with a player the events are drained at the sync that follows, so all of the
    /// panel's events are new: `events_seen` is 0)
    public func note_edits(_ panel: Panel) {
        let edited = panel.events.contains { e in
            switch e {
            case .press:
                return false
            case .set(let id, _):
                return !["transport.position", "transport.bar", "transport.record"].contains(id)
            default:
                return true
            }
        }
        if edited {
            doc.modified = true
        }
    }

    /// One turn of the UI loop: the panel's edits are noted, sent, and the engine's state taken;
    /// a merge of the recording changed the song's tracks: an edit. (app.rs `App::show`)
    public func sync(_ panel: inout Panel) {
        note_edits(panel)
        let before = link.recorded_revision()
        link.sync(&panel)
        if !same(link.recorded_revision(), before) {
            doc.modified = true
        }
    }

    // ---- opening ----------------------------------------------------------------------------

    /// Opens the song `opened`, read from `path` (nil: a song with no file), with the drum
    /// samples `samples`: the link loads it, and it becomes the document, not modified, naming
    /// the mod its file names (which may not be the kit that plays: a missing mod keeps its
    /// name). A song the player refuses leaves the song, the panel and the document as they
    /// were. (menu.rs `adopt_as` and `settle`)
    public func open(
        _ opened: OpenedSong, path: URL?, samples: SampleSet?, _ panel: inout Panel
    ) throws(LoadRefused) {
        note_edits(panel)
        try link.load(opened.song, samples, &panel)
        let source: RBSong.Song
        switch opened.file {
        case .rbs(let s): source = s
        case .rb1x(let s): source = source_of_1x(opened.song, s)
        }
        doc = Document(
            source: source, is_1x: opened.isRb1x, path: path, modified: false,
            mod_name: opened.modName)
    }

    /// Replaces the song with the one the app starts with: the template's patterns on the
    /// built-in kit (`samples`), Untitled, not modified. (menu.rs `new_now`, `fresh`)
    public func new_song(_ samples: SampleSet?, _ panel: inout Panel) {
        note_edits(panel)
        link.load_new(samples, &panel)
        doc = Document.new()
    }

    /// The drum machines take the kit `kit` (the library's choice of a mod), and the song names
    /// it: the song is marked modified when what a save writes changes, the name or a URL.
    /// (menu.rs `use_kit` and `set_song_mod`)
    public func set_mod(_ kit: Kit, _ panel: inout Panel) {
        note_edits(panel)
        link.set_mod(kit.samples, &panel)
        let changed =
            doc.mod_name != kit.name || doc.source.glob.modFtp != kit.ftp
            || doc.source.glob.modWww != kit.web
        doc.source.glob.modFtp = kit.ftp
        doc.source.glob.modWww = kit.web
        if changed {
            doc.modified = true
        }
        doc.mod_name = kit.name
    }

    /// Opens the recovery copy at `copy` as the song with unsaved changes whose file is
    /// `original` (nil for a song that had no file), with the kit `kit` gives for it. A copy
    /// that cannot be opened leaves the song as it was, and the message names the original:
    /// "The unsaved changes to <name>". Returns the kit that plays. (`OrbApp::restore`)
    public func restore(
        copy: URL, original: URL?, kit: (OpenedSong) -> Kit, _ panel: inout Panel
    ) throws(OpenMessage) -> Kit {
        let label = "The unsaved changes to \(original?.lastPathComponent ?? "Untitled")"
        let opened: OpenedSong
        do {
            opened = try openSong(url: copy)
        } catch {
            throw OpenMessage(file: label, reason: error.reason)
        }
        let k = kit(opened)
        do {
            try open(opened, path: original, samples: k.samples, &panel)
        } catch {
            throw OpenMessage(
                file: label, reason: "The song is too long for the player (\(error)).")
        }
        doc.modified = true
        return k
    }

    // ---- saving -----------------------------------------------------------------------------

    /// The song as the panel shows it, as the file Save writes: the open song's tracks taken
    /// from the latest publication first (a merged recording is an edit). (menu.rs
    /// `song_for_save`)
    public func song_for_save(_ panel: Panel) -> RBSong.Song {
        let before = link.recorded_revision()
        link.refresh_tracks()
        if !same(link.recorded_revision(), before) {
            doc.modified = true
        }
        return compose(doc.source, panel, link, doc.mod_name)
    }

    /// The song as the panel shows it, as an `.rbs` file's bytes; `file` names the error.
    /// (menu.rs `song_bytes`)
    public func song_bytes(_ panel: Panel, file: String) throws(WriteError) -> [UInt8] {
        try bytes(song_for_save(panel), file)
    }

    /// Writes the song to `url`; it becomes the song's file, a ReBirth 2.x song, and the song
    /// is no longer modified. A failure changes nothing and names the file only. (menu.rs
    /// `save_to_inner`, `OrbApp::save_to`)
    public func save_to(_ url: URL, _ panel: Panel) throws(WriteError) {
        let song = song_for_save(panel)
        try writeFile(url, try bytes(song, url.lastPathComponent))
        doc.is_1x = false
        doc.source = song
        doc.path = url
        doc.modified = false
    }

    /// Save: writes the song to its file. False, with nothing written, for a song with no file
    /// (the app asks for a name and calls `save_to`). (`OrbApp::save`)
    @discardableResult
    public func save(_ panel: Panel) throws(WriteError) -> Bool {
        guard let p = doc.path else {
            return false
        }
        try save_to(p, panel)
        return true
    }

    /// Writes the song as Save would to `url` without changing it: it keeps its file and its
    /// unsaved changes (the recovery copy). (`OrbApp::write_copy`)
    public func write_copy(_ url: URL, _ panel: Panel) throws(WriteError) {
        try writeFile(url, try song_bytes(panel, file: url.lastPathComponent))
    }

    func bytes(_ song: RBSong.Song, _ file: String) throws(WriteError) -> [UInt8] {
        do {
            return try song.write()
        } catch {
            throw WriteError(file: file, reason: "cannot write the song: \(error)")
        }
    }
}

/// `a == b` for two `Link.recorded_revision` values (tuples are not Equatable).
func same(_ a: (UInt32, UInt64)?, _ b: (UInt32, UInt64)?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?): return x == y
    default: return false
    }
}
