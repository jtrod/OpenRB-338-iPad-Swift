// The AIFF reader of ReBirth.dll (`CAIFFReader`), for the built-in samples: 16-bit only,
// channel 0 only, the sample rate ignored. Follows crates/orb-engine/src/samples/aiff.rs.
//
// The DLL's path, for reference (docs/initial_investigation.md section 7.4 of the Rust repo):
// the chunk walk 0x10004F94 (chunks padded to even sizes), COMM found by 0x10003170 and its
// fields read by 0x10001674 (checked by 0x100016F4), SSND read by 0x10002FC4 (its offset and
// block size by 0x10001774), the mono read and byte swap 0x10009990, the multichannel
// de-interleave 0x10009DD0.

/// aiff.rs `bad`
func bad(_ msg: String) -> SampleError {
    .aiff(msg)
}

/// The padding after the audio: `CWaveSample` (0x1000A9C0) allocates `2 * frames + 1024` bytes
/// and zeroes them, so 512 zero samples follow the data. (aiff.rs `PADDING`)
public let samplePadding = 512

func be16(_ d: [UInt8], _ at: Int) -> UInt16 {
    UInt16(d[at]) << 8 | UInt16(d[at + 1])
}

func be32(_ d: [UInt8], _ at: Int) -> UInt32 {
    UInt32(d[at]) << 24 | UInt32(d[at + 1]) << 16 | UInt32(d[at + 2]) << 8 | UInt32(d[at + 3])
}

/// Whether the DLL sees the sample rate as zero. `sub_10001674` (0x100016B2..0x100016DE) converts
/// the 80-bit rate with `fistp` under a truncating control word (|0xC00) into a 64-bit slot and
/// keeps the low 32 bits; `sub_100016F4` rejects 0. So a rate below 1 Hz (it truncates to 0) is
/// rejected too, and so is one whose integer has zero low 32 bits (2^32), or one that does not
/// fit 63 bits (the integer indefinite 0x8000000000000000, an infinity or a NaN).
/// `r` holds exactly 10 bytes. (aiff.rs `rate_is_zero`)
func rateIsZero(_ r: [UInt8]) -> Bool {
    let exp = Int32(be16(r, 0) & 0x7FFF)
    var mant: UInt64 = 0
    for i in 2..<10 {
        mant = mant << 8 | UInt64(r[i])
    }
    let e = exp - 16383
    if e < 0 {
        return true  // |value| < 1 (or the mantissa is zero with a small exponent)
    }
    if e >= 63 {
        return true  // overflow of the 64-bit integer: the indefinite, low dword 0
    }
    return UInt32(truncatingIfNeeded: mant >> UInt64(63 - e)) == 0  // `as u32`
}

/// The id as text for messages (Rust's `String::from_utf8_lossy`; ids here are ASCII).
func idText(_ id: [UInt8]) -> String {
    String(decoding: id, as: UTF8.self)
}

/// One search of the chunk walk `sub_10004F94` for `id`: the offset of the first chunk header
/// with that id, or nil when the walk reaches the FORM's end (`formEnd`, the FORM size + 8,
/// 32-bit) first.
///
/// The DLL reads the first header at 12 unchecked (0x10005071), then on a mismatch moves to
/// `pos + size + 8`, +1 after an odd size (0x100050B1..0x100050CA), all in wrapping 32-bit
/// arithmetic, and stops unfound when `pos + 8 >= formEnd` as signed integers
/// (0x100050CD..0x100050D6, the `jge` at 0x100050D6). No chunk size is compared with the stream,
/// and the memory stream has no bounds check, so a header the DLL would read outside the file is
/// an out-of-bounds read there; this reader rejects the file instead. A walk that comes back to
/// a position (a size of -8, or -9 with the pad) never ends in the DLL; it is rejected too.
/// (aiff.rs `find`)
func find(_ d: [UInt8], _ id: [UInt8], _ formEnd: UInt32) throws(SampleError) -> Int? {
    var pos: UInt32 = 12
    // Every header read lies in the file, so more steps than the file has bytes repeat one.
    for _ in 0..<d.count {
        let p = Int(pos)
        guard p + 8 <= d.count else {  // Rust `d.get(p..p + 8)`
            throw bad(
                "the \(idText(id)) chunk search reads a chunk header outside the file (at 0x\(String(pos, radix: 16)))"
            )
        }
        if Array(d[p..<(p + 4)]) == id {
            return p
        }
        let size = be32(d, p + 4)
        pos = pos &+ size &+ 8 &+ (size & 1)
        if Int32(bitPattern: pos &+ 8) >= Int32(bitPattern: formEnd) {
            return nil
        }
    }
    throw bad("the \(idText(id)) chunk search never ends (a chunk size sends it back)")
}

/// Parses an AIFF file into its channel 0 samples, `frames` of them, then `samplePadding`
/// zeros. (aiff.rs `parse`)
func parseAiff(_ d: [UInt8]) throws(SampleError) -> [Int16] {
    // sub_100054D4 accepts the header when its id is "FORM" and its size is at least 4
    // (unsigned, 0x1000550C); the FORM type is decoded but never compared (task-155).
    if d.count < 12 || Array(d[0..<4]) != Array("FORM".utf8) {
        throw bad("not an AIFF file (no FORM header)")
    }
    let formSize = be32(d, 4)
    if formSize < 4 {
        throw bad("not an AIFF file (the FORM size is below 4)")
    }
    let formEnd = formSize &+ 8

    // COMM and SSND are each found by their own walk from the file's start, which stops at the
    // first chunk with the id, so nothing after it is read: junk after SSND is ignored. The
    // COMM fields are read from the file at the chunk's start, whatever its size: the
    // Metallicon mod's AIFFs have a 12-byte COMM (a 4-byte rate field) and the DLL reads the 18
    // bytes straight through into the SSND header (task-032).
    guard let commAt = try find(d, Array("COMM".utf8), formEnd) else {
        throw bad("missing COMM chunk")
    }
    let comm = Array(d[(commAt + 8)...])
    // Likewise the audio: sub_10002FC4 reads the SSND offset and block size, skips the offset,
    // then reads `2 * frames` bytes from the stream (0x10003060..0x1000306F) with no check
    // against the chunk's size. The 8tRack and DJ Turn's MOD mods have a TR808BD.aif whose FORM
    // and SSND sizes are stale (smaller than the audio that follows), and the DLL plays the
    // whole sample (task-058); Black_Steel.rbm and others have an SSND size 8 short, then 8
    // bytes the walk would take for a chunk header (task-155).
    guard let ssndAt = try find(d, Array("SSND".utf8), formEnd) else {
        throw bad("missing SSND chunk")
    }
    let ssnd = d[(ssndAt + 8)...]

    if comm.count < 18 {
        throw bad(
            "the COMM chunk is shorter than 18 bytes and the file ends before 18 bytes of it are available"
        )
    }
    let channels = Int(be16(comm, 0))
    let frames = Int(be32(comm, 2))
    let bits = be16(comm, 6)
    // sub_100016F4 rejects a zero channel count, frame count or sample rate, and a depth
    // outside 8..=32. The rate (an 80-bit extended float) is otherwise ignored; it is tested
    // as the integer sub_10001674 makes of it (see `rateIsZero`).
    if channels == 0 || frames == 0 || !(8...32).contains(bits) || rateIsZero(Array(comm[8..<18])) {
        throw bad("the COMM chunk is invalid (zero channels, frames or rate, or a bad depth)")
    }
    if bits != 16 {
        throw bad("unsupported sample size: \(bits) bits (only 16-bit is supported)")
    }

    if ssnd.count < 8 {
        throw bad("the SSND chunk is shorter than 8 bytes")
    }
    let s0 = ssnd.startIndex
    // The offset is skipped only when it is positive as a signed 32-bit value
    // (0x1000302D..0x10003033, `test eax,eax; jle`).
    let offset = Int(max(Int32(bitPattern: be32(d, s0)), 0))
    let dataStart = s0 + 8
    guard offset <= d.count - dataStart else {
        throw bad("the SSND offset is past the end of the file")
    }
    let data = d[(dataStart + offset)...]
    let (fc, o1) = frames.multipliedReportingOverflow(by: channels)
    let (need, o2) = fc.multipliedReportingOverflow(by: 2)
    if o1 || o2 {
        throw bad("the frame count overflows")
    }
    if data.count < need {
        throw bad(
            "the file holds \(data.count) bytes of audio after the SSND header, the COMM chunk says \(need)"
        )
    }

    var out: [Int16] = []
    out.reserveCapacity(frames + samplePadding)
    let step = 2 * channels
    var i = data.startIndex
    let end = data.startIndex + need
    while i < end {
        out.append(Int16(bitPattern: UInt16(d[i]) << 8 | UInt16(d[i + 1])))
        i += step
    }
    out += [Int16](repeating: 0, count: samplePadding)
    return out
}
