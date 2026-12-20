// follows crates/orb-ui/src/document.rs.
//
// The open song as a document (task-047): the song file it came from, where it is saved, whether
// it has unsaved changes, the mod it names, and the way back from the panel's state to an `.rbs`
// file.
//
// The original keeps the song in the engine and, to save, asks every device for its data block
// (`sub_43920E` and its siblings `sub_438BCE`..`sub_43A1F4`, Docs/song_load.md section 4.10) and
// passes them to the RBS writer `sub_438025`. orb's engine holds the same blocks in the panel and
// the link: `compose` takes the song file as it was read, and puts over it everything the panel
// can change (the controllers, the pattern selection and on/off switches, the patterns, the
// mixer, the transport's tempo, mode, loop and shuffle, the sound model and the mod name). The
// user text, unknown chunks and unused bytes stay as read. Tracks always come from the engine,
// as task-080's changed decision requires (task-143): rejected events are absent, constructor
// events and merged recordings are included, and a stop's prune is reflected only after it has
// run. An unedited save need not be byte-identical to its source. In song mode the device values
// come from the engine's pattern-mode copies (`Link.song_mode_blocks`), which the original's
// queries reply with then (Docs/song_load.md section 4.11), not from the panel, which shows the
// live values the tracks set. The original saves the tracks it reads back from the DLL.
//
// Left out: the document's `kit` (the app holds the kit it plays), `SaveSlot` (the
// web page's save target; its test is ported with the slot's transitions inline), and
// `facts_1x`, of which the iPad needs only whether the song was a 1.x file (`is_1x`).

import Foundation
import RBEngine
import RBMod
import RBSong

/// A song that has been opened or made. (`Document`)
public struct Document: Equatable, Sendable {
    /// The song file as read (or an empty song for a new one and a 1.x import).
    public var source: RBSong.Song
    /// The song was a ReBirth 1.x file: `source` is only a stand-in for it (task-123). Dropped
    /// when the song is saved, which makes it an RBS 4.2 file. (`facts_1x.is_some()`)
    public var is_1x: Bool
    /// Where it is saved; nil until the first Save As.
    public var path: URL?
    /// Edited since it was opened or saved.
    public var modified: Bool
    /// The mod the song names (GLOB): "Standard ReBirth" or a mod's INFO menu name. A mod that
    /// was not found keeps its name here while the standard kit plays.
    public var mod_name: String

    public init(
        source: RBSong.Song, is_1x: Bool = false, path: URL? = nil, modified: Bool = false,
        mod_name: String
    ) {
        self.source = source
        self.is_1x = is_1x
        self.path = path
        self.modified = modified
        self.mod_name = mod_name
    }

    /// A new, empty song on the built-in kit. (`Document::new`)
    public static func new() -> Document {
        Document(source: RBSong.Song.empty(), mod_name: standardName)
    }

    /// The name shown in the window title and the prompts. (`Document::name`)
    public var name: String {
        path.map { $0.lastPathComponent } ?? "Untitled"
    }
}

/// The `RBSong.Song` of a song loaded from a ReBirth 1.x file: the 1.x format has no
/// `RBSong.Song`, so the empty song stands in, with the engine song's mod name and the song
/// information (the devices come from the panel when the song is saved). Its tracks are empty
/// here: the import's lists are in the order of the MIDI tracks, not of the ticks (several MIDI
/// tracks feed the mixer). At save time `compose` uses `set_engine_tracks` with
/// `Link.loaded_tracks`, the same path as for 4.x songs, as the original's save writes the
/// engine's lists. (`source_of_1x`)
public func source_of_1x(_ engine: RBEngine.Song, _ song: Song1x) -> RBSong.Song {
    var s = RBSong.Song.empty()
    s.glob.modName = engine.modName
    // the import copies the song information into the document's USRI fields (`sub_430BA0`,
    // 0x431039..0x431078), so a save writes it (Docs/song_load.md 12.6)
    let u = Usri1x.of(song)
    s.usri.windowTitle = u.title
    s.usri.text = u.text
    s.usri.webPage = u.web_page
    s.usri.showOnOpen = u.show_on_open
    return s
}

/// Puts the engine's tracks into `s`: the TRAK writer `sub_437CFF` reads each track back from
/// the DLL (song msg 22, 0x437DE6, in list order, `sub_10020EC0`) and writes each tick as
/// `8 * tick / 192` (0x437E9E) after the one before (0x437EA4). The DLL's lists are sorted by
/// tick (`sub_10014750`), so the positions never go back. `RBSong.Track.build` writes a position
/// below the one before as a wrap past 2^32 (what a file's own deltas may do) and refuses
/// nothing, so an unsorted list here is a bug of the model, checked in debug builds.
/// (`set_engine_tracks`)
public func set_engine_tracks(_ s: inout RBSong.Song, _ tracks: [[RBEngine.Event]]) {
    precondition(tracks.count == 9)
    for (t, events) in tracks.enumerated() {
        s.tracks[t].events = events.map { e in
            // `e.tick as u32 / 24`
            RBSong.Event(pos: UInt32(bitPattern: e.tick) / 24, ctrl: e.ctrl, value: e.value)
        }
        let ev = s.tracks[t].events
        assert(
            zip(ev, ev.dropFirst()).allSatisfy { $0.pos <= $1.pos },
            "track \(t): events not sorted by position")
    }
}

/// The song to write: `base` with the panel's state (`link` has the patterns) over it.
/// (`compose`)
public func compose(_ base: RBSong.Song, _ panel: Panel, _ link: Link, _ mod_name: String)
    -> RBSong.Song
{
    var s = base
    // What the load made of the file's bytes, for a file of the current version: a controller
    // the panel still shows as loaded keeps the byte of the file, so that the quirks of the
    // load (the 909's mid tom decay is copied from the low tom's, `Docs/song_load.md` 4.8) do
    // not rewrite a byte the user did not touch. An older file is written with the values the
    // load made of it (a 4.1 file has every mixer channel enabled): it is a 4.2 file now.
    let current = (base.head.major, base.head.minor, base.head.revision) == (4, 2, 0)
    let engine = try? RBEngine.convert(base)
    let loaded = current ? engine : nil
    set_engine_tracks(&s, link.loaded_tracks())
    s.head.major = 4
    s.head.minor = 2
    s.head.revision = 0
    // sets a byte to the panel's value (when it has one) unless that is what the load made
    func put(_ slot: inout UInt8, _ new: UInt8?, _ was: UInt8?) {
        if let n = new, was != n {
            slot = n
        }
    }

    let t = panel.transport
    s.glob.songMode = t.song_mode ? 1 : 0
    s.glob.loopOn = t.looping ? 1 : 0
    // `t.tempo as u32`, and the loop's ticks likewise
    s.glob.tempo = UInt32(truncatingIfNeeded: t.tempo)
    s.glob.loopStart = UInt32(truncatingIfNeeded: t.loop_start)
    s.glob.loopEnd = UInt32(truncatingIfNeeded: t.loop_end)
    s.glob.shuffle = panel.value("transport.shuffle") ?? s.glob.shuffle
    s.glob.modName = mod_name
    s.glob.vintage = panel.vintage ? 1 : 0

    // In song mode the original's save writes the devices' pattern-mode copies, not the live
    // values the tracks and the panel set (Docs/song_load.md 4.11): those are the engine's
    // saved blocks. In pattern mode, and before the panel has followed a song just loaded, the
    // panel's values are the ones (the live values, and the song's blocks after a load). The
    // mixer's master and channel enables are saved live in both modes (query 138), so they are
    // the panel's, which has the edits the engine has not run yet.
    let saved = link.song_mode_blocks()

    let lm = loaded?.mixer
    let sm = saved?.mixer
    put(&s.mixer.master, panel.value("master.fader"), lm?.master)
    put(&s.mixer.compId, sm?.compId ?? panel.comp_id, lm?.compId)
    put(&s.mixer.pcfId, sm?.pcfId ?? panel.pcf_id, lm?.pcfId)
    for c in 0..<s.mixer.channels.count {
        let n = c + 1
        func get(_ name: String) -> UInt8? {
            panel.value("mixer\(n).\(name)")
        }
        let was = lm?.channels[c]
        let new: [UInt8?]
        if let e = sm?.channel(c) {
            new = [e.level, e.pan, e.send, e.dist]
        } else {
            new = ["level", "pan", "delay", "dist"].map(get)
        }
        put(&s.mixer.channels[c].enabled, get("mute"), was?.enabled)
        put(&s.mixer.channels[c].level, new[0], was?.level)
        put(&s.mixer.channels[c].pan, new[1], was?.pan)
        put(&s.mixer.channels[c].delaySend, new[2], was?.delaySend)
        put(&s.mixer.channels[c].dist, new[3], was?.dist)
    }

    // The controllers: controller c of a device is parameter c of its block.
    func was(_ d: Device, _ c: Int) -> UInt8? {
        guard let e = loaded else {
            return nil
        }
        func get(_ p: [UInt8]) -> UInt8? {
            c < p.count ? p[c] : nil
        }
        switch d {
        case .tb303_1: return get(e.tb303[0].params)
        case .tb303_2: return get(e.tb303[1].params)
        case .tr808: return get(e.tr808.params)
        case .tr909: return get(e.tr909.params)
        case .delay: return get(e.delay.params)
        case .pcf: return get(e.pcf.params)
        case .distortion: return get(e.dist.params)
        case .compressor: return get(e.comp.params)
        case .mixer: return nil
        }
    }
    // sets slot `c` of `p`, if it has one (`get_mut(c)`)
    func putAt(_ p: inout [UInt8], _ c: Int, _ v: UInt8, _ d: Device) {
        if c < p.count {
            put(&p[c], v, was(d, c))
        }
    }
    for (id, (d, c0)) in link_controls() {
        // a device without a block (a drum machine without drum samples is a placeholder) has
        // the panel's value, which is the load's: nothing follows it
        let v = saved?.param(d, c0) ?? panel.value(id)
        let c = Int(c0)
        guard let v else {
            continue
        }
        switch d {
        case .tb303_1: putAt(&s.tb303[0].params, c, v, d)
        case .tb303_2: putAt(&s.tb303[1].params, c, v, d)
        case .tr808: putAt(&s.tr808.params, c, v, d)
        case .tr909: putAt(&s.tr909.params, c, v, d)
        case .delay: putAt(&s.delay.values, c, v, d)
        case .pcf: putAt(&s.pcf.values, c, v, d)
        case .distortion: putAt(&s.dist.values, c, v, d)
        case .compressor: putAt(&s.comp.values, c, v, d)
        case .mixer: break
        }
    }
    // The selected pattern of each pattern device (controller 1).
    for (r, d) in ROW_DEVICES.enumerated() {
        let p = saved?.param(d, 1) ?? panel.rows[r].pattern
        switch d {
        case .tb303_1: put(&s.tb303[0].params[1], p, was(d, 1))
        case .tb303_2: put(&s.tb303[1].params[1], p, was(d, 1))
        case .tr808: put(&s.tr808.params[1], p, was(d, 1))
        default: put(&s.tr909.params[1], p, was(d, 1))
        }
    }

    // The patterns: 98 bytes (a 303) or 194 (a drum machine) each, as the engine holds them.
    let pats = link.patterns()
    for k in 0..<min(s.tb303.count, pats.count) {
        let bytes = pats[k]
        for p in 0..<s.tb303[k].patterns.count {
            let b = bytes[p * 98..<(p + 1) * 98]
            let b0 = b.startIndex
            s.tb303[k].patterns[p].shuffle = b[b0]
            s.tb303[k].patterns[p].length = b[b0 + 1]
            for i in 0..<s.tb303[k].patterns[p].steps.count {
                let o = b0 + 2 + 6 * i
                // the flag bits 5..7 are not the engine's: they stay as read
                var st = s.tb303[k].patterns[p].steps[i]
                (st.note, st.slide, st.accent) = (b[o], b[o + 1], b[o + 2])
                (st.up, st.down, st.rest) = (b[o + 3], b[o + 4], b[o + 5])
                s.tb303[k].patterns[p].steps[i] = st
            }
        }
    }
    func putDrums(_ drums: inout Drums, _ row: Int, _ is808: Bool) {
        for p in 0..<drums.patterns.count {
            let b = pats[row][p * 194..<(p + 1) * 194]
            let b0 = b.startIndex
            drums.patterns[p].shuffle = b[b0]
            drums.patterns[p].length = b[b0 + 1]
            for i in 0..<drums.patterns[p].steps.count {
                for j in 0..<drums.patterns[p].steps[i].count {
                    let v = drums.patterns[p].steps[i][j]
                    let new = b[b0 + 2 + 12 * i + j]
                    // the 808 stores a step as `raw != 0`: a nonzero byte read stays as read
                    if !is808 || (v != 0) != (new != 0) {
                        drums.patterns[p].steps[i][j] = new
                    }
                }
            }
        }
    }
    putDrums(&s.tr808, 2, true)
    putDrums(&s.tr909, 3, false)
    return s
}
