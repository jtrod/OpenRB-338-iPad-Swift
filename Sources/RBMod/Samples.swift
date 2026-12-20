// The 46 sample slots, the audio check and the built-in kit. Follows crates/rbm/src/lib.rs
// (`Rbm::load_samples`, `LoadedSamples`), crates/rbm/src/dat.rs (`UNSCRAMBLED`, `BIG_JUMP`,
// `NOISY_SHARE`, `NOISE_MIN_FILES`, `NOISE_MEASURED`, `jump_share`, `file_jump_share`,
// `audio_is_noise`, `check_audio`) and the reading half of crates/rbm/src/standard.rs.

import Foundation
import RBEngine

/// Bytes at the start of every embedded file that are never scrambled (docs/rbm.md 4).
/// (dat.rs `UNSCRAMBLED`)
public let unscrambled = 1024
/// A jump between neighbouring 16-bit samples larger than this counts as a large jump.
/// (dat.rs `BIG_JUMP`)
public let bigJump: Int32 = 16384
/// A sample file with more than this share of large jumps looks like noise (docs/rbm.md 12.5).
/// (dat.rs `NOISY_SHARE`)
public let noisyShare = 0.3
/// A mod is judged by its audio only with at least this many measurable sample files.
/// (dat.rs `NOISE_MIN_FILES`)
public let noiseMinFiles = 4
/// At most this many samples of a file are measured. (dat.rs `NOISE_MEASURED`)
let noiseMeasured = 100_000

/// The share of large jumps (more than `bigJump`) between neighbouring samples; nil for fewer
/// than 64 samples. Real audio has almost none; a file scrambled with a wrong key is uniform
/// noise, whose share is about 0.56. (dat.rs `jump_share`)
public func jumpShare(_ audio: [Int16]) -> Double? {
    let a = audio[0..<min(audio.count, noiseMeasured)]
    if a.count < 64 {
        return nil
    }
    var big = 0
    for i in 1..<a.count where abs(Int32(a[i]) - Int32(a[i - 1])) > bigJump {
        big += 1
    }
    return Double(big) / Double(a.count - 1)
}

/// `jumpShare` of the big-endian 16-bit words of a decrypted file from byte `unscrambled` on,
/// the part a wrong key damages. (dat.rs `file_jump_share`)
public func fileJumpShare(_ file: [UInt8]) -> Double? {
    guard file.count >= unscrambled else { return nil }
    let n = min((file.count - unscrambled) / 2, noiseMeasured)
    var words: [Int16] = []
    words.reserveCapacity(n)
    for k in 0..<n {
        let i = unscrambled + 2 * k
        words.append(Int16(bitPattern: UInt16(file[i]) << 8 | UInt16(file[i + 1])))
    }
    return jumpShare(words)
}

/// Whether the `jumpShare`s of a mod's sample files say its audio is noise: at least
/// `noiseMinFiles` shares and more than half of them above `noisyShare`. A single file proves
/// nothing (a noise drum is legitimately noisy), a mod does. (dat.rs `audio_is_noise`)
public func audioIsNoise(_ shares: [Double]) -> Bool {
    shares.count >= noiseMinFiles && shares.filter { $0 > noisyShare }.count * 2 > shares.count
}

/// `audioIsNoise` over the named shares of a mod's sample files; the error names the first few
/// noisy files and their count. (dat.rs `check_audio`)
public func checkAudio(_ shares: [(String, Double)]) throws(RbmError) {
    if !audioIsNoise(shares.map(\.1)) {
        return
    }
    let noisy = shares.filter { $0.1 > noisyShare }.map(\.0)
    let first = noisy.prefix(3).joined(separator: ", ")
    let more = noisy.count > 3 ? ", ..." : ""
    throw .wrongKey("\(noisy.count) of its \(shares.count) sample files are noise (\(first)\(more))")
}

/// The result of `Rbm.loadSamples`. (lib.rs `LoadedSamples`)
public struct LoadedSamples: Equatable, Sendable {
    /// The 46 samples: the mod's, with the built-in ones in the slots it lacks.
    public let set: SampleSet
    let fromMod: [Bool]

    /// Whether the sample with resource ID `id` (1000...1045) comes from the mod.
    public func isFromMod(_ id: UInt16) -> Bool {
        guard id >= firstSampleID else { return false }
        let i = Int(id - firstSampleID)
        return i < fromMod.count ? fromMod[i] : false
    }
}

/// The name of the standard mod in its INFO. (standard.rs `NAME`)
public let standardName = "Standard ReBirth"

extension Rbm {
    /// Maps the mod's samples onto the 46 slots, by name; a slot the mod does not have keeps
    /// the sample of `builtin`. A sample that is not a usable AIFF is an error.
    /// (lib.rs `Rbm::load_samples`)
    public func loadSamples(_ table: KeyTable, builtin: SampleSet) throws(RbmError) -> LoadedSamples {
        var out: [Sample] = []
        out.reserveCapacity(sampleCount)
        var fromMod = [Bool](repeating: false, count: sampleCount)
        var shares: [(String, Double)] = []
        for id in firstSampleID...lastSampleID {
            let i = Int(id - firstSampleID)
            guard let name = slotName(id) else { continue }  // every id in range has one
            if let c = find(name) {
                let bytes = try file(c, table)
                out.append(try sample(name, bytes))
                // the file bytes past 1024, as validate_files measures them
                if let v = fileJumpShare(bytes) {
                    shares.append((name, v))
                }
                fromMod[i] = true
            } else {
                out.append(builtin.get(id))
            }
        }
        // A mod recrypted from a file scrambled with another key (docs/rbm.md 12.5) loads, but
        // its audio is noise: refuse it instead of playing it.
        try checkAudio(shares)
        return LoadedSamples(set: try sampleSet(out), fromMod: fromMod)
    }

    /// Whether this is a standard mod: its INFO name is `standardName`.
    /// (standard.rs `Rbm::is_standard`)
    public var isStandard: Bool {
        info?.name == standardName
    }

    /// The 46 samples of a mod that has every slot, such as the standard mod: the built-in kit.
    /// A missing slot is `noSuchFile`; the table must cover every slot.
    /// (standard.rs `Rbm::load_all_samples`)
    public func loadAllSamples(_ table: KeyTable) throws(RbmError) -> SampleSet {
        var out: [Sample] = []
        for id in firstSampleID...lastSampleID {
            guard let name = slotName(id) else { continue }
            out.append(try sample(name, try fileByName(name, table)))
        }
        return try sampleSet(out)
    }
}

func sample(_ name: String, _ bytes: [UInt8]) throws(RbmError) -> Sample {
    do {
        return try Sample(aiff: bytes)
    } catch {
        throw .sample(name, error.description)
    }
}

func sampleSet(_ samples: [Sample]) throws(RbmError) -> SampleSet {
    do {
        return try SampleSet(samples)
    } catch {
        throw .resource("a sample set of \(samples.count)")
    }
}

/// The standard mod this package carries: the original's built-in kit. Follows the reading half
/// of crates/rbm/src/standard.rs.
public enum Standard {
    /// The mod and its key table, parsed once. (standard.rs `embedded_mod`)
    static let parsed: Result<(Rbm, KeyTable), RbmError> = {
        guard let url = Bundle.module.url(forResource: "Standard", withExtension: "rbm"),
            let d = try? Data(contentsOf: url)
        else {
            return .failure(.resource("Standard.rbm"))
        }
        do throws(RbmError) {
            let r = try Rbm.parse([UInt8](d))
            guard let t = try KeyTable.embedded(r), r.allCovered(t) else {
                return .failure(.resource("Standard.rbm (not recrypted)"))
            }
            return .success((r, t))
        } catch {
            return .failure(error)
        }
    }()

    static let samples: Result<SampleSet, RbmError> = {
        do throws(RbmError) {
            let (r, t) = try parsed.get()
            return .success(try r.loadAllSamples(t))
        } catch {
            return .failure(error)
        }
    }()

    /// The standard mod. (standard.rs `EMBEDDED`, parsed)
    public static func mod() throws(RbmError) -> Rbm {
        try parsed.get().0
    }

    /// The built-in drum samples: the 46 samples of the standard mod, loaded once.
    /// (standard.rs `builtin_samples`)
    public static func builtinSamples() throws(RbmError) -> SampleSet {
        try samples.get()
    }

    /// The embedded file `name` of the built-in kit (ASCII case-insensitive, the first;
    /// `splash.jpg`, `12015.jpg`, a sample), decrypted; nil when the kit has no such file.
    /// (standard.rs `builtin_file`)
    public static func builtinFile(_ name: String) -> [UInt8]? {
        guard let (r, t) = try? parsed.get(), r.find(name) != nil else { return nil }
        return try? r.fileByName(name, t)
    }
}
