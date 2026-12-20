// the file write (session.rs `write_file`), and the
// save tests of the Rust repo's ios/Library/Tests/OrbLibraryTests/LibraryTests.swift.

import Foundation
import Testing

@testable import RBLibrary

// MARK: - The write

@Test func aWriteReplacesTheFileWhole() throws {
    let f = try Fixture()
    let url = try f.write("x.rbs", "a much longer old content")
    try writeFile(url, Array("new".utf8))
    #expect(try Data(contentsOf: url) == Data("new".utf8))
    // no temporary file left beside it
    #expect(!FileManager.default.fileExists(atPath: url.path + ".tmp"))
    // a new file too
    let other = f.elsewhere.appendingPathComponent("y.rbs")
    try writeFile(other, [1, 2, 3])
    #expect(try Data(contentsOf: other) == Data([1, 2, 3]))
}

@Test func aWriteIntoAMissingFolderNamesTheFileNotTheFolder() throws {
    let f = try Fixture()
    let url = f.elsewhere.appendingPathComponent("Missing").appendingPathComponent("x.rbs")
    do {
        try writeFile(url, [1])
        Issue.record("the write did not fail")
    } catch {
        #expect(error.file == "x.rbs")
        #expect(error.description.hasPrefix("x.rbs: cannot write: "), "\(error)")
        #expect(!error.description.contains("Missing"), "\(error)")
        #expect(!error.description.contains(f.base.path), "\(error)")
    }
}

// MARK: - Save As's names

@Test func saveTargetNames() throws {
    let f = try Fixture()
    let songs = f.library.folder(.song)
    func name(_ typed: String) -> String? { f.library.saveTarget(for: typed)?.url.lastPathComponent }
    #expect(name("Night Ride") == "Night Ride.rbs")
    #expect(name("  Night Ride \n") == "Night Ride.rbs")
    #expect(name("") == nil)
    #expect(name("   ") == nil)
    #expect(name(" .rbs ") == nil)
    #expect(name("..") == nil)
    #expect(name("a/b:c") == "a-b-c.rbs")
    #expect(name("Track.rbs") == "Track.rbs")
    #expect(name("Track.RBS") == "Track.rbs")
    #expect(name("Track.rbm") == "Track.rbm.rbs")
    let t = try #require(f.library.saveTarget(for: "Night Ride"))
    #expect(t.url.deletingLastPathComponent().standardizedFileURL == songs.standardizedFileURL)
    #expect(!t.exists)
    try f.write("Night Ride.rbs", "x", in: songs)
    #expect(f.library.saveTarget(for: "Night Ride")?.exists == true)
    // the same name in another case is that file, under its own name
    let other = try #require(f.library.saveTarget(for: "night ride.RBS"))
    #expect(other.exists && other.url.lastPathComponent == "Night Ride.rbs")
    // a song of that name in a subfolder is not the target
    try f.write("Deep.rbs", "x", in: songs.appendingPathComponent("Pack"))
    #expect(f.library.saveTarget(for: "Deep")?.exists == false)
}

// MARK: - The recovery slot

@Test func recoveryOfASongWithAFile() throws {
    let f = try Fixture()
    let slot = RecoverySlot(library: f.library)
    #expect(slot.read() == nil && slot.isEmpty)
    let song = try f.write("x.rbs", "song", in: f.library.folder(.song).appendingPathComponent("Pack"))
    try slot.record(original: song)
    try Data("copy".utf8).write(to: slot.copy)
    let r = try #require(slot.read())
    #expect(r.copy == slot.copy)
    #expect(r.original?.resolvingSymlinksInPath() == song.resolvingSymlinksInPath())
    let json = try String(contentsOf: slot.folder.appendingPathComponent("song.json"), encoding: .utf8)
    #expect(json.contains("Songs\\/Pack\\/x.rbs") || json.contains("Songs/Pack/x.rbs"))
    // the original gone: restored with no file
    try FileManager.default.removeItem(at: song)
    #expect(try #require(slot.read()).original == nil)
    slot.drop()
    #expect(slot.read() == nil && slot.isEmpty)
}

@Test func recoveryOfASongWithNoFile() throws {
    let f = try Fixture()
    let slot = RecoverySlot(library: f.library)
    try slot.record(original: nil)
    // no copy yet: nothing to restore
    #expect(slot.read() == nil)
    #expect(!slot.isEmpty)
    try Data("copy".utf8).write(to: slot.copy)
    #expect(slot.read() == Recovery(copy: slot.copy, original: nil))
}

@Test func recoveryRefusesAnOriginalOutsideTheLibrary() throws {
    let f = try Fixture()
    let slot = RecoverySlot(library: f.library)
    let outside = try f.write("y.rbs", "song")
    #expect(throws: RecoveryError.outsideLibrary("y.rbs")) { try slot.record(original: outside) }
    #expect(slot.isEmpty)
}

@Test func theLibraryNeverListsTheRecoveryFolder() throws {
    let f = try Fixture()
    let slot = RecoverySlot(library: f.library)
    try f.write("a.rbs", "1", in: f.library.folder(.song))
    try slot.record(original: nil)
    try Data("copy".utf8).write(to: slot.copy)
    // even a slot put under Songs by mistake stays hidden
    try f.write("song.rbs", "x", in: f.library.folder(.song).appendingPathComponent(".Recovery"))
    #expect(f.names(.song) == ["a"])
    #expect(f.names(.mod) == [])
}
