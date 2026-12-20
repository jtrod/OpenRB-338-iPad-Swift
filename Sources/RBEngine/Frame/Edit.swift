// the panel's live device messages (task-055): song msg 41
// with a device's own sub id, as the exe's panel sends them while a song plays or is edited
// (Docs/song_load.md section 4.10). Follows crates/orb-engine/src/frame/edit.rs.
//
// Each entry point of `Engine` here is one message (or one message shape shared by the three
// pattern devices) and does what the DLL's handler does: byte stores into the live parameter
// block or into the device's pattern array. None of them computes anything.
//
// Record. The controller messages call the record hook `sub_10012BC0` → `sub_10021340` after
// their store, with the message's controller and value as they are; it records the change into
// the device's track only in song mode with record on (globals bytes 0 and 2,
// `Sequencer.recordHook`, task-057). Which controllers reach the hook is `hooks`'s.
//
// Bounds. The DLL checks the field of a 303 step (0..5) and of a pattern header (0, 1) and
// nothing else: a pattern above 31, a step above 15 or a drum instrument above 11 computes an
// address `base + len * pattern + ...` that may lie in another step, another pattern or past the
// pattern array. Within the array orb stores at that same address; past it (the live block and
// the device's other state in the original) the store is dropped. The panel sends only the
// device's current pattern (0..31), steps 0..15 and instruments 0..11.

/// The pattern array of a pattern device: `patternCount` patterns of `len` bytes, each a shuffle
/// flag, a length and 16 steps of `step` bytes (Docs/song_load.md sections 4.6 to 4.8).
/// (`PatternShape`)
public struct PatternShape: Equatable, Sendable {
    public var len: Int
    public var step: Int

    /// The patterns of a pattern device. (`PATTERNS`)
    public static let patternCount = 32

    /// The 303s' 98-byte patterns of 6-byte steps `{note, slide, accent, up, down, rest}`, the
    /// drum machines' 194-byte patterns of 12-byte steps (one byte per instrument); nil for the
    /// mixer and the effects. (`of`)
    public static func of(_ d: Device) -> PatternShape? {
        switch d {
        case .tb303_1, .tb303_2: PatternShape(len: Tb303Device.patternLen, step: 6)
        case .tr808: PatternShape(len: Tr808Device.patternLen, step: 12)
        case .tr909: PatternShape(len: Tr909Device.patternLen, step: 12)
        default: nil
        }
    }

    /// The offset of step `s`'s byte `i` of pattern `p` from the array's start: the DLL's
    /// `2 + len*p + step*s + i`, unbounded. (`step_at`)
    func stepAt(_ p: UInt8, _ s: UInt8, _ i: Int) -> Int {
        len * Int(p) + 2 + step * Int(s) + i
    }
}

/// The step-field bound of a device: the 303's handler takes fields 0..5 only (the switch at
/// 0x10025FD4, `ja` to the default); the drum machines' take any instrument byte (0x10028F9D,
/// 0x1002C61E). (`field_ok`)
func fieldOk(_ d: Device, _ field: UInt8) -> Bool {
    switch d {
    case .tb303_1, .tb303_2: field <= 5
    default: true
    }
}

/// Whether the `{ctrl, v}` message of device `d` calls the record hook for `ctrl`: the 303's sub
/// 40 for controllers 0..8 only (the cases of the switch at 0x10025D27 that call
/// `sub_10012BC0`, 0x10025D5A..0x10025EF4; 9, 10 and above 10 do not), the 808's 57 for 0..28
/// (0x10028923..0x10028E9C; 29, 30 and above do not), the 909's 74 for 0..29 (0x1002BF70..
/// 0x1002C51D), and the effects' subs 84, 92, 102 and 114 for every controller, the ones their
/// switch does not store included (0x1000FD6C, 0x10010F66, 0x1000F1CE, 0x10016E8A). (`hooks`)
public func hooks(_ d: Device, _ ctrl: UInt8) -> Bool {
    switch d {
    case .tb303_1, .tb303_2: Int(ctrl) <= Tb303Device.ctrlWaveform
    case .tr808: Int(ctrl) <= Tr808Device.lastCtrl
    case .tr909: Int(ctrl) <= Tr909Device.lastCtrl
    case .mixer: false
    case .delay, .distortion, .compressor, .pcf: true
    }
}

extension Engine {
    /// The record hook for device `d` (`Sequencer.recordHook`). (`record_hook`)
    func recordHook(_ d: Device, _ ctrl: UInt8, _ value: UInt8) {
        frame.seq.recordHook(d, ctrl, value)
    }

    /// Runs `body` on the pattern array of device `d` with its shape, if `d` is an implemented
    /// pattern device. (`patterns_of`)
    func patternsOf(_ d: Device, _ body: (inout [UInt8], PatternShape) -> Void) {
        guard let shape = PatternShape.of(d) else { return }
        let c =
            switch d {
            case .tb303_1: 0
            case .tb303_2: 1
            case .tr808: 2
            default: 3
            }
        _ = frame.devices.channels[c].patternsMut { body(&$0, shape) }
    }

    /// Stores `value` at `at` of device `d`'s pattern array, if inside it. (`pattern_byte`)
    func setPatternByte(_ d: Device, _ at: Int, _ value: UInt8) {
        patternsOf(d) { p, _ in
            if at < p.count {
                p[at] = value
            }
        }
    }

    /// The `{ctrl, v}` message of device `d`, the panel's knobs and switches: 303 sub 40
    /// (0x10025CFC), 808 57 (0x100288C5), 909 74 (0x1002BF12), delay 84 (0x1000FCE5), dist 92
    /// (0x10010EF1), compressor 102 (0x1000F178), PCF 114 (0x10016DFB). For the controllers the
    /// device's slot 11 accepts it is slot 11's store (`SongDevice.paramMessage`); the pattern
    /// devices also store one byte beyond their last step byte (303 controller 10, 808 30, 909
    /// 31). Then the record hook for the controllers `hooks` names. The mixer has no such
    /// message (its are `mixerGlobal` and `mixerChannel`). (`device_param`)
    public func deviceParam(_ d: Device, _ ctrl: UInt8, _ value: UInt8) {
        if d != .mixer {
            frame.devices.device(d).paramMessage(ctrl, value)
        }
        if hooks(d, ctrl) {
            recordHook(d, ctrl, value)
        }
    }

    /// Mixer msg 145 `{id, v}` (0x10015900, sender `sub_4131BC`): id 0 the live master
    /// (0x1001592C, no record hook), 1 the compressor id and 2 the PCF id (0x10015947,
    /// 0x10015989: slot 11's controllers 1 and 2, then the record hook with that controller,
    /// 0x1001596C, 0x100159AE), 3 and 4 nothing. (`mixer_global`)
    public func mixerGlobal(_ id: UInt8, _ value: UInt8) {
        let m = frame.devices.mixer
        switch id {
        case 0: m.setMaster(value)
        case 1, 2:
            m.setParam(id, value)
            recordHook(.mixer, id, value)
        default: break
        }
    }

    /// Mixer msg 147 `{c, k, v}` (0x100159DB, sender `sub_413206`): field 0 channel c's live
    /// enabled byte (0x10015A1F, the mute, no record hook); fields 1..4 its level, pan, delay
    /// send and dist switch (`+0x41..+0x44 + 6c`: slot 11's controller `5 + 6c + k`, then the
    /// record hook with that controller, 0x10015A75..); field 5 nothing. The DLL does not bound
    /// c; a channel above 3 is dropped (it would write past the channel blocks; the panel sends
    /// 0..3). (`mixer_channel`)
    public func mixerChannel(_ c: UInt8, _ k: UInt8, _ value: UInt8) {
        if c > 3 {
            return
        }
        let m = frame.devices.mixer
        switch k {
        case 0: m.setEnabled(Int(c), value)
        case 1...4:
            let ctrl = 5 &+ 6 &* c &+ k
            m.setParam(ctrl, value)
            recordHook(.mixer, ctrl, value)
        default: break
        }
    }

    /// The pattern-header message `{p, field, v}`: 303 sub 42 (0x10025F25), 808 59
    /// (0x10028EFE), 909 76 (0x1002C57F); senders `sub_43ECCA`, `sub_441CC9`, `sub_445C88` (the
    /// pattern section's Shuffle button and Steps arrows). Field 0 is pattern p's shuffle flag, 1
    /// its length; another field stores nothing. The step functions read the header live, so the
    /// change is heard from the next step. (`pattern_field`)
    public func patternField(_ d: Device, _ p: UInt8, _ field: UInt8, _ value: UInt8) {
        guard let shape = PatternShape.of(d) else { return }
        if field <= 1 {
            setPatternByte(d, shape.len * Int(p) + Int(field), value)
        }
    }

    /// The whole-header message `{p, shuffle, length}`: 303 sub 43 (0x10025F62), 808 60
    /// (0x10028F3B), 909 77 (0x1002C5BC), all `sub_100191E0`. The exe does not send it.
    /// (`pattern_header`)
    public func patternHeader(_ d: Device, _ p: UInt8, _ header: (UInt8, UInt8)) {
        patternField(d, p, 0, header.0)
        patternField(d, p, 1, header.1)
    }

    /// The whole-pattern message `{p, bytes}`: 303 sub 44 (0x10025F93, `sub_10018DC0`, 98
    /// bytes), 808 61 (0x10028F6C, `sub_100192C0`, 194 bytes), 909 78 (0x1002C5ED, the same);
    /// senders `sub_43F617`, `sub_443257`, `sub_4471C5` (the 303's Clear, and the Edit menu's
    /// pattern functions `sub_42B319`, `sub_42B928`, `sub_42C204`). `bytes` is the pattern as the
    /// data block holds it; one of another length is ignored. (`pattern`)
    public func pattern(_ d: Device, _ p: UInt8, _ bytes: [UInt8]) {
        patternsOf(d) { pats, shape in
            let at = shape.len * Int(p)
            if bytes.count == shape.len && at + shape.len <= pats.count {
                for i in 0..<shape.len {
                    pats[at + i] = bytes[i]
                }
            }
        }
    }

    /// The step-field message `{p, s, field, v}`: 303 sub 45 (0x10025FC4: field 0 note, 1 slide,
    /// 2 accent, 3 up, 4 down, 5 rest; another field stores nothing), 808 62 (0x10028F9D) and
    /// 909 79 (0x1002C61E: field = instrument in RBS column order, the value 0/1 for the 808,
    /// 0..3 for the 909); senders `sub_43ED1D` (the 303's step editor), `sub_441D1C` and
    /// `sub_445CDB` (the drums' step buttons and tap keys, through `sub_44305C` and
    /// `sub_447153`). Heard the next time the step plays. (`step_field`)
    public func stepField(_ d: Device, _ p: UInt8, _ s: UInt8, _ field: UInt8, _ value: UInt8) {
        guard let shape = PatternShape.of(d) else { return }
        if fieldOk(d, field) {
            setPatternByte(d, shape.stepAt(p, s, Int(field)), value)
        }
    }

    /// The whole-step message `{p, s, bytes}`: 303 sub 46 (0x10026112, `sub_10019B00`, 6
    /// bytes), 808 63 (0x10028FE2, `sub_10019840`, 12 bytes), 909 80 (0x1002C663, the same).
    /// The exe does not send it. `bytes` of another length than the device's step is ignored.
    /// (`step`; Swift: Rust's `&[u8]` is an `UnsafeBufferPointer`, which the player's inline step
    /// bytes give without a copy, and a generic collection would allocate in its reads)
    public func step(_ d: Device, _ p: UInt8, _ s: UInt8, _ bytes: UnsafeBufferPointer<UInt8>) {
        guard let shape = PatternShape.of(d) else { return }
        if bytes.count != shape.step {
            return
        }
        patternsOf(d) { pats, shape in
            for i in 0..<bytes.count {
                let at = shape.stepAt(p, s, i)
                if at < pats.count {
                    pats[at] = bytes[i]
                }
            }
        }
    }

    /// `step` with the bytes in an array.
    public func step(_ d: Device, _ p: UInt8, _ s: UInt8, _ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { step(d, p, s, $0) }
    }
}
