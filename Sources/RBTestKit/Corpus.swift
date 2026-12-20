// The helpers that the engine and player tests share, as the Rust
// repo's crates/orb-testkit and the tests' common/mod.rs: the repository root, the corpus
// manifest and its songs, the built-in kit, and the build flag. Moved from RBEngineTests
// (TablesTests.swift, CorpusFrameTests.swift, CorpusGoldenTests.swift, Kit.swift).

import CryptoKit
import Foundation
import RBEngine
import RBMod
import RBSong

/// The repository: three folders above this file (Sources/RBTestKit/Corpus.swift).
public let engineRepoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// The build is a debug build: the shipped set is skipped.
#if DEBUG
public let debugBuild = true
#else
public let debugBuild = false
#endif

/// One render of the manifest.
public struct CorpusEntry: Sendable {
    public var set: String
    public var name: String
    /// The song file, relative to the repository.
    public var song: String
    public var frames: Int
    public var idleBlocks: UInt32
    public var wavSHA256: String
    /// The FLAC reference under Corpus/refs/, when the corpus has one.
    public var flac: String?

    /// `set/name`, the test argument's description.
    public var label: String { "\(set)/\(name)" }
}

/// The manifest's sets, by name, each in name order (the Rust test's `serde_json` map order).
public let corpusManifest: [String: [CorpusEntry]] = {
    let url = engineRepoRoot.appendingPathComponent("Corpus/refs/manifest.json")
    let m = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    var out: [String: [CorpusEntry]] = [:]
    for set in ["diag", "shipped", "app"] {
        guard let entries = m[set] as? [String: [String: Any]] else { continue }
        out[set] = entries.keys.sorted().map { name in
            let e = entries[name]!
            let song = e["song"] as! String
            precondition(song.hasPrefix("tests/"))
            return CorpusEntry(
                set: set, name: name, song: "Corpus/" + song.dropFirst("tests/".count),
                frames: e["frames"] as! Int, idleBlocks: UInt32(e["idle_blocks"] as! Int),
                wavSHA256: e["wav_sha256"] as! String, flac: e["flac"] as? String)
        }
    }
    return out
}()

/// The entries of `sets`, in order.
public func corpusEntries(_ sets: [String]) -> [CorpusEntry] {
    sets.flatMap { corpusManifest[$0] ?? [] }
}

/// The entry `name` of `set`.
public func corpusEntry(_ set: String, _ name: String) -> CorpusEntry {
    corpusManifest[set]!.first { $0.name == name }!
}

/// The engine's song of an entry. (corpus_frame.rs `song`)
public func corpusSong(_ e: CorpusEntry) -> RBEngine.Song {
    let url = engineRepoRoot.appendingPathComponent(e.song)
    let data = [UInt8](try! Data(contentsOf: url))
    return try! convert(try! RBSong.Song.parse(data))
}

/// The sha256 of a WAV file's bytes, in hex.
public func wavSHA256(_ samples: [Int16]) -> String {
    SHA256.hash(data: wavBytes(samples)).map { String(format: "%02x", $0) }.joined()
}

/// The built-in samples: the kit the standard mod carries (`Standard.rbm`, the samples of the
/// original's ReBirth.dll byte for byte), so the tests need no file of the original. Loaded once
/// per test process. (common `samples`)
public let kit: SampleSet = try! Standard.builtinSamples()
