// IFF helpers. Follows crates/rbs/src/lib.rs, section "IFF helpers" (`RawChunk`, `read_chunks`,
// `chunk`, `cat`).

/// lib.rs `RawChunk`. The body is a copy, indexed from 0.
struct RawChunk {
    var tag: [UInt8]
    /// Absolute file offset of the chunk body.
    var start: Int
    var body: [UInt8]
}

/// Splits `data[pos..<end]` into chunks. `parent` names the container for errors.
/// (lib.rs `read_chunks`)
func readChunks(_ data: [UInt8], _ pos: Int, _ end: Int, _ parent: String) throws(SongError)
    -> [RawChunk]
{
    let r = ByteReader(data, chunk: parent, base: 0)
    var pos = pos
    var out: [RawChunk] = []
    while pos < end {
        if pos + 8 > end {
            throw err(parent, pos, "truncated chunk header")
        }
        let tag = try r.bytes(pos, 4)
        let size = Int(try r.u32(pos + 4))
        let start = pos + 8
        let (e, overflow) = start.addingReportingOverflow(size)
        if overflow || e > end {
            throw err(tagStr(tag), pos, "chunk of \(size) bytes overruns its parent")
        }
        out.append(RawChunk(tag: tag, start: start, body: try r.bytes(start, size)))
        pos = start + size
        if size & 1 == 1 {
            if pos >= end {
                throw err(tagStr(tag), pos, "missing pad byte")
            }
            if try r.u8(pos) != 0 {
                throw err(tagStr(tag), pos, "nonzero pad byte")
            }
            pos += 1
        }
    }
    return out
}

/// lib.rs `chunk`
func chunk(_ tag: [UInt8], _ body: [UInt8]) -> [UInt8] {
    var v: [UInt8] = []
    v.reserveCapacity(body.count + 9)
    v += tag
    v += UInt32(truncatingIfNeeded: body.count).bigEndianBytes  // `body.len() as u32`
    v += body
    if body.count & 1 == 1 {
        v.append(0)
    }
    return v
}

/// lib.rs `cat`
func cat(_ kind: [UInt8], _ children: [[UInt8]]) -> [UInt8] {
    var body = kind
    for c in children {
        body += c
    }
    return chunk(tag("CAT "), body)
}

/// The bytes of a four-character tag such as `"HEAD"`.
func tag(_ s: StaticString) -> [UInt8] {
    s.withUTF8Buffer { Array($0) }
}
