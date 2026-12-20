// The name tables and the controller names. Follows crates/rbs/src/lib.rs (the constants at the
// top, and the section "controller names": `mixer_name`, `controller_name`).
//
// Field meanings (lib.rs module comment, from docs/song_load.md section 10): delay `mode`
// (`delayParams[2]`): 0 = triplets (1/3 beat), 1 = sixteenths (1/4 beat). TB-303 `waveform`:
// 0 = saw, 1 = square. PCF `mode`: 0 = bandpass, 1 = lowpass. Mixer `compId`: 0 off, 1 master,
// 2..5 = 303 #1, 303 #2, 808, 909. Mixer `pcfId`: 0 off, 1..4 = 303 #1, 303 #2, 808, 909. Mixer
// track controllers 6.. are `<channel>_<level|pan|delay_send|dist>` at 6 + 6 * channel + k (so
// the 909 delay send and dist are 0x1A, 0x1B).

/// Names of the nine TRAK tracks, in file order. (lib.rs `TRACK_NAMES`)
public let trackNames: [String] = [
    "mixer", "tb303_1", "tb303_2", "tr808", "tr909", "delay", "dist", "pcf", "comp",
]
/// Names of the four mixer channels (index 0..3). (lib.rs `CHANNELS`)
public let channelNames: [String] = ["tb303_1", "tb303_2", "tr808", "tr909"]

/// lib.rs `DELAY_PARAMS`
public let delayParams: [String] = ["enabled", "steps", "mode", "feedback", "pan"]
/// lib.rs `PCF_PARAMS`
public let pcfParams: [String] = [
    "enabled",
    "frequency",
    "resonance",
    "amount",
    "wave",
    "decay",
    "mode",
]
/// lib.rs `DIST_PARAMS`
public let distParams: [String] = ["enabled", "amount", "shape"]
/// lib.rs `COMP_PARAMS`
public let compParams: [String] = ["enabled", "amount", "threshold"]
/// lib.rs `TB303_PARAMS`
public let tb303Params: [String] = [
    "enabled",
    "pattern",
    "tune",
    "cutoff",
    "resonance",
    "env_mod",
    "decay",
    "accent",
    "waveform",
]
/// lib.rs `TR808_PARAMS`
public let tr808Params: [String] = [
    "enabled",
    "pattern",
    "accent_level",
    "bass_level",
    "bass_tone",
    "bass_decay",
    "snare_level",
    "snare_tone",
    "snare_snappy",
    "low_tom_level",
    "low_tom_tuning",
    "low_tom_selector",
    "mid_tom_level",
    "mid_tom_tuning",
    "mid_tom_selector",
    "hi_tom_level",
    "hi_tom_tuning",
    "hi_tom_selector",
    "rim_shot_level",
    "rim_shot_selector",
    "clap_level",
    "clap_selector",
    "cow_bell_level",
    "cymbal_level",
    "cymbal_tone",
    "cymbal_decay",
    "open_hihat_level",
    "open_hihat_decay",
    "closed_hihat_level",
]
/// lib.rs `TR909_PARAMS`
public let tr909Params: [String] = [
    "enabled",
    "pattern",
    "accent_level",
    "bass_level",
    "bass_tune",
    "bass_attack",
    "bass_decay",
    "snare_level",
    "snare_tune",
    "snare_tone",
    "snare_snappy",
    "low_tom_level",
    "low_tom_tune",
    "low_tom_decay",
    "mid_tom_level",
    "mid_tom_tune",
    "mid_tom_decay",
    "hi_tom_level",
    "hi_tom_tune",
    "hi_tom_decay",
    "rim_shot_level",
    "clap_level",
    "hihat_level",
    "closed_hihat_decay",
    "open_hihat_decay",
    "crash_level",
    "crash_tune",
    "ride_level",
    "ride_tune",
    "flam_interval",
]
/// Step columns of the 808 patterns, in file order (0 off, 1 on). (lib.rs `TR808_COLUMNS`)
public let tr808Columns: [String] = [
    "accent",
    "bass",
    "snare",
    "low_tom",
    "mid_tom",
    "hi_tom",
    "rim_shot",
    "clap",
    "cow_bell",
    "cymbal",
    "open_hihat",
    "closed_hihat",
]
/// Step columns of the 909 patterns, in file order (0 off, 1 on, 2 accent, 3 flam).
/// (lib.rs `TR909_COLUMNS`)
public let tr909Columns: [String] = [
    "accent",
    "bass",
    "snare",
    "low_tom",
    "mid_tom",
    "hi_tom",
    "rim_shot",
    "clap",
    "closed_hihat",
    "open_hihat",
    "crash",
    "ride",
]

// ---------------------------------------------------------- controller names

/// lib.rs `mixer_name`
func mixerName(_ id: UInt8) -> String? {
    switch id {
    case 1: return "comp_id"
    case 2: return "pcf_id"
    case 6...29:
        let i = Int(id &- 6)
        let kinds = ["level", "pan", "delay_send", "dist"]
        guard i % 6 < kinds.count else { return nil }
        return "\(channelNames[i / 6])_\(kinds[i % 6])"
    default: return nil
    }
}

/// The name of controller `id` of the track `track` (an index into `trackNames`), if it has
/// one. (lib.rs `controller_name`)
public func controllerName(track: Int, id: UInt8) -> String? {
    let table: [String]
    switch track {
    case 0: return mixerName(id)
    case 1, 2: table = tb303Params
    case 3: table = tr808Params
    case 4: table = tr909Params
    case 5: table = delayParams
    case 6: table = distParams
    case 7: table = pcfParams
    case 8: table = compParams
    default: return nil
    }
    let i = Int(id)
    return i < table.count ? table[i] : nil
}
