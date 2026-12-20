// Bounds-checked reads. The Rust code (crates/rbs/src/lib.rs)
// indexes slices after checking sizes and would panic on a missed check; here every read
// checks its bounds and throws, so a malformed file is an error value and never a trap.

/// Big-endian reads over a byte array. Offsets are relative to the array; `base` is the
/// array's absolute file offset, used in error messages, and `chunk` names it.
struct ByteReader {
    let bytes: [UInt8]
    let chunk: String
    let base: Int

    init(_ bytes: [UInt8], chunk: String, base: Int) {
        self.bytes = bytes
        self.chunk = chunk
        self.base = base
    }

    var count: Int { bytes.count }

    func bytes(_ off: Int, _ n: Int) throws(SongError) -> [UInt8] {
        guard off >= 0, n >= 0, off <= bytes.count, n <= bytes.count - off else {
            throw err(chunk, base + off, "read of \(n) bytes past the end (\(bytes.count) bytes)")
        }
        return Array(bytes[off..<(off + n)])
    }

    func u8(_ off: Int) throws(SongError) -> UInt8 {
        guard off >= 0, off < bytes.count else {
            throw err(chunk, base + off, "read of 1 byte past the end (\(bytes.count) bytes)")
        }
        return bytes[off]
    }

    /// lib.rs `get_u32`
    func u32(_ off: Int) throws(SongError) -> UInt32 {
        let b = try bytes(off, 4)
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }

    /// A zero-terminated latin-1 string in a field of `size` bytes. (lib.rs `get_z`)
    func z(_ off: Int, _ size: Int) throws(SongError) -> String {
        latin1(try bytes(off, size))
    }
}

/// The bytes up to the first zero (or all of them) as latin-1. (lib.rs `get_z`, without the
/// read)
func latin1(_ b: [UInt8]) -> String {
    let n = b.firstIndex(of: 0) ?? b.count
    var s = String.UnicodeScalarView()
    for c in b[..<n] {
        s.append(Unicode.Scalar(c))
    }
    return String(s)
}

extension UInt32 {
    var bigEndianBytes: [UInt8] {
        [
            UInt8(truncatingIfNeeded: self >> 24), UInt8(truncatingIfNeeded: self >> 16),
            UInt8(truncatingIfNeeded: self >> 8), UInt8(truncatingIfNeeded: self),
        ]
    }
}
