// The 46 built-in drum samples and the types the engine plays them from. Follows
// crates/orb-engine/src/samples.rs, without `SampleSet::from_dll` and its PE reader (the
// built-in samples come from the standard mod, RBMod) and without `Retired` (the player's).
//
// Each sample keeps its audio as raw Int16 followed by 512 zero samples, the padding of
// `CWaveSample` (0x1000A9C0), which the voices may read past the end.

/// The first built-in sample's resource ID. (samples.rs `FIRST_ID`)
public let firstSampleID: UInt16 = 1000
/// The last built-in sample's resource ID. (`LAST_ID`)
public let lastSampleID: UInt16 = 1045
/// The number of built-in samples. (`COUNT`)
public let sampleCount = Int(lastSampleID - firstSampleID + 1)
/// The startup sound's ID. It is not a drum sample; the DLL loads it last, into slot 46.
/// (`STARTUP_ID`)
public let startupSampleID: UInt16 = 1024

/// The TR-808 sample names in ID order, IDs 1000...1023. (`NAMES_808`)
public let names808: [String] = [
    "BD", "SD1", "SD2", "SD3", "SD4", "SD5", "N1", "N2", "N3", "N4", "CB", "CH", "CL", "CP", "CY",
    "HC", "HT", "LC", "LT", "MA", "MC", "MT", "OH", "RS",
]
/// The TR-909 sample names in ID order, IDs 1025...1045. (`NAMES_909`)
public let names909: [String] = [
    "bd1", "bd2", "bd3", "bd4", "sd1", "sd2", "sd3", "sd4", "sd5", "sdn1", "sdn2", "sdn3", "lt",
    "mt", "ht", "rs", "hc", "chh", "ohh", "ccy", "rcy",
]

/// The resource ID of TR-808 sample `i` (an index into `names808`). (`id_808`)
public func id808(_ i: Int) -> UInt16 {
    firstSampleID &+ UInt16(truncatingIfNeeded: i)
}

/// The resource ID of TR-909 sample `i` (an index into `names909`). (`id_909`)
public func id909(_ i: Int) -> UInt16 {
    startupSampleID &+ 1 &+ UInt16(truncatingIfNeeded: i)
}

/// Why the samples could not be loaded. (samples.rs `SampleError`, without the cases of the
/// DLL reader)
public enum SampleError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A file is not a usable AIFF.
    case aiff(String)
    /// A set that does not hold exactly 46 samples (Rust panics there; Swift only).
    case count(Int)

    public var description: String {
        switch self {
        case .aiff(let m): m
        case .count(let n): "a sample set holds \(sampleCount) samples, not \(n)"
        }
    }
}

/// One sample: `frames` of channel 0, then `samplePadding` zero samples. (samples.rs `Sample`;
/// Rust shares samples through `Arc`, a Swift array shares its storage until it is changed.)
public struct Sample: Equatable, Sendable {
    let data: [Int16]

    /// Parses an AIFF file (the bytes of one resource). (`from_aiff`)
    public init(aiff bytes: [UInt8]) throws(SampleError) {
        data = try parseAiff(bytes)
    }

    /// A sample of the given audio, padded as a loaded one is. (`from_audio`)
    public init(audio: [Int16]) {
        data = audio + [Int16](repeating: 0, count: samplePadding)
    }

    /// The number of audio frames, not counting the padding.
    public var frames: Int {
        data.count - samplePadding
    }

    /// The audio, `frames` samples.
    public var audio: ArraySlice<Int16> {
        data[0..<frames]
    }

    /// The audio followed by the 512 zero samples.
    public var padded: [Int16] {
        data
    }
}

/// The 46 built-in samples, by resource ID. (samples.rs `SampleSet`)
public struct SampleSet: Equatable, Sendable {
    let samples: [Sample]

    /// A set made of `samples`, in resource ID order from 1000. (`from_samples`, `from_shared`:
    /// one in Swift, where samples are shared by value; throws where Rust panics)
    public init(_ samples: [Sample]) throws(SampleError) {
        if samples.count != sampleCount {
            throw .count(samples.count)
        }
        self.samples = samples
    }

    /// The sample with resource ID `id` (1000...1045). Traps outside the range, as Rust panics.
    public func get(_ id: UInt16) -> Sample {
        precondition((firstSampleID...lastSampleID).contains(id), "sample id \(id) out of range")
        return samples[Int(id - firstSampleID)]
    }

    /// TR-808 sample `i` (an index into `names808`).
    public func tr808(_ i: Int) -> Sample {
        get(id808(i))
    }

    /// TR-909 sample `i` (an index into `names909`).
    public func tr909(_ i: Int) -> Sample {
        get(id909(i))
    }
}

/// What a mod change lets go of: the drum machines' old sample tables and the samples their
/// voices held, kept for the player to free on the UI thread, so that the audio callback frees
/// nothing. Made off the audio thread, with its room
/// allocated then; keeping a value stores into that room. (samples.rs `Retired`)
public struct Retired: Sendable {
    /// Room for the old tables: the TR-808's and the TR-909's. (`SETS`)
    public static let setRoom = 2
    /// Room for the voices' samples: 13 per drum machine (the 808's 5 SIMPLE, 3 FILTER,
    /// 3 PITCHED and the DUAL's two; the 909's 4, 2, 5 and two), with room to spare. (`SAMPLES`)
    public static let sampleRoom = 32

    var setSlots = [SampleSet?](repeating: nil, count: Retired.setRoom)
    var sampleSlots = [Sample?](repeating: nil, count: Retired.sampleRoom)

    public init() {}

    /// Keeps `s`, or hands it back when full. (`keep_set`)
    public mutating func keepSet(_ s: SampleSet) -> SampleSet? {
        guard let i = setSlots.firstIndex(where: { $0 == nil }) else { return s }
        setSlots[i] = s
        return nil
    }

    /// Keeps `s`, or hands it back when full. (`keep_sample`)
    public mutating func keepSample(_ s: Sample) -> Sample? {
        guard let i = sampleSlots.firstIndex(where: { $0 == nil }) else { return s }
        sampleSlots[i] = s
        return nil
    }

    /// The tables kept. (`sets`)
    public var sets: [SampleSet] { setSlots.compactMap { $0 } }
    /// The samples kept. (`samples`)
    public var samples: [Sample] { sampleSlots.compactMap { $0 } }
}
