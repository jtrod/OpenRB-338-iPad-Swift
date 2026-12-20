// Errors. Follows crates/rbs/src/lib.rs (`Error`, `err`, `tag_str`).

/// A malformed input or an unwritable model: the chunk, the absolute file offset, the reason.
/// (lib.rs `Error`)
public struct SongError: Error, Equatable, Sendable, CustomStringConvertible {
    public var chunk: String
    public var offset: Int
    public var msg: String

    public init(chunk: String, offset: Int, msg: String) {
        self.chunk = chunk
        self.offset = offset
        self.msg = msg
    }

    public var description: String {
        "chunk \(chunk) at offset \(offset): \(msg)"
    }
}

/// lib.rs `err`: the chunk name with trailing whitespace trimmed (Rust `trim_end`).
func err(_ chunk: String, _ offset: Int, _ msg: String) -> SongError {
    var name = Substring(chunk)
    while let last = name.last, last.isWhitespace {
        name = name.dropLast()
    }
    return SongError(chunk: String(name), offset: offset, msg: msg)
}

/// A tag for messages: trailing spaces trimmed, non-printable bytes escaped as Rust's
/// `std::ascii::escape_default` does. (lib.rs `tag_str`)
func tagStr(_ tag: [UInt8]) -> String {
    let n = (tag.lastIndex(where: { $0 != UInt8(ascii: " ") }) ?? -1) + 1
    var out = ""
    for c in tag[..<n] {
        out += escapeDefault(c)
    }
    return out
}

/// Rust's `std::ascii::escape_default` of one byte.
func escapeDefault(_ c: UInt8) -> String {
    switch c {
    case UInt8(ascii: "\t"): return "\\t"
    case UInt8(ascii: "\r"): return "\\r"
    case UInt8(ascii: "\n"): return "\\n"
    case UInt8(ascii: "\\"): return "\\\\"
    case UInt8(ascii: "'"): return "\\'"
    case UInt8(ascii: "\""): return "\\\""
    case 0x20...0x7e: return String(UnicodeScalar(c))
    default:
        let hex: [Character] = Array("0123456789abcdef")
        return "\\x" + String(hex[Int(c >> 4)]) + String(hex[Int(c & 0xf)])
    }
}
