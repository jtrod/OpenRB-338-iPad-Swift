// the panel's device messages through the player against the original
// DLL. Follows crates/orb-player/tests/live_messages.rs (Rust task-055, task-057, task-069,
// task-072, task-076), with its rbhost hashes.
//
// A scripted session over the corpus song `full_mix`: pattern mode, play, then every kind of
// device message the panel sends (the knobs and switches of the 303s, the 808, the 909 and the
// effects, the mixer's 145 and 147, the pattern header, step, whole-pattern and whole-step
// edits of all three pattern devices), a switch to song mode while playing with more knob and
// mixer messages there, stop and play again. The player renders it in 1024-frame calls with
// each call's commands sent before the call; rbhost (the Rust repo's `tools/rbhost`, `--live`)
// ran the same messages through `ReBirth.dll`, written to the port before the same calls, and
// its WAV's sha256 is `rbhost`. The player's WAV must have that hash: the messages do here what
// they do in the original, byte for byte.
//
// To redo the comparison: `OPENRB_LIVE_OUT=DIR swift test --filter LiveMessages` writes
// `DIR/NAME.rblv` (a session as raw messages) and `DIR/NAME.wav` per session (and
// `DIR/NAME.tracks` for the recording sessions), for rbhost as the Rust file describes.
//
// The recording sessions (task-057) record in song mode and also compare the tracks: song msg
// 22 queries (`Ev.tracks`) of all nine tracks at two calls, whose msg 37 replies rbhost wrote
// with `--live-replies FILE`; the payloads must equal the player's tracks byte for byte.
//
// The mod-change sessions (task-076, the Rust repo's `docs/rbm.md` section 14.4) play a drum
// song and switch its mod with song msg 19 mid-song, `Player.setMod` here. They need the shipped
// mods PBE2.rbm, Orbit2.rbm, Metallicon.rbm and MSM2.rbm in the folder `OPENRB_MOD_DIR` names (a
// mod that is not recrypted is read with the `RB20FUL.DAT` that `OPENRB_RB20FUL` names); without
// them they are skipped. Rust reads the recrypted mods `orb-testkit` makes from the CD image.

import CryptoKit
import Foundation
import Testing
@testable import RBEngine
@testable import RBMod
@testable import RBPlayer
import RBTestKit

/// The sha256 of rbhost's WAV of `session` (`ReBirth.dll` 2.01, 2026-10-27). (`RBHOST`)
private let rbhost = "960e1218589577b8841ac65e77764d4950ad6614b4ce692c3cf04e392559071d"

/// The sha256 of rbhost's WAV of `pcfSession` (2026-10-27). (`RBHOST_PCF`)
private let rbhostPcf = "4a50f82aacd9b7eaf98965197b93ad0a86437362e919484ae1c7f0a2a256172c"

/// The sha256 of rbhost's WAV of `pcf303Session` (task-072, 2026-10-27). (`RBHOST_PCF_303`)
private let rbhostPcf303 = "7e57e65c1cf82e28d1a47ac00d57607c5b440a2ee8423ed19382e1018dca4913"

/// The engine calls of `pcf303Session`. (`PCF_303_CALLS`)
private let pcf303Calls: UInt32 = 460

/// The engine calls of the session. (`CALLS`)
private let calls: UInt32 = 600

/// The `{ctrl, v}` sub of a device. (`param_sub`)
private func paramSub(_ d: Device) -> UInt8 {
    switch d {
    case .tb303_1, .tb303_2: 40
    case .tr808: 57
    case .tr909: 74
    case .delay: 84
    case .distortion: 92
    case .compressor: 102
    case .pcf: 114
    case .mixer: preconditionFailure("unreachable")
    }
}

/// The first pattern sub of a pattern device (the header field message); the others follow it.
/// (`pattern_sub`)
private func patternSub(_ d: Device) -> UInt8 {
    switch d {
    case .tb303_1, .tb303_2: 42
    case .tr808: 59
    case .tr909: 76
    default: preconditionFailure("unreachable")
    }
}

/// The song message the exe would send for `c` (the slot byte is rbhost's to fill). (`raw`)
private func raw(_ c: Command) -> [UInt8] {
    func dev(_ d: Device, _ sub: UInt8, _ payload: [UInt8]) -> [UInt8] {
        [78, 0, 41, d.id, sub] + payload
    }
    switch c {
    case .songMode(let on): return [78, 0, 35, 0, on ? 1 : 0]
    case .play: return [78, 0, 35, 1, 1]
    case .stop: return [78, 0, 35, 1, 0]
    case .record(let on): return [78, 0, 35, 2, on ? 1 : 0]
    case .loopOn(let on): return [78, 0, 35, 3, on ? 1 : 0]
    case .locate(let t): return global32(8, t)
    case .loopStart(let t): return global32(12, t)
    case .loopEnd(let t): return global32(16, t)
    case .deviceParam(let device, let ctrl, let value):
        return dev(device, paramSub(device), [ctrl, value])
    case .mixerGlobal(let id, let value):
        return dev(.mixer, 145, [id, value])
    case .mixerChannel(let channel, let field, let value):
        return dev(.mixer, 147, [channel, field, value])
    case .patternField(let device, let pattern, let field, let value):
        return dev(device, patternSub(device), [pattern, field, value])
    case .patternHeader(let device, let pattern, let header):
        return dev(device, patternSub(device) + 1, [pattern, header.0, header.1])
    case .pattern(let device, let pattern, let bytes):
        return dev(device, patternSub(device) + 2, [pattern] + bytes)
    case .stepField(let device, let pattern, let step, let field, let value):
        return dev(device, patternSub(device) + 3, [pattern, step, field, value])
    case .step(let device, let pattern, let step, let bytes):
        let n = device == .tb303_1 || device == .tb303_2 ? 6 : 12
        let all = withUnsafeBytes(of: bytes) { Array($0) }
        return dev(device, patternSub(device) + 4, [pattern, step] + all[..<n])
    default:
        preconditionFailure("not in the session")
    }
}

/// Song msg 35 with a u32 value (ids 4, 8, 12, 16), big-endian. (`global32`)
private func global32(_ id: UInt8, _ v: UInt32) -> [UInt8] {
    [78, 0, 35, id] + be32(v)
}

/// `v` big-endian.
private func be32(_ v: UInt32) -> [UInt8] {
    [
        UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16),
        UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v),
    ]
}

/// `v` little-endian.
private func le32(_ v: UInt32) -> [UInt8] {
    [
        UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8),
        UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 24),
    ]
}

private func param(_ device: Device, _ ctrl: UInt8, _ value: UInt8) -> Command {
    .deviceParam(device: device, ctrl: ctrl, value: value)
}

private func stepField(
    _ device: Device, _ pattern: UInt8, _ step: UInt8, _ field: UInt8, _ value: UInt8
) -> Command {
    .stepField(device: device, pattern: pattern, step: step, field: field, value: value)
}

/// `s` sorted by call, the order within a call kept (Rust's stable `sort_by_key`).
private func byCall<T>(_ s: [(UInt32, T)]) -> [(UInt32, T)] {
    s.enumerated()
        .sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }
        .map(\.element)
}

/// A whole step's bytes from the first `b.count` bytes, the rest zero.
private func stepBytes(_ b: [UInt8]) -> StepBytes {
    var t: StepBytes = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    withUnsafeMutableBytes(of: &t) { p in
        for (i, x) in b.enumerated() {
            p[i] = x
        }
    }
    return t
}

/// The session: (call, command), in call order. (`session`)
private func session(_ pat: [UInt8]) -> [(UInt32, Command)] {
    let (p1, p2, p8, p9) = (pat[0], pat[1], pat[2], pat[3])
    var s: [(UInt32, Command)] = [(0, .songMode(false)), (0, .play)]
    func at(_ call: UInt32, _ c: Command) { s.append((call, c)) }
    // the 303s' knobs and switches, the extra byte 10 and the ignored 9
    at(20, param(.tb303_1, 3, 100))
    at(20, param(.tb303_1, 4, 120))
    at(21, param(.tb303_1, 6, 30))
    at(22, param(.tb303_1, 8, 1))
    at(23, param(.tb303_1, 10, 5))
    at(23, param(.tb303_1, 9, 3))
    at(24, param(.tb303_2, 2, 80))
    at(24, param(.tb303_2, 7, 127))
    // the 303 step editor on the playing pattern: notes, rest off, accent, slide, up, down
    for st in UInt8(0)..<8 {
        let c = 30 + UInt32(st)
        at(c, stepField(.tb303_1, p1, st, 0, (st * 5) % 13))
        at(c, stepField(.tb303_1, p1, st, 5, st % 3 / 2))
        at(c, stepField(.tb303_1, p1, st, 2, st % 2))
        at(c, stepField(.tb303_1, p1, st, 1, st % 4 == 1 ? 1 : 0))
        at(c, stepField(.tb303_1, p1, st, 3, st == 6 ? 1 : 0))
        at(c, stepField(.tb303_1, p1, st, 4, st == 7 ? 1 : 0))
    }
    // the pattern section: length and shuffle of 303-2's pattern
    at(50, .patternField(device: .tb303_2, pattern: p2, field: 1, value: 8))
    at(51, .patternField(device: .tb303_2, pattern: p2, field: 0, value: 1))
    // the 808: knobs, the selector switches, steps, a whole pattern
    at(60, param(.tr808, 3, 127))
    at(60, param(.tr808, 4, 20))
    at(61, param(.tr808, 19, 1))
    at(61, param(.tr808, 30, 9))
    for st: UInt8 in [0, 4, 8, 12] {
        at(62, stepField(.tr808, p8, st, 1, 1))
        at(63, stepField(.tr808, p8, st + 2, 11, 1))
    }
    at(64, stepField(.tr808, p8, 6, 0, 1))
    var pat808 = [UInt8](repeating: 0, count: 194)
    pat808[1] = 16
    for st in 0..<16 {
        pat808[2 + 12 * st + 1] = st % 4 == 0 ? 1 : 0
        pat808[2 + 12 * st + 2] = st % 8 == 4 ? 1 : 0
        pat808[2 + 12 * st + 11] = st % 2 == 1 ? 1 : 0
    }
    at(150, .pattern(device: .tr808, pattern: p8, bytes: pat808))
    // the 909: the permuted levels 20..22, flam, the extra byte 31; steps with flam; a step; a
    // header
    at(80, param(.tr909, 20, 120))
    at(80, param(.tr909, 21, 30))
    at(80, param(.tr909, 22, 60))
    at(81, param(.tr909, 29, 10))
    at(81, param(.tr909, 31, 7))
    for st: UInt8 in [0, 3, 6, 10] {
        at(82, stepField(.tr909, p9, st, 1, 2))
        at(83, stepField(.tr909, p9, st + 1, 2, 3))
        at(84, stepField(.tr909, p9, st + 2, 8, 1))
    }
    var st909 = [UInt8](repeating: 0, count: 12)
    st909[0] = 2
    st909[7] = 1
    st909[9] = 3
    at(85, .step(device: .tr909, pattern: p9, step: 14, bytes: stepBytes(st909)))
    at(86, .patternHeader(device: .tr909, pattern: p9, header: (1, 15)))
    // the effects
    at(100, param(.delay, 0, 1))
    at(100, param(.delay, 1, 5))
    at(101, param(.delay, 2, 0))
    at(101, param(.delay, 3, 100))
    at(102, param(.delay, 4, 20))
    at(102, param(.delay, 5, 99))
    at(103, param(.distortion, 0, 1))
    at(103, param(.distortion, 1, 110))
    at(104, param(.distortion, 2, 90))
    at(105, param(.pcf, 0, 1))
    at(105, param(.pcf, 1, 40))
    at(106, param(.pcf, 2, 100))
    at(106, param(.pcf, 4, 30))
    at(107, param(.pcf, 6, 0))
    at(108, param(.compressor, 0, 1))
    at(108, param(.compressor, 1, 120))
    at(109, param(.compressor, 2, 20))
    // the mixer: master, routing, a mute and back, levels, pans, sends, dist
    at(120, .mixerGlobal(id: 0, value: 90))
    at(121, .mixerGlobal(id: 2, value: 1))
    at(122, .mixerGlobal(id: 1, value: 3))
    at(123, .mixerGlobal(id: 3, value: 9))
    func ch(_ channel: UInt8, _ field: UInt8, _ value: UInt8) -> Command {
        .mixerChannel(channel: channel, field: field, value: value)
    }
    at(124, ch(3, 0, 0))
    at(124, ch(0, 4, 1))
    at(125, ch(1, 1, 60))
    at(125, ch(1, 2, 0))
    at(126, ch(2, 3, 90))
    at(126, ch(0, 5, 9))
    at(140, ch(3, 0, 1))
    at(141, ch(3, 2, 127))
    // 303-2: a whole pattern (as Clear sends it), a whole step, both header bytes
    var clear = [UInt8](repeating: 0, count: 98)
    clear[1] = 16
    for st in 0..<16 {
        clear[2 + 6 * st + 5] = 1
    }
    at(200, .pattern(device: .tb303_2, pattern: p2, bytes: clear))
    at(201, .step(device: .tb303_2, pattern: p2, step: 0, bytes: stepBytes([7, 0, 1, 0, 0, 0])))
    at(201, .step(device: .tb303_2, pattern: p2, step: 4, bytes: stepBytes([3, 1, 0, 1, 0, 0])))
    at(202, .patternHeader(device: .tb303_2, pattern: p2, header: (0, 6)))
    // song mode while playing (record off), knobs and the mixer there
    at(300, .songMode(true))
    at(310, param(.tb303_1, 3, 10))
    at(311, ch(1, 1, 127))
    at(312, .mixerGlobal(id: 0, value: 70))
    at(313, param(.tr909, 3, 50))
    at(410, param(.tb303_1, 5, 127))
    // stop and play again, a step edit after it
    at(450, .stop)
    at(470, .play)
    at(500, stepField(.tb303_1, p1, 2, 0, 12))
    // in call order, the order within a call kept
    return byCall(s)
}

/// task-069: the PCF's wave set to a stepping pattern in pattern mode, then song mode and back
/// to pattern mode while playing. The song's wave 64 (resolution 0) takes the step from the
/// stale stack slot in song mode, which on the 909's channel holds the 909 audio's return
/// address 0x1002B8B4; whether the first block back on wave 30 (call 400) is a new step depends
/// on it. (`pcf_session`)
private func pcfSession() -> [(UInt32, Command)] {
    [
        (0, .songMode(false)),
        (0, .play),
        (106, param(.pcf, 4, 30)),
        (300, .songMode(true)),
        (400, .songMode(false)),
        (450, .stop),
        (470, .play),
    ]
}

/// task-072: the PCF on the 303 channels with wave 108 (resolution 0, length 32, every step a
/// velocity), so every block's step is the stale stack slot `var_1C` modulo 32 and each change
/// of the word there retriggers. The word is what the code before the PCF left at that stack
/// address in the block (the render call's lock, the mixer update's compressor id, the clock's
/// tempo, a compressor on channel 0) or in the block before (the 909 audio's return address, the
/// delay's output pointer, a compressor on channel 3); the session goes through each of them.
/// (`pcf_303_session`)
private func pcf303Session() -> [(UInt32, Command)] {
    func global(_ id: UInt8, _ value: UInt8) -> Command { .mixerGlobal(id: id, value: value) }
    return [
        (0, .songMode(false)),
        (0, .play),
        (0, param(.pcf, 4, 108)),
        // the PCF on 303-1, the compressor on the master, the delay on
        (0, global(2, 1)),
        (60, param(.delay, 0, 0)),
        // the compressor on channel 0 and the PCF after it, on 303-2
        (100, global(1, 2)),
        (100, global(2, 2)),
        (140, param(.compressor, 0, 0)),
        (180, param(.delay, 0, 1)),
        (220, .stop),
        (260, .play),
        // the compressor on the 909's channel, after the 909 audio, with the delay off
        (300, param(.compressor, 0, 1)),
        (300, global(1, 5)),
        (300, param(.delay, 0, 0)),
        // back on 303-1, a real wave, then the junk wave again
        (340, global(2, 1)),
        (360, param(.pcf, 4, 30)),
        (380, param(.pcf, 4, 108)),
        (420, .stop),
    ]
}

/// Whether `c` is a Record command.
private func isRecord(_ c: Command) -> Bool {
    if case .record = c { return true }
    return false
}

/// task-057: recording. Song mode over a two-bar loop with record on while playing: knobs,
/// switches, a 303 pattern change and an 808 on/off (both rounded up to the bar), the mixer's
/// level and PCF routing, the effects; through a loop wrap (which merges) to record off
/// mid-pass, just after a pattern change that the merge loses (OB-18); later, record on while
/// stopped (rounded down), a locate forward with record on (applies instead of chasing), play,
/// more knobs and record off; then the loop off. `record` false leaves out the Record
/// commands: the control, which must render otherwise. (`record_session`)
private func recordSession(_ pat303: UInt8, _ record: Bool) -> [(UInt32, Command)] {
    func ch(_ channel: UInt8, _ field: UInt8, _ value: UInt8) -> Command {
        .mixerChannel(channel: channel, field: field, value: value)
    }
    var s: [(UInt32, Command)] = [
        (0, .songMode(true)),
        (0, .loopStart(0)),
        (0, .loopEnd(2 * 768)),
        (0, .loopOn(true)),
        (0, .locate(0)),
        (0, .record(true)),
        (0, .play),
        (10, param(.tb303_1, 3, 20)),
        (12, param(.tb303_1, 4, 100)),
        (15, param(.tb303_1, 3, 60)),
        (20, param(.tr909, 3, 50)),
        (20, ch(1, 1, 30)),
        (21, .mixerGlobal(id: 2, value: 1)),
        (22, param(.delay, 3, 90)),
        (30, param(.tb303_1, 1, pat303 ^ 1)),
        (40, param(.tr808, 0, 0)),
        (200, param(.tb303_2, 5, 120)),
        (210, param(.distortion, 1, 100)),
        (250, param(.tb303_1, 1, pat303)),
        (252, .record(false)),
        (330, .stop),
        (340, .record(true)),
        (341, param(.tb303_1, 6, 10)),
        (342, .locate(1152)),
        (343, param(.tb303_1, 5, 30)),
        (350, .play),
        (360, ch(0, 2, 10)),
        (370, param(.tr909, 3, 120)),
        (400, .record(false)),
        (450, .loopOn(false)),
    ]
    for k in UInt32(0)..<10 {
        s.append((60 + 10 * k, param(.tb303_1, 3, UInt8(10 * k + 5))))
    }
    if !record {
        s.removeAll { isRecord($0.1) }
    }
    return byCall(s)
}

/// task-057: recording against automation, over `mixer_level_sweep_303` (a level sweep on
/// mixer channel 0): the channel's level knob moved while the sweep plays (held: the track's
/// events of that controller are skipped until the merge), a last move and record off in one
/// call (the move, rounded up past the merge tick, is lost: OB-18; the sweep returns at the
/// next unit), record on and a knob, pattern mode with record on and record off there (a
/// merge with no chase), back to song mode, then record on near bar 999 with the loop off and
/// a knob, so that the song end merges, stops and locates to 0; play from there.
/// (`sweep_session`)
private func sweepSession(_ record: Bool) -> [(UInt32, Command)] {
    func level(_ value: UInt8) -> Command { .mixerChannel(channel: 0, field: 1, value: value) }
    var s: [(UInt32, Command)] = [
        (0, .songMode(true)),
        (0, .loopStart(0)),
        (0, .loopEnd(4 * 768)),
        (0, .loopOn(true)),
        (0, .locate(0)),
        (0, .record(true)),
        (0, .play),
        (50, .mixerChannel(channel: 0, field: 2, value: 20)),
        // a change just before record off, rounded up past the merge tick: lost (OB-18)
        (141, level(99)),
        (141, .record(false)),
        (200, .record(true)),
        (210, level(127)),
        (220, .songMode(false)),
        (230, .record(false)),
        (240, param(.tb303_1, 3, 30)),
        (250, .songMode(true)),
        (300, .loopOn(false)),
        (300, .locate(766_464)),
        (301, .record(true)),
        (310, level(40)),
        (450, .play),
    ]
    for k in UInt8(0)..<10 {
        s.append((30 + 10 * UInt32(k), level(10 * k)))
    }
    if !record {
        s.removeAll { isRecord($0.1) }
    }
    return byCall(s)
}

/// The sha256 of rbhost's WAV of `recordSession` over `full_mix` (`ReBirth.dll` 2.01,
/// 2026-10-27). (`RBHOST_RECORD`)
private let rbhostRecord = "bd067446fcb9f5bb193f0bfc7c2cb620f2b28fe004941ec8e88ba7c10ee1bfb8"

/// The sha256 of rbhost's WAV of `sweepSession` (2026-10-27). (`RBHOST_SWEEP`)
private let rbhostSweep = "e821590917a3cbe3e77a34d7e63fcb4275ea6607495694631e4cf39fe52e5a94"

/// The sha256 of the msg 37 payloads (each reply's bytes after its head `{78, slot, 37}`, as
/// `trackReply` builds them) the DLL gave the track queries of `recordingEqualsRbhost`: all nine
/// tracks after the first record off (call 253) and at the end (call 599), rbhost
/// `--live-replies` (2026-10-27). (`RBHOST_RECORD_TRACKS`)
private let rbhostRecordTracks = "e44e1bff6418fcdaa7036b15c44901358455eb1022743d5199e63ad69ffea36e"

/// The same for `recordingAgainstAutomationEqualsRbhost` (calls 142 and 599).
/// (`RBHOST_SWEEP_TRACKS`)
private let rbhostSweepTracks = "703927890fe42d7cd08c87ff4f1001146bcea6d480c17cc567edd487ea5379d2"

/// `events` with the queries of all nine tracks at each of `calls`. (`with_track_queries`)
private func withTrackQueries(_ events: [(UInt32, Ev)], _ calls: [UInt32]) -> [(UInt32, Ev)] {
    var events = events
    for c in calls {
        events += (UInt8(0)..<9).map { (c, Ev.tracks($0)) }
    }
    return byCall(events)
}

private func sha256(_ b: [UInt8]) -> String {
    SHA256.hash(data: b).map { String(format: "%02x", $0) }.joined()
}

/// The pattern each pattern device plays in pattern mode: its data block's controller 1.
/// (`patterns`)
private func patterns(_ s: Song) -> [UInt8] {
    [Device.tb303_1, .tb303_2, .tr808, .tr909].map { s.devicePayload($0)[1] }
}

/// What a session does before a call: a panel command, or the Mods menu's change to the mod
/// with this id (song msg 19, the Rust repo's `docs/rbm.md` section 14) and its samples. (`Ev`)
private enum Ev {
    case cmd(Command)
    case mod(UInt16, SampleSet)
    /// Song msg 22 `{track, u32 from, u32 to}` (0x10012346 → `sub_10020EC0`), the exe's query
    /// of a track's events (nodes `from..to` of the first list, clamped to its length), which
    /// the DLL answers with a msg 37 of `{track, u32 from, u32 to}` and 7-byte records `[99,
    /// u32 tick, ctrl, value]` (big-endian). Here nothing is sent: the track is read from the
    /// current song before the call renders, so the call must hold no command.
    case tracks(UInt8)
}

/// (`cmds`)
private func cmds(_ events: [(UInt32, Command)]) -> [(UInt32, Ev)] {
    events.map { ($0.0, Ev.cmd($0.1)) }
}

/// The msg 37 payload of `Ev.tracks`: track `t`'s events, all of them. (`track_reply`)
private func trackReply(_ t: UInt8, _ events: ArraySlice<Event>) -> [UInt8] {
    var b: [UInt8] = [t]
    b += be32(0)
    b += be32(UInt32(events.count))
    for e in events {
        b.append(99)
        b += be32(UInt32(bitPattern: e.tick))
        b += [e.ctrl, e.value]
    }
    return b
}

/// Renders `events` over `s` (built with `kit`) through the player for `calls` calls and returns
/// its WAV's sha256; with `OPENRB_LIVE_OUT` set, writes the session for rbhost and the WAV as
/// `name`. (`render`)
private func render(
    _ name: String, _ s: Song, _ kit: SampleSet, _ calls: UInt32, _ events: [(UInt32, Ev)]
) throws -> String {
    try renderWithTracks(name, s, kit, calls, events).0
}

/// `render`, and the msg 37 payloads of the session's `Ev.tracks` queries, in order.
/// (`render_with_tracks`)
private func renderWithTracks(
    _ name: String, _ s: Song, _ samples: SampleSet, _ calls: UInt32, _ events: [(UInt32, Ev)]
) throws -> (String, [[UInt8]]) {
    var replies: [[UInt8]] = []
    var rblv = Array("RBLV".utf8)
    rblv += le32(1)
    rblv += le32(calls)
    rblv += le32(UInt32(events.count))
    for (call, e) in events {
        let r: [UInt8]
        switch e {
        case .cmd(let c): r = raw(c)
        // sub_4259FF: song msg 19 {u16 BE id}
        case .mod(let id, _): r = [78, 0, 19, UInt8(id >> 8), UInt8(truncatingIfNeeded: id)]
        case .tracks(let t): r = [78, 0, 22, t] + be32(0) + be32(UInt32(poolNodes))
        }
        rblv += le32(call)
        rblv += le32(UInt32(r.count))
        rblv += r
    }
    let (p, a) = Player.make(Tables(), kit)
    try p.load(s, samples: samples)
    let frames = 2 * a.callFrames
    var out: [Int16] = []
    out.reserveCapacity(frames * Int(calls))
    var buf = [Int16](repeating: 0, count: frames)
    var it = events[...]
    for call in UInt32(0)..<calls {
        var sent = false
        while let (at, e) = it.first, at == call {
            it = it.dropFirst()
            switch e {
            case .cmd(let c):
                #expect(p.send(c) == nil, "the command queue is full")
            case .mod(_, let m):
                #expect(p.setMod(m) == nil, "the command queue is full")
            case .tracks(let t):
                #expect(!sent, "a track query in a call with commands")
                replies.append(trackReply(t, a.currentSong.frame.seq.events(Int(t))))
                continue
            }
            sent = true
        }
        a.renderI16(&buf)
        out += buf
    }
    #expect(it.isEmpty, "the events are not in call order")
    #expect(out.contains { $0 != 0 })
    let wav = wavBytes(out)
    let sha = sha256(wav)
    if let v = ProcessInfo.processInfo.environment["OPENRB_LIVE_OUT"], !v.isEmpty {
        let dir = URL(fileURLWithPath: v, relativeTo: engineRepoRoot)
        try Data(rblv).write(to: dir.appendingPathComponent("\(name).rblv"))
        try Data(wav).write(to: dir.appendingPathComponent("\(name).wav"))
        print("\(name): wav sha256 \(sha)")
        if !replies.isEmpty {
            try Data(replies.flatMap { $0 }).write(to: dir.appendingPathComponent("\(name).tracks"))
        }
    }
    return (sha, replies)
}

// ------------------------------------------------------------------ the mod change (task-076)

/// The id of the built-in kit (exe sub_41693C, message 56 {411}). (`BUILTIN`)
private let builtinID: UInt16 = 411

/// The calls of a mod-change session. (`MOD_CALLS`)
private let modCalls: UInt32 = 400

/// The folder of the author's mods, from `OPENRB_MOD_DIR`.
private let modDir: URL? = ProcessInfo.processInfo.environment["OPENRB_MOD_DIR"]
    .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }

/// The files of `names` that `OPENRB_MOD_DIR` does not hold (all of them when it is not set).
private func missingMods(_ names: [String]) -> [String] {
    guard let modDir else { return names }
    return names.filter {
        !FileManager.default.fileExists(atPath: modDir.appendingPathComponent($0).path)
    }
}

/// The skip note of a test that needs the mods `names`.
private func modsNote(_ names: [String]) -> Comment {
    Comment(rawValue: "needs \(missingMods(names).joined(separator: ", ")) in OPENRB_MOD_DIR")
}

/// A shipped mod from `OPENRB_MOD_DIR` loaded over the built-in kit, as `rbplay` loads it: a
/// recrypted mod with its embedded table, another with the `RB20FUL.DAT` of `OPENRB_RB20FUL`.
/// Rust reads only recrypted mods, made from the CD image by `orb-testkit`. (`file_mod`)
private func fileMod(_ file: String) throws -> SampleSet {
    let url = try #require(modDir).appendingPathComponent(file)
    let data = [UInt8](try Data(contentsOf: url))
    let rbm = try Rbm.parse(data)
    let dat = ProcessInfo.processInfo.environment["OPENRB_RB20FUL"]
        .map { FileKeySource(url: URL(fileURLWithPath: $0)) }
    return try rbm.loadSamples(try rbm.keyTable(from: dat), builtin: kit).set
}

/// Pattern mode and play at call 0, the transport commands `transport`, and the mod changes
/// `changes` (call, mod id, kit) over `s` built with `samples`: the player's sha256 must be
/// `expect`, rbhost's, and the same session without the changes must render otherwise (the
/// changes matter). (`mod_session`)
private func modSession(
    _ name: String, _ s: Song, _ samples: SampleSet, _ transport: [(UInt32, Bool)],
    _ changes: [(UInt32, UInt16, SampleSet)], _ expect: String
) throws {
    func base() -> [(UInt32, Ev)] {
        var v: [(UInt32, Command)] = [(0, .songMode(false)), (0, .play)]
        v += transport.map { ($0.0, $0.1 ? Command.play : .stop) }
        return cmds(v)
    }
    var ev = base()
    ev += changes.map { ($0.0, Ev.mod($0.1, $0.2)) }
    ev = byCall(ev)
    let sha = try render(name, s, samples, modCalls, ev)
    #expect(sha == expect, "the player's session differs from rbhost's")
    let plain = try render("\(name)_unchanged", s, samples, modCalls, base())
    #expect(plain != expect, "the mod changes change nothing")
}

/// rbhost's WAV of `modsOn808And909` (2026-10-27): `drums_kit` (808 and 909) built with the
/// built-in kit, PBE2.rbm (id 412) and Orbit2.rbm (413) loaded with `--load-msg`; 412 at call
/// 100, 413 at 200, stop at 270, the built-in kit at 290 while stopped, play at 300.
/// (`RBHOST_MOD_KIT`)
private let rbhostModKit = "0ded17da6c345854237f3176b1c605ddc117defd3a331ba09a36f5cba3cbe841"

/// rbhost's WAV of `modChange808LongCymbal`: `808_cymbal` built with Metallicon.rbm
/// (`--mod-msg`, 412), MSM2.rbm (413) and the built-in kit loaded; 413 at call 150, 411 at 250.
/// (`RBHOST_MOD_808`)
private let rbhostMod808 = "3954a36be3017e835f22bd15bfed4dfde4b90135862ac8b5ad317df28f4ea4ba"

/// rbhost's WAV of `modChange909LongCrash`: `909_crash` built with Orbit2.rbm (412), the
/// built-in kit and PBE2.rbm (413) loaded; 411 at call 150, 413 at 250. (`RBHOST_MOD_909`)
private let rbhostMod909 = "cf414eb6493779e935fa8e12fea27c9fadeaf045beaaa5febb9722efbc98d0ba"

private let mods808And909 = ["PBE2.rbm", "Orbit2.rbm"]
private let mods808 = ["Metallicon.rbm", "MSM2.rbm"]
private let mods909 = ["Orbit2.rbm", "PBE2.rbm"]

@Suite struct LiveMessagesTests {
    /// (`recording_against_automation_equals_rbhost`)
    @Test func recordingAgainstAutomationEqualsRbhost() throws {
        let s = corpusSong(corpusEntry("diag", "mixer_level_sweep_303"))
        let ev = withTrackQueries(cmds(sweepSession(true)), [142, calls - 1])
        let (sha, tracks) = try renderWithTracks("sweep", s, kit, calls, ev)
        let plain = try render("sweep_off", s, kit, calls, cmds(sweepSession(false)))
        #expect(sha != plain, "the recording changes nothing")
        #expect(sha == rbhostSweep, "the player's session differs from rbhost's")
        #expect(
            sha256(tracks.flatMap { $0 }) == rbhostSweepTracks,
            "the player's tracks differ from the DLL's")
    }

    /// (`recording_equals_rbhost`)
    @Test func recordingEqualsRbhost() throws {
        let s = corpusSong(corpusEntry("diag", "full_mix"))
        let p = s.devicePayload(.tb303_1)[1]
        let ev = withTrackQueries(cmds(recordSession(p, true)), [253, calls - 1])
        let (sha, tracks) = try renderWithTracks("record", s, kit, calls, ev)
        let plain = try render("record_off", s, kit, calls, cmds(recordSession(p, false)))
        #expect(sha != plain, "the recording changes nothing")
        #expect(sha == rbhostRecord, "the player's session differs from rbhost's")
        #expect(
            sha256(tracks.flatMap { $0 }) == rbhostRecordTracks,
            "the player's tracks differ from the DLL's")
    }

    /// (`the_session_equals_rbhost`)
    @Test func theSessionEqualsRbhost() throws {
        let s = corpusSong(corpusEntry("diag", "full_mix"))
        let sha = try render("live", s, kit, calls, cmds(session(patterns(s))))
        #expect(sha == rbhost, "the player's session differs from rbhost's")
    }

    /// (`pcf_wave_after_returning_to_pattern_mode`)
    @Test func pcfWaveAfterReturningToPatternMode() throws {
        let s = corpusSong(corpusEntry("diag", "full_mix"))
        let sha = try render("pcf", s, kit, calls, cmds(pcfSession()))
        #expect(sha == rbhostPcf, "the player's session differs from rbhost's")
    }

    /// (`pcf_junk_wave_on_the_303_channels`)
    @Test func pcfJunkWaveOnThe303Channels() throws {
        let s = corpusSong(corpusEntry("diag", "full_mix"))
        let sha = try render("pcf303", s, kit, pcf303Calls, cmds(pcf303Session()))
        #expect(sha == rbhostPcf303, "the player's session differs from rbhost's")
    }

    /// (`mods_on_808_and_909`)
    @Test(.enabled(if: missingMods(mods808And909).isEmpty, modsNote(mods808And909)))
    func modsOn808And909() throws {
        let pbe = try fileMod("PBE2.rbm")
        let orbit = try fileMod("Orbit2.rbm")
        let s = corpusSong(corpusEntry("diag", "drums_kit"))
        let changes: [(UInt32, UInt16, SampleSet)] = [
            (100, 412, pbe),
            (200, 413, orbit),
            (290, builtinID, kit),
        ]
        let transport: [(UInt32, Bool)] = [(270, false), (300, true)]
        try modSession("mod_kit", s, kit, transport, changes, rbhostModKit)
    }

    /// (`mod_change_808_long_cymbal`)
    @Test(.enabled(if: missingMods(mods808).isEmpty, modsNote(mods808)))
    func modChange808LongCymbal() throws {
        let metal = try fileMod("Metallicon.rbm")
        let msm = try fileMod("MSM2.rbm")
        let s = corpusSong(corpusEntry("diag", "808_cymbal"))
        let changes: [(UInt32, UInt16, SampleSet)] = [(150, 413, msm), (250, builtinID, kit)]
        try modSession("mod_808", s, metal, [], changes, rbhostMod808)
    }

    /// (`mod_change_909_long_crash`)
    @Test(.enabled(if: missingMods(mods909).isEmpty, modsNote(mods909)))
    func modChange909LongCrash() throws {
        let orbit = try fileMod("Orbit2.rbm")
        let pbe = try fileMod("PBE2.rbm")
        let s = corpusSong(corpusEntry("diag", "909_crash"))
        let changes: [(UInt32, UInt16, SampleSet)] = [(150, builtinID, kit), (250, 413, pbe)]
        try modSession("mod_909", s, orbit, [], changes, rbhostMod909)
    }
}
