// Finding a song's mod in the library's `Mods/` folder. Follows
// crates/orb-cli/src/mods.rs (`byte_order`, `scan`, `names_match`, `find_preferring`).
//
// The song's GLOB names a mod ("Standard ReBirth" is the built-in kit). The original looks the
// name up with `strcmp` against each mod's INFO menu name (`sub_4155D1`); the Rust clone, and so
// this port, compares the INFO name only, ignoring ASCII case, and never a file name. When several
// mods carry the name, the file whose name sorts first by its bytes wins.

import Foundation
import RBMod

/// The mod folder could not be read.
public struct ModFolderError: Error, Equatable, CustomStringConvertible {
    public let folder: String
    public let reason: String

    public var description: String {
        "\(folder): cannot read the mod folder: \(reason)"
    }
}

/// The bytes of a URL's file name, as the file system gives them.
func nameBytes(_ url: URL) -> [UInt8] {
    Array(url.lastPathComponent.utf8)
}

/// The order of the mod files of a folder: the bytes of the file names, a plain `strcmp`; no
/// Unicode folding, no locale. The file whose name sorts first owns an INFO name that several
/// mods share (`AXIOM.rbm` before `axiom(b3).rbm`). Ties (equal names) fall back to the whole
/// path. (mods.rs `byte_order`)
public func byteOrder(_ a: URL, _ b: URL) -> Bool {
    let (x, y) = (nameBytes(a), nameBytes(b))
    if x != y {
        return x.lexicographicallyPrecedes(y)
    }
    return Array(a.path.utf8).lexicographicallyPrecedes(Array(b.path.utf8))
}

/// The INFO menu name of the mod at `url`, read through `Walk`: only the chunk headers, the
/// start of each embedded file's name and the INFO body are read, never the samples. Nil for a
/// file that is no mod or has no INFO.
public func modName(_ url: URL) -> String? {
    guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? h.close() }
    guard let size = try? h.seekToEnd() else { return nil }
    var w = Walk(size: Int(size))
    while case .bytes(let at, let len) = w.want() {
        guard (try? h.seek(toOffset: UInt64(at))) != nil,
            let d = try? h.read(upToCount: len), d.count == len
        else { return nil }
        do {
            try w.feed([UInt8](d))
        } catch {
            return nil
        }
    }
    return (try? w.finish())?.info?.name
}

/// The `.rbm` files (extension in any case) at the top of `dir` in `byteOrder`, each with its
/// INFO menu name when it has one. (mods.rs `scan`)
public func scan(_ dir: URL) throws(ModFolderError) -> [(url: URL, name: String?)] {
    let all: [URL]
    do {
        all = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey])
    } catch {
        throw ModFolderError(folder: dir.lastPathComponent, reason: error.localizedDescription)
    }
    let files = all.filter {
        (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && $0.pathExtension.lowercased() == "rbm"
    }
    // a file that is no mod has no name and matches nothing
    return files.sorted(by: byteOrder).map { ($0, modName($0)) }
}

/// Whether a mod's INFO name `info` is the name `want` a song gives: equal ignoring ASCII case
/// only (a non-ASCII letter compares exactly). (mods.rs `names_match`)
public func namesMatch(_ info: String, _ want: String) -> Bool {
    let (a, b) = (Array(info.unicodeScalars), Array(want.unicodeScalars))
    func fold(_ u: Unicode.Scalar) -> UInt32 {
        (0x41...0x5A).contains(u.value) ? u.value + 0x20 : u.value
    }
    return a.count == b.count && zip(a, b).allSatisfy { fold($0) == fold($1) }
}

/// The mod called `name` in `dir`: `preferred` (a file name) when it is in `dir` and its INFO
/// name matches, else the first match in `byteOrder`. A file name never matches.
/// (mods.rs `find_preferring`)
public func findPreferring(_ dir: URL, _ name: String, _ preferred: String?) throws(ModFolderError) -> URL? {
    let found = try scan(dir).filter { $0.name.map { namesMatch($0, name) } ?? false }.map(\.url)
    let pref = preferred.flatMap { f in found.first { $0.lastPathComponent == f } }
    return pref ?? found.first
}

/// `findPreferring` with no preference: the app keeps none. (mods.rs `find_in_dir`)
public func findInDir(_ dir: URL, _ name: String) throws(ModFolderError) -> URL? {
    try findPreferring(dir, name, nil)
}
