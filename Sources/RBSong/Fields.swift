// Field handling. Follows crates/rbs/src/lib.rs, section "field handling" (`get_u32` and
// `get_z` are in ByteReader.swift; `put_z`, `raw_or`, `check_size` are here).
//
// The writer side indexes a chunk's raw copy directly: the copy is either the body that was
// read, whose size `checkSize` fixed, or the zeroed body of `rawOr`, so its size is always the
// chunk's.

/// Writes `s` into the field at `off` of `size` bytes, zero-padded, unless the field already
/// decodes to `s` (then the bytes after its terminator stay as read). (lib.rs `put_z`)
func putZ(_ raw: inout [UInt8], _ off: Int, _ size: Int, _ s: String, _ chunk: String)
    throws(SongError)
{
    // Compared by Unicode scalars, as Rust compares strings, not by Swift's canonical
    // equivalence.
    if Array(latin1(Array(raw[off..<(off + size)])).unicodeScalars) == Array(s.unicodeScalars) {
        return
    }
    var b: [UInt8] = []
    for c in s.unicodeScalars {
        guard c.value <= 0xff else {
            throw err(chunk, 0, "string \(debugQuoted(s)) is not latin-1")
        }
        b.append(UInt8(truncatingIfNeeded: c.value))
    }
    if b.count > size - 1 {
        throw err(chunk, 0, "string \(debugQuoted(s)) longer than \(size - 1)")
    }
    b += [UInt8](repeating: 0, count: size - b.count)
    raw.replaceSubrange(off..<(off + size), with: b)
}

/// A string in quotes, for messages (Rust's `{:?}`).
func debugQuoted(_ s: String) -> String {
    s.debugDescription
}

/// The raw bytes of a chunk, or a zeroed chunk of `size` for a model built from scratch.
/// (lib.rs `raw_or`)
func rawOr(_ raw: [UInt8], _ size: Int) -> [UInt8] {
    raw.isEmpty ? [UInt8](repeating: 0, count: size) : raw
}

/// lib.rs `check_size`
func checkSize(_ name: String, _ start: Int, _ body: [UInt8], _ want: Int) throws(SongError) {
    if body.count != want {
        throw err(name, start - 8, "size \(body.count) but \(want) expected")
    }
}

/// A model array of the wrong length, which Rust's fixed-size arrays rule out by type.
func checkCount(_ name: String, _ what: String, _ count: Int, _ want: Int) throws(SongError) {
    if count != want {
        throw err(name, 0, "\(count) \(what) but \(want) expected")
    }
}
