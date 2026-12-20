// The library of songs and mods: `Songs/` and `Mods/` in
// the app's Documents folder. Follows the Rust repo's ios/Library/Sources/OrbLibrary/Library.swift
// (`FileKind`, `LibraryEntry`, `ImportError`, `Library`, `matches`), which was written in Swift
// for this repo to take; its save-songs parts (`SaveTarget`, `RecoverySlot`) are in
// Save.swift.

import Foundation

/// What a library file is, by its extension in any case (`.rbs`, `.RBS`, `.rbm`, `.RBM`).
public enum FileKind: String, CaseIterable, Sendable {
    case song
    case mod

    /// The kind of the file at `url`, or nil for any other file.
    public init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "rbs": self = .song
        case "rbm": self = .mod
        default: return nil
        }
    }

    /// The library's folder for this kind.
    public var folderName: String {
        switch self {
        case .song: "Songs"
        case .mod: "Mods"
        }
    }
}

/// A file of the library.
public struct LibraryEntry: Identifiable, Hashable, Sendable {
    public let url: URL
    /// The subfolder it is in (one level below the kind's folder), nil at the top.
    public let section: String?

    public var id: URL { url }
    /// The file name without its extension.
    public var name: String { url.deletingPathExtension().lastPathComponent }
}

public enum ImportError: Error, Equatable, CustomStringConvertible {
    /// Not a song or a mod by its extension.
    case unsupported(String)

    public var description: String {
        switch self {
        case .unsupported(let name):
            "\(name) is not a song (.rbs) or a mod (.rbm)."
        }
    }
}

/// The songs and mods the app knows: `Songs/` and `Mods/` under `root` (the app's Documents
/// folder, which the Files app and Finder show). The folders are read again each time: there
/// is no database (the Rust app's).
public struct Library: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public func folder(_ kind: FileKind) -> URL {
        root.appendingPathComponent(kind.folderName, isDirectory: true)
    }

    /// Makes the two folders if they are missing.
    public func prepare() throws {
        for kind in FileKind.allCases {
            try FileManager.default.createDirectory(
                at: folder(kind), withIntermediateDirectories: true)
        }
    }

    /// The files of `kind` in its folder and in its subfolders at any depth, the top first, then
    /// by subfolder, each subfolder a section named by its path ("A › B"); by name within each,
    /// as the Files app sorts. Hidden files, files of another kind and the system's `Inbox`
    /// folder are left out. The Rust app lists one level down; the author's collection nests
    /// deeper (a design decision.
    public func entries(_ kind: FileKind) -> [LibraryEntry] {
        let top = folder(kind)
        var found = files(of: kind, in: top).map { LibraryEntry(url: $0, section: nil) }
        let subfolders = children(of: top).filter { isDirectory($0) && $0.lastPathComponent != "Inbox" }
        for dir in subfolders.sorted(by: byName) {
            found += entries(of: kind, in: dir, section: dir.lastPathComponent)
        }
        return found
    }

    private func entries(of kind: FileKind, in dir: URL, section: String) -> [LibraryEntry] {
        var found = files(of: kind, in: dir).map { LibraryEntry(url: $0, section: section) }
        for sub in children(of: dir).filter(isDirectory).sorted(by: byName) {
            found += entries(of: kind, in: sub, section: "\(section) › \(sub.lastPathComponent)")
        }
        return found
    }

    /// Copies the song or mod at `source` into its folder and returns the copy.
    /// A file already in the library is returned as it is; a file of the same name and the same
    /// bytes is reused; another file of the same name gets the next free "Name 2", "Name 3"...
    /// A security-scoped `source` (the file picker's, a file opened in place) is accessed for
    /// the copy only. A file the system left in the `Inbox` folder (a file sent to the app) is
    /// moved rather than copied, so nothing stays behind there.
    public func importFile(at source: URL) throws -> URL {
        guard let kind = FileKind(url: source) else {
            throw ImportError.unsupported(source.lastPathComponent)
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let dir = folder(kind)
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        let fromInbox = source.resolvingSymlinksInPath().path
            .hasPrefix(inbox.resolvingSymlinksInPath().path + "/")
        if source.resolvingSymlinksInPath().path
            .hasPrefix(dir.resolvingSymlinksInPath().path + "/")
        {
            return source
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if fromInbox { return try place(source, in: dir, moving: true) }
        // a file of a file provider (iCloud Drive, another app's folder) is read through a
        // coordinated read, which makes the provider bring it down first if it is not local
        var coordinationError: NSError?
        var result: Result<URL, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(
            readingItemAt: source, options: .withoutChanges, error: &coordinationError
        ) { readable in
            result = Result { try place(readable, in: dir, moving: false) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// Puts `source` into `dir` under its name, or reuses a file there with the same bytes, or
    /// takes the next free numbered name; moves rather than copies when `moving`.
    private func place(_ source: URL, in dir: URL, moving: Bool) throws -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var n = 1
        while true {
            let name = n == 1 ? base : "\(base) \(n)"
            let target = dir.appendingPathComponent(name).appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: target.path) {
                if moving {
                    try FileManager.default.moveItem(at: source, to: target)
                } else {
                    try FileManager.default.copyItem(at: source, to: target)
                }
                return target
            }
            if FileManager.default.contentsEqual(atPath: target.path, andPath: source.path) {
                if moving { try? FileManager.default.removeItem(at: source) }
                return target
            }
            n += 1
        }
    }

    private func children(of dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
    }

    func files(of kind: FileKind, in dir: URL) -> [URL] {
        children(of: dir).filter { !isDirectory($0) && FileKind(url: $0) == kind }
            .sorted(by: byName)
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// By name without the extension ("Track" before "Track 2"), then by the whole name.
    private func byName(_ a: URL, _ b: URL) -> Bool {
        let (x, y) = (a.deletingPathExtension().lastPathComponent,
                      b.deletingPathExtension().lastPathComponent)
        switch x.localizedStandardCompare(y) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame:
            return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent)
                == .orderedAscending
        }
    }
}

extension LibraryEntry {
    /// Whether this entry matches what was typed in the library's search field: every word of
    /// `query` appears in the name or the section, ignoring case and accents. An empty query
    /// matches everything.
    public func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        if words.isEmpty { return true }
        let text = name + " " + (section ?? "")
        return words.allSatisfy {
            text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
