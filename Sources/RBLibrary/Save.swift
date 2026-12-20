// Saving songs into the library: the file write, ported from
// crates/orb-ui/src/session.rs (`write_file`), and the names and the recovery slot, ported from
// the Rust repo's ios/Library/Sources/OrbLibrary/Library.swift (`SaveTarget`,
// `Library.saveTarget(for:)`, `RecoveryError`, `Recovery`, `RecoverySlot`).

import Foundation

/// A write that failed: the file's name (not its path, which is deep in the app's container)
/// and the system's reason. (`session::write_file`'s message as the Rust app rewords it)
public struct WriteError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The target file's name.
    public let file: String
    /// "cannot write: <the system's reason>", or why the song could not be made into a file.
    public let reason: String

    public init(file: String, reason: String) {
        self.file = file
        self.reason = reason
    }

    public var description: String { "\(file): \(reason)" }
}

/// Writes `bytes` to `url` through a temporary file next to it, renamed over it, so a failed
/// write leaves the old file. (session.rs `write_file`)
public func writeFile(_ url: URL, _ bytes: [UInt8]) throws(WriteError) {
    let tmp = url.path + ".tmp"
    func fail(_ code: Int32) -> WriteError {
        unlink(tmp)
        return WriteError(file: url.lastPathComponent, reason: "cannot write: " + String(cString: strerror(code)))
    }
    // POSIX calls, as Rust's `fs::write` and `fs::rename`: `rename` replaces the target (which
    // FileManager's move refuses), and the reason is the system's, without the folder names
    // Cocoa's messages carry
    let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    if fd < 0 {
        throw fail(errno)
    }
    var at = 0
    while at < bytes.count {
        let n = bytes[at...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if n < 0 {
            if errno == EINTR {
                continue
            }
            let e = errno
            close(fd)
            throw fail(e)
        }
        at += n
    }
    if close(fd) != 0 {
        throw fail(errno)
    }
    if rename(tmp, url.path) != 0 {
        throw fail(errno)
    }
}

/// Where Save As writes the song.
public struct SaveTarget: Equatable, Sendable {
    /// `Songs/<name>.rbs` at the top of the songs folder.
    public let url: URL
    /// Whether a file is there already: the app asks before replacing it.
    public let exists: Bool
}

extension Library {
    /// The file Save As writes for the typed `name`: spaces around it are trimmed, `/` and `:`
    /// (which a file name cannot hold) become `-`, and `.rbs` is added unless the name ends in
    /// it in any case. Nil for a name that is empty once trimmed.
    public func saveTarget(for name: String) -> SaveTarget? {
        var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if base.lowercased().hasSuffix(".rbs") { base = String(base.dropLast(4)) }
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        // a name of dots only ("." or "..") is no file name
        if base.isEmpty || base.allSatisfy({ $0 == "." }) { return nil }
        let dir = folder(.song)
        let wanted = base + ".rbs"
        // a file there of the same name in another case is that file (the iPad's file system
        // ignores case): the target keeps its name
        if let there = files(of: .song, in: dir).first(where: {
            $0.lastPathComponent.compare(wanted, options: .caseInsensitive) == .orderedSame
        }) {
            return SaveTarget(url: dir.appendingPathComponent(there.lastPathComponent), exists: true)
        }
        let url = dir.appendingPathComponent(wanted)
        return SaveTarget(url: url, exists: FileManager.default.fileExists(atPath: url.path))
    }
}

public enum RecoveryError: Error, Equatable {
    /// The song's file is not in the library: the slot records paths relative to its root.
    case outsideLibrary(String)
}

/// What the recovery slot holds: the copy of the changed song and the file it belongs to.
public struct Recovery: Equatable, Sendable {
    /// The copy's bytes (`.Recovery/song.rbs`).
    public let copy: URL
    /// The song's own file, or nil when it had none or that file is gone.
    public let original: URL?
}

/// The recovery copy's one slot: `.Recovery/song.rbs`, the changed song, and
/// `.Recovery/song.json`, the file it belongs to relative to the library's root. The folder is
/// hidden, so neither the Files app nor the library lists it.
public struct RecoverySlot: Sendable {
    public let library: Library

    public init(library: Library) {
        self.library = library
    }

    public var folder: URL { library.root.appendingPathComponent(".Recovery", isDirectory: true) }
    /// Where the app writes the song's copy, after `prepare`.
    public var copy: URL { folder.appendingPathComponent("song.rbs") }
    private var info: URL { folder.appendingPathComponent("song.json") }

    private struct Info: Codable {
        let original: String?
    }

    /// Makes the folder for a copy.
    public func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Records the file the copy belongs to (nil: none). An original outside the library is
    /// refused.
    public func record(original: URL?) throws {
        var relative: String?
        if let original {
            let root = library.root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            let path = original.resolvingSymlinksInPath().standardizedFileURL.path
            guard path.hasPrefix(root) else {
                throw RecoveryError.outsideLibrary(original.lastPathComponent)
            }
            relative = String(path.dropFirst(root.count))
        }
        try prepare()
        let data = try JSONEncoder().encode(Info(original: relative))
        try data.write(to: info, options: .atomic)
    }

    /// The slot's copy and its original, or nil when there is no complete slot (no copy, or no
    /// record of its original). An original that no longer exists reads as nil.
    public func read() -> Recovery? {
        guard FileManager.default.fileExists(atPath: copy.path),
            let data = try? Data(contentsOf: info),
            let decoded = try? JSONDecoder().decode(Info.self, from: data)
        else { return nil }
        let original = decoded.original
            .map { library.root.appendingPathComponent($0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        return Recovery(copy: copy, original: original)
    }

    /// Whether anything is in the slot (a complete slot or a part of one).
    public var isEmpty: Bool { !FileManager.default.fileExists(atPath: folder.path) }

    /// Empties the slot.
    public func drop() {
        try? FileManager.default.removeItem(at: folder)
    }
}
