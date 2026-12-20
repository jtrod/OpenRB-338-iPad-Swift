// the tests of the Rust repo's
// ios/Library/Tests/OrbLibraryTests/LibraryTests.swift, without the save ones (change three).

import Foundation
import Testing

@testable import RBLibrary

/// A library in a fresh temporary folder, with a scratch folder for files from "elsewhere".
struct Fixture {
    let base: URL
    let library: Library
    let elsewhere: URL

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("rb-library-\(UUID().uuidString)", isDirectory: true)
        library = Library(root: base.appendingPathComponent("Documents", isDirectory: true))
        elsewhere = base.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try library.prepare()
    }

    @discardableResult
    func write(_ name: String, _ text: String, in dir: URL? = nil) throws -> URL {
        let url = (dir ?? elsewhere).appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func names(_ kind: FileKind) -> [String] {
        library.entries(kind).map { e in e.section.map { "\($0)/\(e.name)" } ?? e.name }
    }
}

@Test func kindsByExtensionInAnyCase() {
    #expect(FileKind(url: URL(fileURLWithPath: "/a/AnkhMorph.RBS")) == .song)
    #expect(FileKind(url: URL(fileURLWithPath: "/a/x.rbs")) == .song)
    #expect(FileKind(url: URL(fileURLWithPath: "/a/TOOL.RBM")) == .mod)
    #expect(FileKind(url: URL(fileURLWithPath: "/a/x.Rbm")) == .mod)
    #expect(FileKind(url: URL(fileURLWithPath: "/a/x.wav")) == nil)
    #expect(FileKind(url: URL(fileURLWithPath: "/a/rbs")) == nil)
}

@Test func prepareMakesBothFolders() throws {
    let f = try Fixture()
    for kind in FileKind.allCases {
        var dir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: f.library.folder(kind).path, isDirectory: &dir))
        #expect(dir.boolValue)
    }
    // again: no error when they exist
    try f.library.prepare()
}

@Test func entriesListTheTopThenEverySubfolder() throws {
    let f = try Fixture()
    let songs = f.library.folder(.song)
    try f.write("b.rbs", "1", in: songs)
    try f.write("A10.RBS", "1", in: songs)
    try f.write("A9.rbs", "1", in: songs)
    try f.write("notes.txt", "1", in: songs)
    try f.write(".hidden.rbs", "1", in: songs)
    try f.write("wrong.rbm", "1", in: songs)
    try f.write("peff/x.rbs", "1", in: songs)
    try f.write("peff/deeper/y.rbs", "1", in: songs)
    try f.write("Inbox/z.rbs", "1", in: songs)
    #expect(f.names(.song) == ["A9", "A10", "b", "peff/x", "peff › deeper/y"])
    #expect(f.names(.mod).isEmpty)
}

@Test func anEmptyLibraryHasNoEntries() throws {
    let f = try Fixture()
    #expect(f.library.entries(.song).isEmpty)
    #expect(f.library.entries(.mod).isEmpty)
}

@Test func importCopiesByKind() throws {
    let f = try Fixture()
    let song = try f.library.importFile(at: f.write("Track.RBS", "song"))
    #expect(song == f.library.folder(.song).appendingPathComponent("Track.RBS"))
    let mod = try f.library.importFile(at: f.write("Kit.rbm", "mod"))
    #expect(mod.deletingLastPathComponent().lastPathComponent == "Mods")
    #expect(try String(contentsOf: song, encoding: .utf8) == "song")
    #expect(f.names(.song) == ["Track"])
    #expect(f.names(.mod) == ["Kit"])
}

@Test func theSameFileImportedTwiceIsListedOnce() throws {
    let f = try Fixture()
    let source = try f.write("Track.rbs", "same")
    let first = try f.library.importFile(at: source)
    let second = try f.library.importFile(at: source)
    #expect(first == second)
    #expect(f.names(.song) == ["Track"])
}

@Test func anotherFileOfTheSameNameGetsANumber() throws {
    let f = try Fixture()
    _ = try f.library.importFile(at: f.write("Track.rbs", "one"))
    let other = f.elsewhere.appendingPathComponent("other", isDirectory: true)
    let two = try f.library.importFile(at: f.write("Track.rbs", "two", in: other))
    #expect(two.lastPathComponent == "Track 2.rbs")
    let third = f.elsewhere.appendingPathComponent("third", isDirectory: true)
    let three = try f.library.importFile(at: f.write("Track.rbs", "three", in: third))
    #expect(three.lastPathComponent == "Track 3.rbs")
    // "two" again is found under its number
    #expect(try f.library.importFile(at: other.appendingPathComponent("Track.rbs")) == two)
    #expect(f.names(.song) == ["Track", "Track 2", "Track 3"])
}

@Test func aFileAlreadyInTheLibraryIsReturnedAsIs() throws {
    let f = try Fixture()
    let inside = try f.write("Track.rbs", "x", in: f.library.folder(.song))
    #expect(try f.library.importFile(at: inside) == inside)
    let sub = try f.write("peff/y.rbs", "y", in: f.library.folder(.song))
    #expect(try f.library.importFile(at: sub) == sub)
    #expect(f.names(.song) == ["Track", "peff/y"])
}

@Test func aFileSentToTheAppLeavesNothingInTheInbox() throws {
    let f = try Fixture()
    let inbox = f.library.root.appendingPathComponent("Inbox", isDirectory: true)
    let sent = try f.write("Sent.rbs", "sent", in: inbox)
    let copy = try f.library.importFile(at: sent)
    #expect(copy.lastPathComponent == "Sent.rbs")
    #expect(!FileManager.default.fileExists(atPath: sent.path))
    // sent again, the same bytes: the library's file is reused and the inbox emptied
    let again = try f.write("Sent.rbs", "sent", in: inbox)
    #expect(try f.library.importFile(at: again) == copy)
    #expect(!FileManager.default.fileExists(atPath: again.path))
    #expect(f.names(.song) == ["Sent"])
}

@Test func otherFilesAreRefused() throws {
    let f = try Fixture()
    #expect(throws: ImportError.unsupported("mix.wav")) {
        try f.library.importFile(at: f.write("mix.wav", "x"))
    }
}

@Test func searchMatchesEveryWordInTheNameOrSectionIgnoringCaseAndAccents() {
    let e = LibraryEntry(
        url: URL(fileURLWithPath: "/l/Songs/AcidPack/Alloy Cowboy Resurrection.rbs"),
        section: "CaveysRebirthStuff › AcidPack")
    #expect(e.matches(""))
    #expect(e.matches("   "))
    #expect(e.matches("cowboy"))
    #expect(e.matches("ALLOY res"))
    #expect(e.matches("acidpack cowboy"))
    #expect(!e.matches("cowboy trance"))
    #expect(!e.matches("rbs"))  // the extension is not part of the name
    let accented = LibraryEntry(url: URL(fileURLWithPath: "/l/Songs/Café Électrique.rbs"), section: nil)
    #expect(accented.matches("cafe electrique"))
}
