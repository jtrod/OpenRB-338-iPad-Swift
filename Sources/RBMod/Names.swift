// The slot names and the error type. Follows crates/rbm/src/lib.rs (`SLOTS_808`, `SLOTS_909`,
// `STARTUP`, `slot_name`, `is_slot_name`, `RbmError`).

import RBEngine

/// The 808 sample file names, slots 1...24 (resource IDs 1000...1023). (lib.rs `SLOTS_808`)
public let slots808: [String] = [
    "TR808BD.aif", "TR808SD1.aif", "TR808SD2.aif", "TR808SD3.aif", "TR808SD4.aif",
    "TR808SD5.aif", "TR808N1.aif", "TR808N2.aif", "TR808N3.aif", "TR808N4.aif", "TR808CB.aif",
    "TR808CH.aif", "TR808CL.aif", "TR808CP.aif", "TR808CY.aif", "TR808HC.aif", "TR808HT.aif",
    "TR808LC.aif", "TR808LT.aif", "TR808MA.aif", "TR808MC.aif", "TR808MT.aif", "TR808OH.aif",
    "TR808RS.aif",
]
/// The 909 sample file names, slots 25...45 (resource IDs 1025...1045). (lib.rs `SLOTS_909`)
public let slots909: [String] = [
    "TR909bd1.aif", "TR909bd2.aif", "TR909bd3.aif", "TR909bd4.aif", "TR909sd1.aif",
    "TR909sd2.aif", "TR909sd3.aif", "TR909sd4.aif", "TR909sd5.aif", "TR909sdn1.aif",
    "TR909sdn2.aif", "TR909sdn3.aif", "TR909lt.aif", "TR909mt.aif", "TR909ht.aif",
    "TR909rs.aif", "TR909hc.aif", "TR909chh.aif", "TR909ohh.aif", "TR909ccy.aif",
    "TR909rcy.aif",
]
/// The startup sound's file name (resource ID 1024). (lib.rs `STARTUP`)
public let startupName = "Startup.aif"

/// The file name the mod uses for the sample with resource ID `id` (1000...1045).
/// (lib.rs `slot_name`)
public func slotName(_ id: UInt16) -> String? {
    guard id >= firstSampleID else { return nil }
    let i = Int(id - firstSampleID)
    if i < 24 {
        return slots808[i]
    } else if id == startupSampleID {
        return startupName
    } else if id > startupSampleID && id <= lastSampleID {
        return slots909[Int(id - startupSampleID - 1)]
    } else {
        return nil
    }
}

/// Rust's `eq_ignore_ascii_case`: only A-Z and a-z are folded.
func asciiEqualFold(_ a: String, _ b: String) -> Bool {
    asciiLower(a) == asciiLower(b)
}

/// Rust's `to_ascii_lowercase`, as Unicode scalars (other letters are left alone).
func asciiLower(_ s: String) -> [UInt32] {
    s.unicodeScalars.map { (0x41...0x5A).contains($0.value) ? $0.value + 0x20 : $0.value }
}

/// Whether `name` is one of the 46 slot file names (case-insensitive, as the lookup).
/// (lib.rs `is_slot_name`)
public func isSlotName(_ name: String) -> Bool {
    (slots808 + slots909 + [startupName]).contains { asciiEqualFold($0, name) }
}

/// What went wrong reading a mod. (lib.rs `RbmError`, without the recrypt, standard-build and
/// pack cases, which write mods)
public enum RbmError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The mod is not a valid IFF `CAT ` (the text says why).
    case format(String)
    /// The key file is not `RB20FUL.DAT` (bad magic) or is too short for the pages.
    case keyFile(String)
    /// Reading the key file failed.
    case io(String)
    /// The key table is not 4096 bytes.
    case keyTable
    /// An embedded file is not a usable AIFF (file name, reason).
    case sample(String, String)
    /// The files do not descramble to what they must be past byte 1024: the mod was scrambled
    /// with a key file other than the one in use (the text says what was found).
    case wrongKey(String)
    /// No embedded file has this name.
    case noSuchFile(String)
    /// The key table lacks bytes this embedded file needs (the file name).
    case keyNotCovered(String)
    /// A file this package carries cannot be read (Swift only: Rust embeds the bytes).
    case resource(String)

    public var description: String {
        switch self {
        case .format(let m): "not a ReBirth mod: \(m)"
        case .keyFile(let m): "RB20FUL.DAT: \(m)"
        case .io(let e): "reading RB20FUL.DAT: \(e)"
        case .keyTable: "the key table is not 4096 bytes"
        case .sample(let n, let m): "the mod's sample \(n): \(m)"
        case .wrongKey(let m):
            "\(m); the mod was probably scrambled with the key file of another edition of "
                + "ReBirth (or not scrambled at all), so its files are garbage"
        case .noSuchFile(let n): "the mod has no file \(n)"
        // Swift: the fix is named, as this port also reads RB20FUL.DAT (lib.rs says only that
        // the mod needs it).
        case .keyNotCovered(let n):
            "the mod's file \(n) needs key material that is not embedded (the mod is not "
                + "recrypted): give it RB20FUL.DAT, or recrypt the mod on the Mac with "
                + "`orb mod recrypt`"
        case .resource(let n): "the package's resource \(n) cannot be read"
        }
    }
}

/// lib.rs `fmt_err`
func fmtErr(_ m: String) -> RbmError {
    .format(m)
}
