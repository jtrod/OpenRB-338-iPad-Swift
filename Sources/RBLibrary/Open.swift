// Opening a song or a mod of the library. Follows
// crates/orb-ui/src/session.rs `open_bytes` (a song file: `MThd` starts a 1.x song, anything
// else is an RBS song) and the Rust app's `kit_for` (orb-ui menu.rs): a song opens with the mod
// it names, found in `Mods/` by its INFO name, or with the built-in kit and a message.
//
// The one difference from the Rust app: a mod that is not recrypted is read with the user's
// `RB20FUL.DAT` beside the library's folders (a design decision).
//
// Each failure is an `OpenMessage`: the file's name (not its path) and the reason, which the
// app shows as an alert.

import Foundation
import RBEngine
import RBMod
import RBSong

/// Why a file was not opened, or what the user should know about one that was: the file's
/// name and the reason.
public struct OpenMessage: Error, Equatable, Sendable, CustomStringConvertible {
    /// The file's name, with its extension.
    public let file: String
    public let reason: String

    public init(file: String, reason: String) {
        self.file = file
        self.reason = reason
    }

    public var description: String { "\(file): \(reason)" }
}

/// The drum kit a song plays with: the samples for the drum machines, and the mod's splash and
/// name for the 808's mod window.
public struct Kit: Sendable {
    public let samples: SampleSet
    /// The INFO name ("Standard ReBirth" for the built-in kit).
    public let name: String
    /// The mod's `splash.jpg`, decrypted; nil when it has none.
    public let splash: [UInt8]?
    /// The mod file; nil for the built-in kit.
    public let url: URL?
    /// The mod's INFO URLs, which a save writes with its name (`sub_4270F7`, Docs/rbm.md 14.1);
    /// empty for the built-in kit., menu.rs `use_kit`)
    public var ftp = ""
    public var web = ""

    public init(samples: SampleSet, name: String, splash: [UInt8]?, url: URL?, ftp: String = "", web: String = "") {
        self.samples = samples
        self.name = name
        self.splash = splash
        self.url = url
        self.ftp = ftp
        self.web = web
    }

    /// The built-in kit (the standard mod RBMod carries).
    public static func builtin() -> Kit {
        // the package's own resource: it is read in every test
        let samples = try! Standard.builtinSamples()
        return Kit(
            samples: samples, name: standardName, splash: Standard.builtinFile(splashName), url: nil)
    }
}

/// The name of the mod's splash picture (`Splash.jpg`, id 12999). (session.rs `SPLASH`)
public let splashName = "splash.jpg"

/// A song file as read: an RBS song, or a ReBirth 1.x song. (session.rs `Parsed`)
public enum SongFile: Sendable {
    case rbs(RBSong.Song)
    case rb1x(Song1x)
}

/// A song file read: the engine's song, the mod it names, and the file as read (which a save
/// writes again with the panel's state over it.
public struct OpenedSong: Sendable {
    public let song: RBEngine.Song
    /// "Standard ReBirth" for a 1.x song, which gets the built-in kit (Docs/song_load.md 12.1).
    public let modName: String
    public let isRb1x: Bool
    public let file: SongFile
}

/// `s` with its first letter in upper case, for a message's reason.
func sentence(_ s: String) -> String {
    s.prefix(1).uppercased() + s.dropFirst()
}

/// Reads and converts the bytes of a song; `label` is the file's name. (session.rs `open_bytes`)
public func openSong(data: [UInt8], label: String) throws(OpenMessage) -> OpenedSong {
    if isRb1x(data) {
        let parsed: Song1x
        do {
            parsed = try Song1x.parse(data)
        } catch {
            throw OpenMessage(file: label, reason: "Not a valid ReBirth 1.x song: \(error)")
        }
        do {
            let song = try convert1x(parsed)
            return OpenedSong(song: song, modName: song.modName, isRb1x: true, file: .rb1x(parsed))
        } catch {
            throw OpenMessage(file: label, reason: "Cannot load the song: \(error)")
        }
    }
    let source: RBSong.Song
    do {
        source = try RBSong.Song.parse(data)
    } catch {
        throw OpenMessage(file: label, reason: "Not a valid .rbs song: \(error)")
    }
    do {
        let song = try convert(source)
        return OpenedSong(song: song, modName: song.modName, isRb1x: false, file: .rbs(source))
    } catch {
        throw OpenMessage(file: label, reason: "Cannot load the song: \(error)")
    }
}

/// Reads and converts the song file at `url`.
public func openSong(url: URL) throws(OpenMessage) -> OpenedSong {
    let data: Data
    do {
        data = try Data(contentsOf: url)
    } catch {
        throw OpenMessage(file: url.lastPathComponent, reason: "Cannot read the file: \(error.localizedDescription)")
    }
    return try openSong(data: [UInt8](data), label: url.lastPathComponent)
}

/// Opens the mod at `url`: its key table is the embedded one for a recrypted mod,
/// else the pages of `keyFile` (the user's `RB20FUL.DAT`) when there is one, else the embedded
/// bytes again, which refuse any mod they do not cover with `keyNotCovered` (a message that
/// names both fixes). A slot the mod lacks keeps the built-in sample.
public func openMod(url: URL, keyFile: URL?) throws(OpenMessage) -> Kit {
    let name = url.lastPathComponent
    let data: Data
    do {
        data = try Data(contentsOf: url)
    } catch {
        throw OpenMessage(file: name, reason: "Cannot read the file: \(error.localizedDescription)")
    }
    let rbm: Rbm
    do {
        rbm = try Rbm.parse([UInt8](data))
    } catch {
        throw OpenMessage(file: name, reason: "Not a mod: \(error)")
    }
    do {
        let table = try rbm.keyTable(from: keyFile.map { FileKeySource(url: $0) })
        let loaded = try rbm.loadSamples(table, builtin: Kit.builtin().samples)
        let splash = rbm.find(splashName) != nil ? try? rbm.fileByName(splashName, table) : nil
        return Kit(
            samples: loaded.set,
            name: rbm.info?.name ?? url.deletingPathExtension().lastPathComponent,
            splash: splash, url: url, ftp: rbm.info?.ftp ?? "", web: rbm.info?.web ?? "")
    } catch {
        throw OpenMessage(file: name, reason: sentence(error.description))
    }
}

/// The kit of a song that names the mod `modName`: the built-in kit for
/// "Standard ReBirth"; else the first mod of `modsDir` whose INFO name matches (`findInDir`),
/// opened as `openMod` does; else the built-in kit with a message on the song `song` that
/// names the missing mod. A mod that is found but cannot be opened also gives the built-in kit,
/// with that mod's message.
public func kit(named modName: String, in modsDir: URL, keyFile: URL?, song: String) -> (Kit, OpenMessage?) {
    if modName == standardName {
        return (Kit.builtin(), nil)
    }
    let found: URL?
    do {
        found = try findInDir(modsDir, modName)
    } catch {
        return (Kit.builtin(), OpenMessage(file: song, reason: sentence(error.description)))
    }
    guard let found else {
        return (
            Kit.builtin(),
            OpenMessage(
                file: song,
                reason: "The mod \"\(modName)\" is not in the Mods folder; the built-in kit plays."))
    }
    do {
        return (try openMod(url: found, keyFile: keyFile), nil)
    } catch {
        return (
            Kit.builtin(),
            OpenMessage(
                file: song,
                reason: "The mod \"\(modName)\" (\(error.file)) cannot be opened; the built-in kit plays. \(error.reason)"))
    }
}

extension Library {
    /// The user's `RB20FUL.DAT` beside the folders, found by its name in any case;
    /// nil when there is none.
    public var keyFile: URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.lastPathComponent.lowercased() == "rb20ful.dat" }
    }

    /// `openMod` with the library's key file.
    public func openMod(url: URL) throws(OpenMessage) -> Kit {
        try RBLibrary.openMod(url: url, keyFile: keyFile)
    }

    /// `kit(named:in:keyFile:song:)` in the library's `Mods/`.
    public func kit(named modName: String, song: String) -> (Kit, OpenMessage?) {
        RBLibrary.kit(named: modName, in: folder(.mod), keyFile: keyFile, song: song)
    }
}
