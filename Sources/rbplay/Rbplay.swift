// rbplay, the Mac command-line player. It plays a song
// file in song mode from its start through the Mac's output, on the built-in kit or on a mod
// the user names, prints the position every 100 ms, and stops at the song's end or on Ctrl-C.
//
//     swift run -c release rbplay SONG.rbs [--mod FILE.rbm] [--key RB20FUL.DAT]
//
// The reading and the arguments are functions of their own, for the tests (RbplayTests.swift).

#if os(macOS)
import Foundation
import RBEngine
import RBMod
import RBPlayer
import RBSong

/// What the command line asks for.
struct Options: Equatable {
    var song: String
    var mod: String?
    var key: String?
}

/// Why rbplay cannot play: printed, then exit status 1.
struct RbplayError: Error, CustomStringConvertible, Equatable {
    let description: String
}

let usage = "usage: rbplay SONG.rbs [--mod FILE.rbm] [--key RB20FUL.DAT]"

/// The options of `args` (the arguments after the program name).
func parseArguments(_ args: [String]) throws(RbplayError) -> Options {
    var song: String?
    var mod: String?
    var key: String?
    var i = 0
    while i < args.count {
        let a = args[i]
        switch a {
        case "--mod", "--key":
            guard i + 1 < args.count else {
                throw RbplayError(description: "\(a) needs a file\n\(usage)")
            }
            if a == "--mod" {
                mod = args[i + 1]
            } else {
                key = args[i + 1]
            }
            i += 2
        case "-h", "--help":
            throw RbplayError(description: usage)
        default:
            if a.hasPrefix("-") || song != nil {
                throw RbplayError(description: "unexpected argument \(a)\n\(usage)")
            }
            song = a
            i += 1
        }
    }
    guard let song else {
        throw RbplayError(description: usage)
    }
    if key != nil && mod == nil {
        throw RbplayError(description: "--key is for a mod: give --mod too\n\(usage)")
    }
    return Options(song: song, mod: mod, key: key)
}

/// The bytes of the file at `path`.
func readFile(_ path: String) throws(RbplayError) -> [UInt8] {
    do {
        return [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
    } catch {
        throw RbplayError(description: "\(path): \(error.localizedDescription)")
    }
}

/// The song file at `path`, read (RBSong) and converted for the engine; the mod it names.
func openSong(_ path: String) throws(RbplayError) -> (song: RBEngine.Song, modName: String) {
    let bytes = try readFile(path)
    do {
        let file = try RBSong.Song.parse(bytes)
        return (try convert(file), file.glob.modName)
    } catch {
        throw RbplayError(description: "\(path): \(error)")
    }
}

/// The samples of the mod file at `path`, read with the key file at `key` when it is not
/// recrypted (the slots the mod does not have keep the built-in kit's).
func openMod(_ path: String, key: String?) throws(RbplayError) -> SampleSet {
    let bytes = try readFile(path)
    do {
        let rbm = try Rbm.parse(bytes)
        let table = try rbm.keyTable(from: key.map { FileKeySource(url: URL(fileURLWithPath: $0)) })
        return try rbm.loadSamples(table, builtin: try Standard.builtinSamples()).set
    } catch {
        throw RbplayError(description: "\(path): \(error)")
    }
}

/// The position line: bar and beat, from 1 (768 ticks a bar, 192 a beat).
func positionLine(_ tick: Int32) -> String {
    let t = max(tick, 0)
    return "bar \(t / 768 + 1) beat \(t % 768 / 192 + 1)"
}

/// Whether the play loop ends, from the snapshot's `playing`: the song played, then stopped by
/// itself (its end with the loop off, at bar 999). `started` records that it played.
func stoppedByItself(_ playing: Bool, _ started: inout Bool) -> Bool {
    if playing {
        started = true
        return false
    }
    return started
}

/// Opens the files, plays the song to its end or to Ctrl-C, and returns the exit status.
func run(_ args: [String]) -> Int32 {
    let options: Options
    let opened: (song: RBEngine.Song, modName: String)
    let samples: SampleSet
    do {
        options = try parseArguments(args)
        opened = try openSong(options.song)
        if let mod = options.mod {
            samples = try openMod(mod, key: options.key)
        } else {
            do {
                samples = try Standard.builtinSamples()
            } catch {
                throw RbplayError(description: "the built-in kit: \(error)")
            }
            if !opened.modName.isEmpty && opened.modName != standardName {
                print("the song names the mod \(opened.modName); playing on the built-in kit (--mod FILE.rbm)")
            }
        }
    } catch {
        FileHandle.standardError.write(Data("rbplay: \(error)\n".utf8))
        return 1
    }
    let (player, audio) = Player.make(Tables(), samples)
    do {
        try player.load(opened.song, samples: samples)
    } catch {
        FileHandle.standardError.write(Data("rbplay: \(options.song): \(error)\n".utf8))
        return 1
    }
    // in song mode from its start
    player.send(.songMode(true))
    player.send(.locate(0))
    player.send(.play)
    let output = Output(audio)
    do {
        try output.start()
    } catch {
        FileHandle.standardError.write(Data("rbplay: the audio output: \(error)\n".utf8))
        return 1
    }
    // Ctrl-C stops the song
    signal(SIGINT, SIG_IGN)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    var stopped = false
    interrupt.setEventHandler { stopped = true }
    interrupt.resume()
    var started = false
    while !stopped {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        player.collectGarbage()
        let s = player.snapshot()
        if stoppedByItself(s.playing, &started) {
            break
        }
        print("\r\(positionLine(s.tick))   ", terminator: "")
        fflush(stdout)
    }
    print("")
    output.stop()
    interrupt.cancel()
    return 0
}
#endif
