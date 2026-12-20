// spec, "A song saved without a
// change", on the whole corpus. Every RBS song of Corpus/songs/ is opened in a session (with
// the built-in kit, so that the drum machines are devices, not placeholders), followed for 3
// engine calls and played for 3 more, as the Rust test `saving_an_unedited_corpus_song_writes_
// the_engine_tracks` (crates/orb-ui/tests/menu.rs) does, and saved with no edit. Then:
//
// - the saved file's tracks are the engine's lists (`assert_engine_tracks`);
// - it re-reads to the same song: a 4.2 file is the file as read with only its tracks
//   replaced, byte for byte; an older one (written as 4.2) loads to the same engine song but
//   for its tracks and their batches, which the save normalizes (the Rust test's comparison);
// - every song the manifest has renders, saved, to the manifest's sha256;
// - the songs whose saved file is the original file byte for byte are counted.
//
// The 4.2 files whose tracks the save changes are those whose events the engine reorders or
// drops (a tick's events reversed, rejected events gone; menu.rs `track_sets`). On 2026-12-12:
// 184 songs, 17 of them older than 4.2, the 165 of the manifest rendered to its sha256, and 3
// saved byte for byte. In a release build: the renders are 41 minutes of audio.

import Foundation
import RBEngine
import RBLibrary
import RBPlayer
import RBSong
import RBTestKit
import Testing

@testable import RBPanel

/// Every `.rbs` file under Corpus/songs, in path order.
private func corpusSongFiles() -> [URL] {
    let root = engineRepoRoot.appendingPathComponent("Corpus/songs")
    let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    var out: [URL] = []
    while let u = e?.nextObject() as? URL {
        if u.pathExtension.lowercased() == "rbs" {
            out.append(u)
        }
    }
    return out.sorted { $0.path < $1.path }
}

@Suite struct SaveCorpusTests {
    @Test(.enabled(if: !debugBuild, "41 minutes of audio: run `swift test -c release`"))
    func every_corpus_song_saved_unedited_reads_and_renders_the_same() throws {
        let files = corpusSongFiles()
        #expect(files.count > 40, "\(files.count) songs")
        let manifest = Dictionary(
            corpusEntries(["diag", "shipped", "app"]).map { ($0.song, $0) },
            uniquingKeysWith: { a, _ in a })
        var different: [String] = []
        var (older, identical, rendered, refused) = (0, 0, 0, 0)
        var buf: [Int16] = []
        for url in files {
            let rel = String(url.path.dropFirst(engineRepoRoot.path.count + 1))
            let data = [UInt8](try Data(contentsOf: url))
            // a song the load refuses is no song to save (the library shows why)
            guard let opened = try? openSong(data: data, label: url.lastPathComponent),
                !opened.isRb1x
            else {
                refused += 1
                continue
            }
            let (link, audio) = Link.make(sessionTables, kit)
            let session = SongSession(link: link)
            var panel = Panel()
            try session.open(opened, path: url, samples: kit, &panel)
            buf = [Int16](repeating: 0, count: 2 * audio.callFrames)
            // followed for 3 calls, then 3 calls playing
            for i in 0..<6 {
                if i == 3 {
                    panel.press("transport.play", 0)
                }
                audio.renderI16(&buf)
                session.sync(&panel)
            }
            #expect(panel.transport.playing, "\(rel)")
            #expect(!session.modified, "\(rel): an unedited song is not modified")
            let bytes = try session.song_bytes(panel, file: url.lastPathComponent)
            let song = try RBSong.Song.parse(bytes)
            var expected = RBSong.Song.empty()
            set_engine_tracks(&expected, (0..<trackCount).map {
                Array(audio.currentSong.frame.seq.events($0))
            })
            if song.tracks != expected.tracks {
                different.append("\(rel): the tracks are not the engine's")
            }
            if bytes == data {
                identical += 1
            }
            var a = try RBSong.Song.parse(data)
            if (a.head.major, a.head.minor, a.head.revision) == (4, 2, 0) {
                // Only the tracks may change in an unedited 4.2 file.
                a.tracks = song.tracks
                if bytes != (try a.write()) {
                    different.append("\(rel): the bytes differ")
                }
            } else {
                // An older file is saved with the converted device values.
                older += 1
                var y = try convert(song)
                let x = opened.song
                y.tracks = x.tracks
                y.batches = x.batches
                if x != y {
                    different.append("\(rel): loads differently")
                }
            }
            if let e = manifest[rel] {
                let out = try exportSong(
                    Engine(sessionTables, Devices.implemented(samples: kit)), try convert(song),
                    e.idleBlocks)
                if wavSHA256(out) != e.wavSHA256 {
                    different.append("\(rel): renders otherwise than the manifest")
                }
                rendered += 1
            }
        }
        #expect(different.isEmpty, "\(different.count) of \(files.count) songs differ:\n\(different.joined(separator: "\n"))")
        #expect(rendered == manifest.count, "every manifest song rendered")
        print(
            "SaveCorpusTests: \(files.count) songs, \(refused) not opened, \(older) older than 4.2, "
                + "\(rendered) rendered against the manifest, \(identical) saved byte for byte")
    }
}
