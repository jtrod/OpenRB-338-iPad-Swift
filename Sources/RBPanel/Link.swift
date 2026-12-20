// follows crates/orb-ui/src/link.rs.
//
// The panel wired to the real-time player. `Link` owns the UI half of an `RBPlayer.Player` and
// sits between it and the `Panel` model:
//
// - **Out.** The model's events (`Panel.events`) become the messages the original's panel sends
//   (`Msg`: song msg 35 `{id, v}` and the device messages of msg 41), and each message becomes
//   the player's `Command` that stands for it. The messages are kept in `Link.log` when asked,
//   which is what the tests compare with the original's wire format.
// - **In.** After each engine call the snapshot the audio callback publishes moves the panel:
//   the transport, every control's live value (so the song's automation moves the knobs), the
//   pattern each section selects, the running lights of the drum machines and the meters.
//
// A command takes effect in the next engine call, and the snapshot shows it after that call.
// Until then the snapshot still has the old values, and taking them would put the controls
// back: `sync` takes the engine's values only from a snapshot that is newer than the last
// commands it sent. A loaded song that waits for Play is not followed.
//
// The link keeps a copy of the four pattern arrays (`patterns`, from the song and the edits it
// sends) to fill the 303 step editor, the drum step strips and the length and shuffle displays
// when a pattern is selected.
//
// Left out, with the hosts and menus they serve:
// - the `Port` trait and `with_port`, `reset_view`, `rebuild_song`, `reload`: the plugin's and
//   the web's players; this link drives `RBPlayer.Player` itself, with the native port's
//   answers (`follow_frames` one call, `unapplied` 0, `records` true);
// - `queue_next`, `next_waiting`, `clear_next`, `next_started`, `refuse_next` and the fields
//   they keep: the web page's waiting song (task-354);
// - `set_pattern_unplayed`, `send_unsaved_pattern`, `pattern_rev` and the deferred pattern:
//   Undo and the 303 pattern editor's randomizer;
// - File > New itself (the menu). `load_new` and the template of a new song are here: the app
//   starts on the template, as OpenRB-338 does (a design decision; before it,
//   the silent new empty song of).

import Foundation
import RBEngine
import RBPlayer

/// The devices of the four pattern sections (rows).
public let ROW_DEVICES: [Device] = [.tb303_1, .tb303_2, .tr808, .tr909]

/// What the original's panel sends: a song message of the exe's `sub_423C98` family, without
/// the song and slot bytes.
public enum Msg: Equatable, Sendable, CustomStringConvertible {
    /// Song msg 35 `{id, v}`: 0 song mode, 1 play, 2 record, 3 loop, 4 tempo (BPM * 1000),
    /// 8 locate (ticks), 12 loop start, 16 loop end, 20 shuffle, 21 the Vintage sound model.
    case global(id: UInt8, value: UInt32)
    /// Song msg 41 `[device, sub, data...]`.
    case device(dev: UInt8, sub: UInt8, data: [UInt8])

    /// The message's bytes after the song and slot bytes, as the exe writes them: msg 35 is
    /// `[35, id, value]` with the value a big-endian u32 for the ids 4, 8, 12 and 16 and one
    /// byte for the others; msg 41 is `[41, dev, sub, data...]`.
    public func encode() -> [UInt8] {
        switch self {
        case .global(let id, let value):
            var b: [UInt8] = [35, id]
            if [4, 8, 12, 16].contains(id) {
                b += [UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16),
                      UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
            } else {
                b.append(UInt8(truncatingIfNeeded: value))
            }
            return b
        case .device(let dev, let sub, let data):
            return [41, dev, sub] + data
        }
    }

    public var description: String {
        switch self {
        case .global(let id, let value): return "Global{\(id), \(value)}"
        case .device(let dev, let sub, let data): return "Device{\(dev), \(sub), \(data)}"
        }
    }
}

/// The `{ctrl, v}` sub of a device.
public func param_sub(_ d: Device) -> UInt8? {
    switch d {
    case .tb303_1, .tb303_2: return 40
    case .tr808: return 57
    case .tr909: return 74
    case .delay: return 84
    case .distortion: return 92
    case .compressor: return 102
    case .pcf: return 114
    case .mixer: return nil
    }
}

/// The pattern header message `{p, field, v}` of a pattern device (303 42, 808 59, 909 76); the
/// pattern (44, 61, 78), step byte (45, 62, 79) messages follow at +2 and +3.
func header_sub(_ d: Device) -> UInt8 {
    switch d {
    case .tb303_1, .tb303_2: return 42
    case .tr808: return 59
    default: return 76
    }
}

/// Where a pattern array starts in the device's data block, the pattern length and the step
/// length.
func layout(_ row: Int) -> (Int, Int, Int) {
    switch row {
    case 0, 1: return (12, 98, 6)
    case 2: return (32, 194, 12)
    default: return (33, 194, 12)
    }
}

/// The bytes of a cleared 303 step: note 0, no flags, rest on (`Step303()`).
let CLEAR_303_STEP: [UInt8] = [0, 0, 0, 0, 0, 1]

/// Whether `pattern`, a whole pattern of row `row`, has no step set: every 303 step is
/// cleared, every drum step byte is 0. The length and the shuffle flag do not count.
public func is_empty_pattern(_ row: Int, _ pattern: ArraySlice<UInt8>) -> Bool {
    let (_, _, slen) = layout(row)
    let steps = Array(pattern.dropFirst(2))
    return stride(from: 0, to: steps.count, by: slen).allSatisfy { i in
        let s = steps[i..<min(i + slen, steps.count)]
        return row < 2 ? Array(s) == CLEAR_303_STEP : s.allSatisfy { $0 == 0 }
    }
}

/// `pattern` with its steps emptied (`is_empty_pattern`); the length and the shuffle flag stay.
public func emptied_pattern(_ row: Int, _ pattern: ArraySlice<UInt8>) -> [UInt8] {
    let (_, _, slen) = layout(row)
    var p = Array(pattern)
    for i in stride(from: 2, to: p.count, by: slen) {
        for k in i..<min(i + slen, p.count) {
            p[k] = row < 2 ? CLEAR_303_STEP[k - i] : 0
        }
    }
    return p
}

/// The first empty pattern of row `row` after `from` (0..=31) in `patterns`, the row's 32
/// patterns: on through pattern 31, then from 0. Nil when no other pattern is empty.
public func next_empty_pattern(_ row: Int, _ patterns: [UInt8], _ from: UInt8) -> UInt8? {
    let (_, plen, _) = layout(row)
    return (1..<32).map { UInt8((Int(from) + $0) % 32) }.first { p in
        is_empty_pattern(row, patterns[plen * Int(p)..<plen * Int(p) + plen])
    }
}

/// The index of a control's device and controller: the knobs, faders and switches of the 303s,
/// the 808, the 909 and the effects, and the pattern sections' on/off buttons (controller 0).
public func link_controls() -> [String: (Device, UInt8)] {
    var m: [String: (Device, UInt8)] = [:]
    for (k, d) in [(1, Device.tb303_1), (2, Device.tb303_2)] {
        for (n, c) in [("tune", 2), ("cutoff", 3), ("reso", 4), ("envmod", 5), ("decay", 6),
                       ("accent", 7), ("wave", 8)] as [(String, UInt8)] {
            m["tb303_\(k).\(n)"] = (d, c)
        }
    }
    let tr808: [(String, UInt8)] = [
        ("ac_level", 2), ("bd_level", 3), ("bd_tone", 4), ("bd_decay", 5), ("sd_level", 6),
        ("sd_tone", 7), ("sd_snappy", 8), ("lt_level", 9), ("lt_tuning", 10),
        ("slot3_switch", 11), ("mt_level", 12), ("mt_tuning", 13), ("slot4_switch", 14),
        ("ht_level", 15), ("ht_tuning", 16), ("slot5_switch", 17), ("rs_level", 18),
        ("slot6_switch", 19), ("cp_level", 20), ("slot7_switch", 21), ("cb_level", 22),
        ("cy_level", 23), ("cy_tone", 24), ("cy_decay", 25), ("oh_level", 26),
        ("oh_decay", 27), ("ch_level", 28),
    ]
    for (n, c) in tr808 {
        m["tr808.\(n)"] = (.tr808, c)
    }
    let tr909: [(String, UInt8)] = [
        ("ac_level", 2), ("bd_level", 3), ("bd_tune", 4), ("bd_attack", 5), ("bd_decay", 6),
        ("sd_level", 7), ("sd_tune", 8), ("sd_tone", 9), ("sd_snappy", 10), ("lt_level", 11),
        ("lt_tune", 12), ("lt_decay", 13), ("mt_level", 14), ("mt_tune", 15),
        ("mt_decay", 16), ("ht_level", 17), ("ht_tune", 18), ("ht_decay", 19),
        ("rs_level", 20), ("cp_level", 21), ("hh_level", 22), ("ch_decay", 23),
        ("oh_decay", 24), ("cc_level", 25), ("cc_tune", 26), ("rc_level", 27),
        ("rc_tune", 28), ("flam", 29),
    ]
    for (n, c) in tr909 {
        m["tr909.\(n)"] = (.tr909, c)
    }
    let fx: [(String, Device, UInt8)] = [
        ("delay.on", .delay, 0), ("delay.steps", .delay, 1), ("delay.triplet", .delay, 2),
        ("delay.feedback", .delay, 3), ("delay.pan", .delay, 4),
        ("dist.on", .distortion, 0), ("dist.amount", .distortion, 1),
        ("dist.shape", .distortion, 2),
        ("comp.on", .compressor, 0), ("comp.ratio", .compressor, 1),
        ("comp.threshold", .compressor, 2),
        ("pcf.on", .pcf, 0), ("pcf.freq", .pcf, 1), ("pcf.q", .pcf, 2), ("pcf.amt", .pcf, 3),
        ("pcf.pattern", .pcf, 4), ("pcf.dec", .pcf, 5), ("pcf.mode", .pcf, 6),
    ]
    for (id, d, c) in fx {
        m[id] = (d, c)
    }
    for (r, d) in ROW_DEVICES.enumerated() {
        m["pattern\(r + 1).on"] = (d, 0)
    }
    return m
}

/// The mixer message a control id sends: `global(id)` is msg 145 `{id, v}`, `channel(c, k)` is
/// msg 147 `{c, k, v}`.
public enum MixerTarget: Equatable, Sendable {
    case global(UInt8)
    case channel(UInt8, UInt8)
}

public func mixer_target(_ id: String) -> MixerTarget? {
    switch id {
    case "master.fader": return .global(0)
    case "mixer.comp_id": return .global(1)
    case "mixer.pcf_id": return .global(2)
    default: break
    }
    guard let (sec, name) = split_once(id), sec.hasPrefix("mixer"),
          let n = UInt8(sec.dropFirst("mixer".count)), n >= 1
    else {
        return nil
    }
    let c = n - 1
    let k: UInt8
    switch name {
    case "mute": k = 0
    case "level": k = 1
    case "pan": k = 2
    case "delay": k = 3
    case "dist": k = 4
    default: return nil
    }
    return c < 4 ? .channel(c, k) : nil
}

/// A device's live block, by device: the snapshot's (`Snapshot.live`), or an engine's.
private func block_get(_ b: LiveBlock, _ i: Int) -> UInt8? {
    i < b.count ? b[i] : nil
}

/// The value of every knob of the panel in `engine`, a new empty song as the song constructor
/// made it, by layout id: the values `follow_values` gives the panel for such a song (the
/// devices' live blocks, the mixer's pan and delay send, the shuffle). A drum machine built
/// without samples is a placeholder with no live block, so its knobs are left out.
func new_song_knobs(_ engine: Engine, _ controls: [String: (Device, UInt8)]) -> [String: UInt8] {
    let f = engine.frame
    let d = f.devices
    func live(_ dev: Device, _ c: UInt8) -> UInt8? {
        let block: [UInt8]
        let i: Int
        switch dev {
        case .mixer:
            return nil
        case .tr909:
            block = d.channels[3].live
            i = Tr909Device.internalIndex(Int(c))
        case .tb303_1, .tb303_2, .tr808:
            block = d.channels[Int(dev.id) - 1].live
            i = Int(c)
        case .delay:
            block = d.delay.live
            i = Int(c)
        case .distortion:
            block = d.dist.live
            i = Int(c)
        case .pcf:
            block = d.pcf.live
            i = Int(c)
        case .compressor:
            block = d.comp.live
            i = Int(c)
        }
        return i < block.count ? block[i] : nil
    }
    var knobs: [String: UInt8] = [:]
    for c in controls_of_layout() where c.kind == "knob" {
        let v: UInt8?
        switch mixer_target(c.id) {
        case .channel(let ch, 2)?: v = d.mixer.live.channels[Int(ch)].pan
        case .channel(let ch, 3)?: v = d.mixer.live.channels[Int(ch)].send
        case .some: v = nil
        case nil where c.id == "transport.shuffle": v = f.seq.globals.shuffle
        case nil: v = controls[c.id].flatMap { live($0.0, $0.1) }
        }
        if let v {
            knobs[c.id] = v
        }
    }
    return knobs
}

/// The layout's controls (`crate::layout::controls`).
private func controls_of_layout() -> [Ctl] {
    controls()
}

/// The device parameters the original's save writes for a song in song mode, as the engine
/// last published them: each device's pattern-mode copy, and the mixer's with its live master
/// and channel enables (`Snapshot.saved`, `Snapshot.savedMixer`).
public struct SavedBlocks: Equatable, Sendable {
    /// By device id, indexed as the device's live block (index 0, the mixer, is empty).
    public var blocks: [LiveBlock]
    public var mixer: MixerRow

    /// Controller `c` of device `d` (not the mixer), by controller number.
    public func param(_ d: Device, _ c: UInt8) -> UInt8? {
        let i = d == .tr909 ? Tr909Device.internalIndex(Int(c)) : Int(c)
        return block_get(blocks[Int(d.id)], i)
    }
}

/// The panel's player link.
public final class Link {
    let player: Player
    /// The frames of one engine call: the native port's `follow_frames`.
    let followFrames: UInt64
    let controls: [String: (Device, UInt8)]
    /// The value each knob has in a new empty song (`knob_default`).
    let knob_defaults: [String: UInt8]
    /// The four pattern arrays (32 patterns each), as the engine holds them.
    var patterns_: [[UInt8]]
    /// The pattern each section edits: the selected one.
    var row_pattern: [UInt8] = [0, 0, 0, 0]
    /// The pattern whose steps the model shows, per section.
    var shown: [UInt8?] = [nil, nil, nil, nil]
    var backlog: [Command] = []
    /// The engine's frame count when the last commands were queued.
    var mark: UInt64 = 0
    /// The `mark` whose engine values the panel took last (`follow`).
    var taken = UInt64.max
    /// The panel took engine values this turn: one more frame must show them (`moving`).
    var fresh = false
    /// The messages sent so far, when turned on (non-nil).
    public var log: [Msg]?
    /// The drum samples of the newest song (its mod's), whose startup sound `startup_sound`
    /// plays.
    var kit_: SampleSet?
    /// The generation and revision last published after recording changed the open song.
    var recorded_at: (UInt32, UInt64)?
    /// The first player generation that can be the open song.
    var tracks_from: UInt32 = 0
    /// The open song's latest tracks, initially from its built engine, then from the callback.
    var loaded: [[RBEngine.Event]]
    /// The generation and revision last copied into `loaded`.
    var loaded_at: (UInt32, UInt64)?
    /// The open song's saved blocks while the engine plays it in song mode.
    var saved: SavedBlocks?
    /// The number of lit gain-reduction LEDs `moving` saw last.
    var shown_gr: Int?

    /// A link to a new player with the drum samples `samples`, and the audio half to run in
    /// the callback. The player's current song is a new empty song: the app's startup song. (`new`)
    public static func make(_ tables: Tables, _ samples: SampleSet?) -> (Link, Audio) {
        let (player, audio) = Player.make(tables, samples)
        return (Link(player, audio, samples), audio)
    }

    /// A link to `player`, whose new empty song `audio` holds. (`of`)
    init(_ player: Player, _ audio: Audio, _ samples: SampleSet?) {
        self.player = player
        followFrames = UInt64(audio.callFrames)
        let e = audio.currentSong
        // the new empty song's patterns, as its constructor made them
        patterns_ = e.frame.devices.channels.prefix(4).map { ch in
            var p: [UInt8] = []
            _ = ch.patternsMut { p = $0 }
            return p
        }
        loaded = (0..<trackCount).map { Array(e.frame.seq.events($0)) }
        controls = link_controls()
        knob_defaults = new_song_knobs(e, controls)
        kit_ = samples
    }

    /// The value (0..=127) the knob `id` has in a new empty song, which a double click sets.
    /// Nil for an id that is not a knob, and for a drum machine's knob on a link made without
    /// samples.
    public func knob_default(_ id: String) -> UInt8? {
        knob_defaults[id]
    }

    /// The open song's tracks when recording has changed them since it was opened, else nil.
    public func recorded_tracks() -> [[RBEngine.Event]]? {
        recorded_at == nil ? nil : loaded
    }

    /// The open song's latest known engine tracks.
    public func loaded_tracks() -> [[RBEngine.Event]] {
        loaded
    }

    /// The device parameters Save writes when the engine plays the open song in song mode.
    public func song_mode_blocks() -> SavedBlocks? {
        saved
    }

    /// Whether what the panel shows of the engine can still change by itself, after `sync`:
    /// the song plays, a meter is lit, the gain-reduction LEDs changed, the snapshot does not
    /// show the last commands sent yet, or the panel took the engine's first values since a
    /// send this turn.
    public func moving(_ panel: Panel) -> Bool {
        let mark = self.mark
        let s = player.snapshot()
        let (playing, frames) = (s.playing, s.frames)
        // the compressor's reduction holds its last value in silence: it moves only when it
        // changes
        let gr = gr_lit(panel.gr_byte)
        let gr_moved = shown_gr != gr
        shown_gr = gr
        let fresh = self.fresh
        self.fresh = false
        return playing
            || fresh
            || frames <= mark
            || !backlog.isEmpty
            || panel.meters.values.contains { $0 > 0 }
            || gr_moved
    }

    /// Which copy `recorded_tracks` is (the player's generation and track revision).
    public func recorded_revision() -> (UInt32, UInt64)? {
        recorded_at
    }

    /// The engine's values are taken only from a snapshot with more frames than this.
    public func adopts_after() -> UInt64 {
        mark
    }

    public func player_() -> Player {
        player
    }

    /// The pattern arrays as the link knows them (the song's, with the panel's edits).
    public func patterns() -> [[UInt8]] {
        patterns_
    }

    /// Pattern `p` (0..=31) of row `row`, whole (98 or 194 bytes), as `patterns` holds it.
    public func pattern(_ row: Int, _ p: UInt8) -> ArraySlice<UInt8> {
        let (_, plen, _) = layout(row)
        return patterns_[row][plen * Int(p)..<plen * Int(p) + plen]
    }

    /// Writes `bytes`, a whole pattern of row `row`, into its pattern `p` (0..=31): the panel's
    /// pending events go first, then msg 41 sub 44, 61 or 78 `{p, bytes}`, and the panel shows
    /// the new pattern. False, and no pattern message, when the pattern holds `bytes` already.
    @discardableResult
    public func set_pattern(_ row: Int, _ p: UInt8, _ bytes: [UInt8], _ panel: inout Panel)
        -> Bool
    {
        if !write_mirror(row, p, bytes, &panel) {
            return false
        }
        push_pattern(row, p)
        flush_marked()
        return true
    }

    /// The panel's pending events go first, then `bytes` into the mirror's pattern `p` of row
    /// `row`, and the panel shows it; false when it held `bytes` already.
    func write_mirror(_ row: Int, _ p: UInt8, _ bytes: [UInt8], _ panel: inout Panel) -> Bool {
        forward(&panel)
        if Array(pattern(row, p)) == bytes {
            return false
        }
        let (_, plen, _) = layout(row)
        patterns_[row].replaceSubrange(plen * Int(p)..<plen * Int(p) + plen, with: bytes)
        // the row's lengths, shuffle flags and steps are filled again
        shown[row] = nil
        fill_views(&panel)
        return true
    }

    /// Queues msg 41 sub 44, 61 or 78 `{p, bytes}` with the mirror's pattern `p` of row `row`.
    func push_pattern(_ row: Int, _ p: UInt8) {
        let d = ROW_DEVICES[row]
        push(.device(dev: d.id, sub: header_sub(d) + 2, data: [p] + pattern(row, p)))
    }

    // ---- loading ----------------------------------------------------------------------------

    /// Opens `song`: builds it and queues it as the newest song, and resets the panel to its
    /// values (the data blocks as the pattern mode shows them). A song that is playing is
    /// stopped first: the new song is current at once, stopped, and starts when Play is
    /// pressed. The song's own drum samples are `samples`. A song the node pool refuses is not
    /// opened: the current song, the panel and the kit stay as they were.
    public func load(_ song: Song, _ samples: SampleSet?, _ panel: inout Panel)
        throws(LoadRefused)
    {
        let engine = try player.build(song, samples: samples)
        queue_song(engine, samples, &panel)
        show_song(song, &panel)
    }

    /// A new song: the song constructor's empty song with the template's four patterns in A1
    /// (Template.swift, task-288), queued as `load` queues a song: the open song stops, the
    /// panel is new and takes the engine's values at the next snapshot. The app starts on it.
    /// (`load_new`)
    public func load_new(_ samples: SampleSet?, _ panel: inout Panel) {
        let engine = player.buildNew(samples: samples)
        template_apply(engine)
        let patterns = engine.frame.devices.channels.prefix(4).map { ch in
            var p: [UInt8] = []
            _ = ch.patternsMut { p = $0 }
            return p
        }
        // the old song's pending panel events are forwarded first, into the old mirror
        queue_song(engine, samples, &panel)
        patterns_ = patterns
        row_pattern = [0, 0, 0, 0]
        shown = [nil, nil, nil, nil]
        panel = Panel()
        fill_views(&panel)
        flush_marked()
    }

    /// The panel made new with `song`'s values and pattern arrays, as `load` shows a song the
    /// player has.
    func show_song(_ song: Song, _ panel: inout Panel) {
        let g = song.globals
        panel = Panel()
        panel.transport.tempo = Int(g.tempo)
        panel.transport.song_mode = g.songMode != 0
        panel.transport.looping = g.loopOn != 0
        panel.transport.loop_start = Int(g.loopStart)
        panel.transport.loop_end = Int(g.loopEnd)
        panel.adopt("transport.shuffle", Int(g.shuffle))
        panel.vintage = g.isVintage
        let payloads = Device.all.map { song.devicePayload($0) }
        for (r, d) in ROW_DEVICES.enumerated() {
            let payload = payloads[Int(d.id)]
            let (base, plen, _) = layout(r)
            patterns_[r] = Array(payload[base..<base + 32 * plen])
            // a song file may hold a selection past 31; the arrays have 32 patterns
            let sel = min(payload[1], 31)
            row_pattern[r] = sel
            panel.rows[r].pattern = sel
            panel.rows[r].bank = sel / 8
        }
        shown = [nil, nil, nil, nil]
        for (id, (d, c)) in controls {
            panel.adopt(id, Int(payloads[Int(d.id)][Int(c)]))
        }
        let m = payloads[Int(Device.mixer.id)]
        panel.adopt("master.fader", Int(m[0]))
        panel.adopt("mixer.comp_id", Int(m[1]))
        panel.adopt("mixer.pcf_id", Int(m[2]))
        for c in 0..<4 {
            for (k, name) in ["mute", "level", "pan", "delay", "dist"].enumerated() {
                panel.adopt("mixer\(c + 1).\(name)", Int(m[5 + 6 * c + k]))
            }
        }
        fill_views(&panel)
        flush_marked()
    }

    /// The open song's drum samples (its mod's).
    public func kit() -> SampleSet? {
        kit_
    }

    /// Queues `engine` as the newest song after a Stop, and forgets the old song's recording.
    func queue_song(_ engine: Engine, _ samples: SampleSet?, _ panel: inout Panel) {
        // what the panel did before is sent first (the panel is replaced after)
        forward(&panel)
        kit_ = samples
        loaded = (0..<trackCount).map { Array(engine.frame.seq.events($0)) }
        loaded_at = nil
        // the open song stops first: the new song then becomes current at once, at its start,
        // stopped, instead of waiting as the pending song behind a playing one
        backlog.append(.stop)
        backlog.append(.load(engine))
        recorded_at = nil
        saved = nil
        // Every Load queued here becomes current at once (the Stop before it), so each raises
        // the player's generation by exactly one; a pending song would break `tracks_from`.
        assert(!player.snapshot().pending, "a load waits behind a playing song")
        tracks_from = max(tracks_from, player.snapshot().generation) + 1
    }

    /// The Mods menu's mod change of the open song (song msg 19): the pending panel events go
    /// first, then the drum machines of the newest song take `samples` (`Player.setMod`).
    public func set_mod(_ samples: SampleSet, _ panel: inout Panel) {
        forward(&panel)
        kit_ = samples
        if let c = player.setMod(samples) {
            // a full queue: the change waits in the backlog, behind what is queued
            backlog.append(c)
        }
        flush_marked()
    }

    /// Top-level msg 58 with the newest song's mod: the preview player plays its startup sound.
    /// Nothing without drum samples.
    public func startup_sound() {
        guard let kit = kit_ else {
            return
        }
        // behind what waits in the backlog
        backlog.append(.preview(Preview(kit.get(startupSampleID))))
        flush()
    }

    /// Fills the model's pattern views from the pattern arrays: the 303s' steps, the lengths
    /// and shuffle flags, and the drum step strips of a section whose selected pattern changed.
    func fill_views(_ panel: inout Panel) {
        for r in 0..<4 {
            let (_, plen, slen) = layout(r)
            let pat = patterns_[r]
            if shown[r] == nil {
                for p in 0..<32 {
                    let h = p * plen
                    panel.rows[r].shuffle[p] = pat[h] != 0
                    panel.rows[r].len[p] = pat[h + 1]
                    if r < 2 {
                        for s in 0..<16 {
                            let b = h + 2 + slen * s
                            var st = Step303()
                            st.note = pat[b]
                            st.slide = pat[b + 1] != 0
                            st.accent = pat[b + 2] != 0
                            st.up = pat[b + 3] != 0
                            st.down = pat[b + 4] != 0
                            st.rest = pat[b + 5] != 0
                            panel.synth[r].patterns[p][s] = st
                        }
                    }
                }
            }
            let sel = panel.rows[r].pattern
            if shown[r] != sel {
                shown[r] = sel
                row_pattern[r] = sel
                let h = Int(sel) * plen
                // only the drum rows have 12-byte steps; a 303 pattern is 98 bytes and the last
                // pattern (31) would run past the array
                if r >= 2 {
                    for s in 0..<16 {
                        for i in 0..<12 {
                            let b = pat[h + 2 + slen * s + i]
                            if r == 2 {
                                panel.steps808[i][s] = b != 0
                            } else {
                                panel.steps909[i][s] = b
                            }
                        }
                    }
                }
            }
        }
    }

    // ---- out --------------------------------------------------------------------------------

    /// The message(s) the original sends for a model event; updates the pattern arrays for
    /// the edits.
    public func messages(_ e: Event) -> [Msg] {
        func dev(_ d: Device, _ sub: UInt8, _ data: [UInt8]) -> Msg {
            .device(dev: d.id, sub: sub, data: data)
        }
        switch e {
        case .press(let id):
            switch id {
            case "transport.play": return [.global(id: 1, value: 1)]
            case "transport.stop": return [.global(id: 1, value: 0)]
            default: return []
            }
        case .pattern(let row, let pattern):
            row_pattern[row] = pattern
            let d = ROW_DEVICES[row]
            return [dev(d, param_sub(d)!, [1, pattern])]
        case .set(let id, let value):
            return set_messages(id, value)
        case .step808(let instrument, let step, let on):
            return drum_step(2, step, instrument, on ? 1 : 0)
        case .step909(let instrument, let step, let value):
            return drum_step(3, step, instrument, value)
        case .step303(let synth, let pattern, let step, let field, let value):
            let (_, plen, slen) = layout(synth)
            patterns_[synth][plen * Int(pattern) + 2 + slen * step + Int(field)] = value
            return [dev(ROW_DEVICES[synth], header_sub(ROW_DEVICES[synth]) + 3,
                        [pattern, UInt8(step), field, value])]
        case .clear303(let synth, let pattern):
            let (_, plen, _) = layout(synth)
            let at = plen * Int(pattern)
            let bytes = emptied_pattern(synth, patterns_[synth][at..<at + plen])
            patterns_[synth].replaceSubrange(at..<at + plen, with: bytes)
            return [dev(ROW_DEVICES[synth], header_sub(ROW_DEVICES[synth]) + 2, [pattern] + bytes)]
        }
    }

    func drum_step(_ row: Int, _ step: Int, _ inst: Int, _ value: UInt8) -> [Msg] {
        let p = row_pattern[row]
        let (_, plen, slen) = layout(row)
        patterns_[row][plen * Int(p) + 2 + slen * step + inst] = value
        let d = ROW_DEVICES[row]
        return [.device(dev: d.id, sub: header_sub(d) + 3,
                        data: [p, UInt8(step), UInt8(inst), value])]
    }

    func set_messages(_ id: String, _ value: Int) -> [Msg] {
        // Rust's `value as u32` and `value as u8`: the low bits
        let v32 = UInt32(truncatingIfNeeded: value)
        let v8 = UInt8(truncatingIfNeeded: value)
        func global(_ id: UInt8) -> [Msg] {
            [.global(id: id, value: v32)]
        }
        switch id {
        case "transport.mode": return global(0)
        case "transport.record": return global(2)
        case "transport.loop": return global(3)
        case "transport.tempo": return global(4)
        case "transport.position", "transport.bar": return global(8)
        case "transport.loop_start": return global(12)
        case "transport.loop_end": return global(16)
        case "transport.shuffle": return global(20)
        case "song.vintage": return global(21)
        default: break
        }
        if let t = mixer_target(id) {
            switch t {
            case .global(let i):
                return [.device(dev: Device.mixer.id, sub: 145, data: [i, v8])]
            case .channel(let c, let k):
                return [.device(dev: Device.mixer.id, sub: 147, data: [c, k, v8])]
            }
        }
        // the pattern section's Shuffle and Steps: the pattern header `{p, field, v}`
        if let (sec, name) = split_once(id), sec.hasPrefix("pattern"),
           let n = Int(sec.dropFirst("pattern".count)), n >= 1, n - 1 < 4
        {
            let r = n - 1
            let field: UInt8?
            switch name {
            case "shuffle": field = 0
            case "steps": field = 1
            default: field = nil
            }
            if let field {
                let p = row_pattern[r]
                let (_, plen, _) = layout(r)
                patterns_[r][plen * Int(p) + Int(field)] = v8
                let d = ROW_DEVICES[r]
                return [.device(dev: d.id, sub: header_sub(d), data: [p, field, v8])]
            }
        }
        if let (d, c) = controls[id] {
            return [.device(dev: d.id, sub: param_sub(d)!, data: [c, v8])]
        }
        return []
    }

    /// The player's command for a message.
    public static func command(_ m: Msg) -> Command? {
        switch m {
        case .global(let id, let value):
            switch id {
            case 0: return .songMode(value != 0)
            case 1 where value != 0: return .play
            case 1: return .stop
            case 2: return .record(value != 0)
            case 3: return .loopOn(value != 0)
            case 4: return .tempo(value)
            case 8: return .locate(value)
            case 12: return .loopStart(value)
            case 16: return .loopEnd(value)
            case 20: return .shuffle(UInt8(truncatingIfNeeded: value))
            case 21: return .vintage(value != 0)
            default: return nil
            }
        case .device(let dev, let sub, let data):
            guard let d = Device.fromId(dev) else {
                return nil
            }
            func b(_ i: Int) -> UInt8? {
                i < data.count ? data[i] : nil
            }
            if sub == param_sub(d) {
                guard let c = b(0), let v = b(1) else { return nil }
                return .deviceParam(device: d, ctrl: c, value: v)
            }
            let pattern_device = d.id >= 1 && d.id <= 4
            switch (d, sub) {
            case (.mixer, 145):
                guard let i = b(0), let v = b(1) else { return nil }
                return .mixerGlobal(id: i, value: v)
            case (.mixer, 147):
                guard let c = b(0), let k = b(1), let v = b(2) else { return nil }
                return .mixerChannel(channel: c, field: k, value: v)
            case _ where pattern_device && sub == header_sub(d):
                guard let p = b(0), let f = b(1), let v = b(2) else { return nil }
                return .patternField(device: d, pattern: p, field: f, value: v)
            case _ where pattern_device && sub == header_sub(d) + 2:
                guard let p = b(0) else { return nil }
                return .pattern(device: d, pattern: p, bytes: Array(data[1...]))
            case _ where pattern_device && sub == header_sub(d) + 3:
                guard let p = b(0), let s = b(1), let f = b(2), let v = b(3) else { return nil }
                return .stepField(device: d, pattern: p, step: s, field: f, value: v)
            default:
                return nil
            }
        }
    }

    func flush() {
        while !backlog.isEmpty {
            let c = backlog.removeFirst()
            if let c = player.send(c) {
                backlog.insert(c, at: 0)
                break
            }
        }
    }

    /// Sends the panel's pending events to the player.
    public func forward(_ panel: inout Panel) {
        let events = panel.events
        panel.events = []
        if events.isEmpty && backlog.isEmpty {
            return
        }
        for e in events {
            for m in messages(e) {
                push(m)
            }
        }
        flush_marked()
    }

    /// Queues the player's command for `m` behind the backlog and logs `m`.
    func push(_ m: Msg) {
        if let c = Link.command(m) {
            backlog.append(c)
        }
        log?.append(m)
    }

    /// Sends player commands that do not come from the panel the way the panel's own go: the
    /// panel takes the engine's values only from a snapshot that can show them.
    public func send(_ commands: [Command]) {
        backlog += commands
        flush_marked()
    }

    /// Flushes the backlog and sets `mark` to the first snapshot that can show the commands:
    /// the call that has already started when they are pushed does not drain them, so the
    /// snapshot after the next call is the first (`frames` of the snapshot read before the
    /// push, plus one call).
    func flush_marked() {
        let before = player.snapshot().frames
        flush()
        mark = before + followFrames
    }

    // ---- in ---------------------------------------------------------------------------------

    /// Refreshes the open song's tracks from the latest callback publication.
    public func refresh_tracks() {
        // the copy only when the tracks changed (`Player.tracksStamp`): a whole pool each
        // frame would allocate on the main thread at the display's rate
        let at = player.tracksStamp()
        if at.generation >= tracks_from && (loaded_at.map { $0 != at } ?? true) {
            let t = player.tracks()
            let at = (t.generation, t.revision)
            loaded = (0..<trackCount).map { Array(t.events.list($0)) }
            loaded_at = at
            if t.merges > 0 {
                recorded_at = at
            }
        }
    }

    /// Takes the engine's state into the panel.
    public func follow(_ panel: inout Panel) {
        let s = player.snapshot()
        refresh_tracks()
        // the meters and the running lights follow every call; the meters keep the engine's
        // byte, which the skin maps (`meter_state`)
        for c in 0..<4 {
            panel.meters["mixer\(c + 1).meter"] = s.channelMeter(c)
        }
        panel.meters["master.meter_l"] = s.masterMeters.0
        panel.meters["master.meter_r"] = s.masterMeters.1
        func live(_ d: Device, _ i: Int) -> UInt8? {
            block_get(s.live(d), i)
        }
        for (id, d, i) in [("delay.meter", Device.delay, 5), ("dist.meter", .distortion, 3),
                           ("pcf.meter", .pcf, 7), ("comp.meter", .compressor, 4)] {
            panel.meters[id] = live(d, i) ?? 0
        }
        // the compressor's gain byte, which the gain-reduction LEDs show (`gr_lit`)
        panel.gr_byte = live(.compressor, 3) ?? 0
        // a section whose pattern gate is closed lights no step
        func step(_ d: Device, _ i: Int) -> Int? {
            live(d, i).flatMap { b in
                s.playing && b < 16 && !s.gateClosed(Int(d.id) - 1) ? Int(b) : nil
            }
        }
        panel.playing_step303 = [step(.tb303_1, 9), step(.tb303_2, 9)]
        panel.playing_step808 = step(.tr808, 29)
        panel.playing_step909 = step(.tr909, 30)

        // the values only from a call that ran the commands sent, and not of a waiting song
        if s.frames > mark && !s.pending {
            follow_values(&panel, s)
            // the first values after the commands sent: drawn once more with them
            if taken != mark {
                taken = mark
                fresh = true
            }
        }
        fill_views(&panel)
    }

    func follow_values(_ panel: inout Panel, _ s: Snapshot) {
        func live(_ d: Device, _ i: Int) -> UInt8? {
            block_get(s.live(d), i)
        }
        panel.transport.position = Int(s.tick)
        panel.transport.playing = s.playing
        panel.transport.song_mode = s.songMode
        panel.transport.looping = s.loopOn
        panel.transport.loop_start = Int(s.loopStart)
        panel.transport.loop_end = Int(s.loopEnd)
        panel.transport.tempo = Int(s.tempo)
        // record: the engine's byte (the song end turns it off, 0x1001F48C)
        panel.transport.recording = s.recording && panel.transport.song_mode
        panel.adopt("transport.shuffle", Int(s.shuffle))
        panel.vintage = s.vintage
        saved = s.songMode
            ? SavedBlocks(blocks: Device.all.map { s.saved($0) }, mixer: s.savedMixer) : nil
        for (id, (d, c)) in controls {
            let i = d == .tr909 ? Tr909Device.internalIndex(Int(c)) : Int(c)
            if let v = live(d, i) {
                panel.adopt(id, Int(v))
            }
        }
        for (r, d) in ROW_DEVICES.enumerated() {
            if let p = live(d, 1) {
                panel.adopt_pattern(r, min(p, 31))
                row_pattern[r] = panel.rows[r].pattern
            }
        }
        let m = s.mixer
        panel.adopt("master.fader", Int(m.master))
        panel.adopt("mixer.comp_id", Int(m.compId))
        panel.adopt("mixer.pcf_id", Int(m.pcfId))
        for c in 0..<4 {
            let ch = m.channel(c)
            let n = c + 1
            panel.adopt("mixer\(n).mute", Int(ch.enabled))
            panel.adopt("mixer\(n).level", Int(ch.level))
            panel.adopt("mixer\(n).pan", Int(ch.pan))
            panel.adopt("mixer\(n).delay", Int(ch.send))
            panel.adopt("mixer\(n).dist", Int(ch.dist))
        }
    }

    /// One turn of the UI loop: sends what the panel did, then takes what the engine did.
    public func sync(_ panel: inout Panel) {
        forward(&panel)
        if !backlog.isEmpty {
            flush_marked()
        }
        player.collectGarbage()
        follow(&panel)
    }
}

extension Link: ControllerLink {}
