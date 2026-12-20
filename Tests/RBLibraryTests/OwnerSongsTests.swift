// (spec: "The author's collection renders as
// the original does"): the opt-in check of the author's collection, following the `songs` test of
// the Rust repo's crates/orb-cli/tests/thirdparty.rs against Corpus/refs/thirdparty_songs.json,
// the original DLL's render of each song.
//
// - OPENRB_SONG_DIR: the songs, every file under it (recursively) whose name contains `.rbs` in
//   any case;
// - OPENRB_MOD_DIR: the mods the songs name (recrypted or not);
// - OPENRB_RB20FUL (optional): the key file for mods that are not recrypted.
//
// Each distinct file (by sha256) must be listed in the manifest, by its sha256 and its path under
// the folder. An RBS song is read and written back (the same bytes, or a re-read that is equal),
// its mod is resolved as the app resolves it (`kit(named:in:keyFile:song:)`, which must find the
// file the manifest names), and it is rendered at the manifest's idle count. A 1.x song is
// rendered at idle 0 on the built-in kit. The render's sha256 must equal the manifest's. Skipped
// songs (the original refuses them) are only listed. It runs in release builds, songs in
// parallel:
//
//   OPENRB_SONG_DIR=~/Documents/Rebirth/songs OPENRB_MOD_DIR=~/Documents/Rebirth/mods \
//       swift test -c release --filter OwnerSongsTests

import Foundation
import Testing
@testable import RBEngine
import RBLibrary
import RBMod
import RBSong
import RBTestKit

/// The engine's tables, made once for every render.
let ownerTables = Tables()

func envURL(_ name: String) -> URL? {
    guard let v = ProcessInfo.processInfo.environment[name], !v.isEmpty else { return nil }
    return URL(fileURLWithPath: (v as NSString).expandingTildeInPath)
}

let ownerSongsSkip =
    "set OPENRB_SONG_DIR and OPENRB_MOD_DIR (and OPENRB_RB20FUL for mods that are not recrypted) "
    + "and run `swift test -c release --filter OwnerSongsTests`"

/// The song files under `dir`, as paths relative to it with `/`, sorted by their bytes.
/// (thirdparty.rs `song_files`)
func songFiles(_ dir: URL) -> [String] {
    var out: [String] = []
    func walk(_ d: URL, _ rel: String) {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: d, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey])) ?? []
        for e in items {
            let name = e.lastPathComponent
            let r = rel.isEmpty ? name : "\(rel)/\(name)"
            let v = try? e.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if v?.isDirectory == true {
                walk(e, r)
            } else if v?.isRegularFile == true && name.lowercased().contains(".rbs") {
                out.append(r)
            }
        }
    }
    walk(dir, "")
    return out.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
}

struct ManifestSong: @unchecked Sendable {
    var entry: [String: Any]
    var skipped: Bool
}

/// The manifest by sha256. (thirdparty.rs `songs_manifest`)
func ownerManifest() throws -> [String: ManifestSong] {
    let url = engineRepoRoot.appendingPathComponent("Corpus/refs/thirdparty_songs.json")
    let m = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    var out: [String: ManifestSong] = [:]
    for (key, skipped) in [("songs", false), ("skipped", true)] {
        for e in m[key] as! [[String: Any]] {
            out[e["sha256"] as! String] = ManifestSong(entry: e, skipped: skipped)
        }
    }
    return out
}

/// The kits by mod name: the folder is scanned once (`scan`, as `findInDir` does) and each mod
/// file is opened once (`openMod`, as `kit(named:)` does), with no lock held while it loads.
final class KitCache: @unchecked Sendable {
    let lock = NSLock()
    var kits: [URL: Result<Kit, OpenMessage>] = [:]
    let scanned: [(url: URL, name: String?)]
    let keyFile: URL?

    init(mods: URL, keyFile: URL?) throws {
        scanned = try scan(mods)
        self.keyFile = keyFile
    }

    /// The kit of the mod file `name` in the folder.
    func file(_ name: String) -> Result<Kit, OpenMessage> {
        guard let url = scanned.first(where: { $0.url.lastPathComponent == name })?.url else {
            return .failure(OpenMessage(file: name, reason: "not in OPENRB_MOD_DIR"))
        }
        return load(url)
    }

    /// The kit of a song naming `name`: the built-in kit for "Standard ReBirth", the first
    /// match's (`findInDir`), or nil when no mod has the name.
    func kit(_ name: String) -> Result<Kit, OpenMessage>? {
        if name == standardName { return .success(Kit.builtin()) }
        guard let url = scanned.first(where: { $0.name.map { namesMatch($0, name) } ?? false })?.url
        else { return nil }
        return load(url)
    }

    func load(_ url: URL) -> Result<Kit, OpenMessage> {
        lock.lock()
        let known = kits[url]
        lock.unlock()
        if let known { return known }
        let k: Result<Kit, OpenMessage>
        do {
            k = .success(try openMod(url: url, keyFile: keyFile))
        } catch {
            k = .failure(error)
        }
        lock.lock()
        kits[url] = k
        lock.unlock()
        return k
    }
}

/// (class, detail) of one song. (thirdparty.rs `check_song`)
func checkOwnerSong(_ data: [UInt8], _ m: [String: Any], _ kits: KitCache) -> (String, String) {
    let idle = UInt32(m["idle_blocks"] as? Int ?? 0)
    var detail = ""
    let song: RBEngine.Song
    var kit = Kit.builtin()
    let rb1x = isRb1x(data)
    if rb1x {
        do {
            song = try convert1x(try Song1x.parse(data))
        } catch {
            return ("FAIL-read", "\(error)")
        }
    } else {
        let s: RBSong.Song
        do {
            s = try RBSong.Song.parse(data)
        } catch {
            return ("FAIL-read", "\(error)")
        }
        do {
            let w = try s.write()
            if w != data {
                guard (try? RBSong.Song.parse(w)) == s else {
                    return ("FAIL-write", "the written song differs")
                }
                detail += "not canonical (re-reads equal); "
            }
        } catch {
            return ("FAIL-write", "\(error)")
        }
        do {
            song = try convert(s)
        } catch {
            return ("FAIL-load", "\(error)")
        }
        // as the Rust test: the mod file the original loaded (`--mod`), so that the render
        // compares the engines; the lookup by name is checked apart, and where several mods share
        // the name it may pick another file (byte order, a deliberate difference, mods.rs)
        let want = m["mod"] as? String
        let byName = kits.kit(s.glob.modName)
        if let want {
            switch kits.file(want) {
            case .success(let k): kit = k
            case .failure(let e): return ("FAIL-mod", "\(want): \(e)")
            }
            if case .success(let k)? = byName, k.url?.lastPathComponent != want {
                detail += "the lookup by name picks \(k.url?.lastPathComponent ?? "?") (byte order); "
            } else if byName == nil {
                return ("FAIL-mod-lookup", "mod \(s.glob.modName.debugDescription) is not found by name; the original's is \(want)")
            }
        } else if case .success(let k)? = byName, k.url != nil, k.name == s.glob.modName {
            return ("FAIL-mod-lookup", "mod \(s.glob.modName.debugDescription) resolves to \(k.url!.lastPathComponent); the original has none")
        } else if case .success(let k)? = byName, k.url != nil {
            // the original compares the names exactly (strcmp); the lookup ignores ASCII case,
            // a deliberate difference (mods.rs `names_match`, task-145): a mod found only that
            // way is reported, and the song renders on the built-in kit as the original's did
            detail += "the lookup finds \(k.url!.lastPathComponent) ignoring ASCII case, the original none; "
        } else if s.glob.modName != standardName {
            // the original plays a missing mod's song on the built-in kit ("Standard")
            detail += "mod missing, the built-in kit; "
        }
        detail += "mod \(s.glob.modName.debugDescription); "
    }
    let out: [Int16]
    do {
        out = try exportSong(Engine(ownerTables, Devices.implemented(samples: kit.samples)), song, idle)
    } catch {
        return ("FAIL-render", "\(error)")
    }
    let ours = wavSHA256(out)
    let theirs = m["render_sha256"] as! String
    if ours != theirs {
        return ("FAIL-hash", "\(detail)render \(ours) differs from the original's \(theirs) (idle \(idle))")
    }
    return (rb1x ? "RB1X" : "RBS", detail + "equals the original's render")
}

@Suite struct OwnerSongsTests {
    @Test(
        .enabled(if: envURL("OPENRB_SONG_DIR") != nil && envURL("OPENRB_MOD_DIR") != nil, Comment(rawValue: ownerSongsSkip)),
        .enabled(if: !debugBuild, "the collection renders in release builds: run `swift test -c release`"))
    func everySongRendersAsTheOriginal() throws {
        let start = Date()
        let songs = try #require(envURL("OPENRB_SONG_DIR"))
        let kits = try KitCache(mods: try #require(envURL("OPENRB_MOD_DIR")), keyFile: envURL("OPENRB_RB20FUL"))
        let manifest = try ownerManifest()
        var found: [(sha: String, rel: String, data: [UInt8])] = []
        var seen = Set<String>()
        var unlisted: [String] = []
        let files = songFiles(songs)
        for rel in files {
            let data = [UInt8](try Data(contentsOf: songs.appendingPathComponent(rel)))
            let h = sha256Hex(data)
            let listed = (manifest[h]?.entry["files"] as? [String])?.contains(rel) == true
            if !listed { unlisted.append(rel) }
            if seen.insert(h).inserted { found.append((h, rel, data)) }
        }
        let unique = found
        let lock = NSLock()
        nonisolated(unsafe) var results: [(String, String, String)] = []
        DispatchQueue.concurrentPerform(iterations: unique.count) { i in
            let u = unique[i]
            let r: (String, String)
            switch manifest[u.sha] {
            case .some(let m) where m.skipped:
                r = ("SKIPPED", "the original: \(m.entry["reason"] as? String ?? "?")")
            case .some(let m):
                r = checkOwnerSong(u.data, m.entry, kits)
            case .none:
                r = ("UNLISTED", "not in the manifest")
            }
            lock.lock()
            results.append((u.rel, r.0, r.1))
            if results.count % 100 == 0 {
                print("owner songs: \(results.count) of \(unique.count) after \(Int(Date().timeIntervalSince(start))) s")
            }
            lock.unlock()
        }
        var classes: [String: Int] = [:]
        var problems: [String] = []
        for (rel, c, d) in results.sorted(by: { $0.0 < $1.0 }) {
            classes[c, default: 0] += 1
            if c.hasPrefix("FAIL") {
                problems.append("\(c) \(rel): \(d)")
            }
        }
        let secs = Int(Date().timeIntervalSince(start))
        print("owner songs: \(files.count) files, \(files.count - unique.count) duplicates, \(unique.count) distinct: \(classes.sorted { $0.key < $1.key }) in \(secs) s")
        if !unlisted.isEmpty {
            problems.append("\(unlisted.count) song files are not in Corpus/refs/thirdparty_songs.json: \(unlisted.prefix(20).joined(separator: ", "))")
        }
        #expect(problems.isEmpty, "\(problems.count) problems:\n\(problems.prefix(50).joined(separator: "\n"))")
    }
}
