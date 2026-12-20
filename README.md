> **OpenRB-338-iPad-Swift: an unofficial port of OpenRB-338 to Swift, for iPad.**
> Based on [OpenRB-338](https://github.com/pingw33n/OpenRB-338) by
> [pingw33n](https://github.com/pingw33n). All credit for the original engine, the reverse
> engineering, the panel art and the reference corpus goes to pingw33n.
>
> - **How it differs:** this is a rewrite of the engine, player, panel and library in Swift
>   alone, with no Rust, and is checked byte for byte against OpenRB-338's reference renders.
>   [OpenRB-338-iPad-Rust](https://github.com/jtrod/OpenRB-338-iPad-Rust) instead runs
>   upstream's Rust engine inside a SwiftUI app.
> - **Install on an iPad:** see [Install on an iPad](#install-on-an-ipad) below.
> - **License:** GPL-3.0, as the original ([LICENSE](LICENSE)). Unofficial, not affiliated with
>   pingw33n or Reason Studios; ReBirth RB-338 is a trademark of Reason Studios.

## Install on an iPad

There is no App Store release. You build the app on a Mac and install it on your iPad with
Xcode, signed with your own Apple ID. This is free, but a free Apple ID's install runs for
7 days. After that, run it from Xcode again. Your songs stay on the iPad.

This version is pure Swift: you need only Xcode, no Rust.

### What you need

- A Mac with **Xcode 16 or later** (from the Mac App Store). Open it once so it installs its
  components.
- An iPad on **iPadOS 18 or later** and a USB cable.
- An Apple ID. A free one works. A paid Apple Developer account makes installs last a year.

### Steps

1. Get the code:

   ```sh
   git clone https://github.com/jtrod/OpenRB-338-iPad-Swift.git
   ```

2. Open `App/OpenRB338Swift.xcodeproj` in Xcode.
3. Select the **OpenRB338Swift** target and open **Signing & Capabilities**:
   - Under **Team**, add your Apple ID (Xcode › Settings › Accounts) and pick it. A free Apple
     ID shows up as "Personal Team".
   - Change **Bundle Identifier** from `com.example.OpenRB338Swift` to something unique, for
     example `com.yourname.OpenRB338Swift`.
4. Connect the iPad with the cable, unlock it and tap **Trust** on the iPad.
5. On the iPad, turn on **Settings › Privacy & Security › Developer Mode**. The iPad restarts.
   Confirm Developer Mode after the restart. The setting appears only after the iPad has been
   connected to Xcode once.
6. In Xcode's toolbar, choose your iPad as the run destination. For the best performance,
   choose **Product › Scheme › Edit Scheme… › Run › Build Configuration: Release**. Then press
   **Run** (⌘R).
7. The first launch may be refused as an "Untrusted Developer". On the iPad, open **Settings ›
   General › VPN & Device Management**, tap your Apple ID and choose **Trust**. Then open the
   app again.

### Adding songs and mods

- Tap **Library › Import…** in the app, or copy files into **Files › On My iPad › OpenRB-338
  Swift** (folders `Songs/` and `Mods/`). On a Mac, you can also use Finder's iPad › Files tab.
- Songs are ReBirth `.rbs` files (ReBirth 1.x songs open too). Mods are `.rbm` files,
  recrypted as for OpenRB-338. A large free collection of songs is at
  [pingw33n/rb-songs](https://github.com/pingw33n/rb-songs), and one of mods at
  [pingw33n/rb-mods](https://github.com/pingw33n/rb-mods).

### Updating and re-signing

- Run `git pull` and press Run again. Installing over the app keeps its library.
- With a free Apple ID, when the app stops opening after 7 days, connect the iPad and press
  Run again.

### Trouble?

- **"Failed to register bundle identifier":** the bundle id is taken. Choose another one.
- **The device is not listed:** unlock the iPad, check the cable and the Trust prompt, and
  check that Developer Mode is on.

Both apps can be installed side by side. The Swift one has a cyan icon, and the Rust one an
orange icon.

---

# OpenRB-338 in Swift

A port of [OpenRB-338](https://github.com/pingw33n/OpenRB-338) to Swift, for iPad, using only
Swift and Apple's tools. Licensed GPL-3.0, as the original (`LICENSE`).

The port is checked against OpenRB-338's reference corpus: renders of the original program,
which the Swift engine must reproduce byte for byte.

Status: song files, mod files, the engine with every device (the TB-303s, the TR-808, the TR-909, the delay, the distortion, the PCF and the compressor), the player with its audio output and a Mac command-line player, `rbplay`, ReBirth 1.x songs, and the iPad app "OpenRB-338 Swift": the panel, played by touch, with its library of songs and mods (`RBLibrary`) and saving songs. Install steps are in "Install on an iPad" above.

## Layout

| Path | What |
|---|---|
| `Package.swift` | The Swift package `OpenRB` (macOS 15, iOS 18) |
| `Sources/RBSong/` | RBS 4.2 song files: the model, the reader, the writer; ReBirth 1.x songs (MIDI files) |
| `Sources/RBEngine/` | The engine: the sequencer, the frame, the export, the TB-303, the TR-808 and the TR-909 and their drum voices, the delay, the distortion, the PCF, the compressor, the drum samples |
| `Sources/RBMod/` | Mod files (`.rbm`): the container, the key table, the 46 sample slots |
| `Sources/RBLibrary/` | The app's library: the `Songs` and `Mods` folders, the import, the search, the mod lookup by name, opening a song with its mod, the file write and the recovery slot |
| `Sources/RBPlayer/` | The player: the commands, the audio side, the snapshot and the tracks for the UI, the output (`AVAudioEngine`) |
| `Sources/rbplay/` | `rbplay`, the Mac command-line player |
| `Sources/RBPanel/` | The panel without a window: the layout, the model, the link to the player, the controller and its touch path, the draw list, the plates' speckle, the song session and the save |
| `App/` | The iPad app: the Xcode project, the SwiftUI and UIKit code, the panel's art (`App/README.md`) |
| `Sources/RBTestKit/` | The tests' shared helpers: the corpus, the built-in kit, the allocation counter |
| `Sources/RBMod/Resources/` | The standard mod (the built-in kit) and 2,047 bytes of `RB20FUL.DAT` |
| `Tests/*Tests/` | The tests of each target |
| `Corpus/` | The reference corpus: 184 songs and the reference renders (`Corpus/README.md`) |
| `Fixtures/` | Reference models exported once from the Rust clone: songs, the standard mod (`Fixtures/README.md`) |
| `Docs/` | The format documents `RBS42.txt`, `song_load.md`, `rbm.md` and `midi.md` (`Docs/README.md`) |

## `RBSong`

Reads a ReBirth RB-338 song file (RBS 4.2, the `CAT RB40` format of `Docs/RBS42.txt` with the
errata of `Docs/song_load.md` section 10) into a `Song`, and writes a `Song` back to bytes:

```swift
import RBSong

var song = try Song.parse([UInt8](data))   // throws SongError: chunk, offset, msg
song.glob.tempo = 133_000                  // BPM * 1000
let bytes = try song.write()
```

- The model holds the globals (`glob`), the copyright (`head`), the user information (`usri`),
  the mixer and the effects (`mixer`, `delay`, `pcf`, `dist`, `comp`), the two TB-303s, the
  TR-808 and the TR-909 with their 32 patterns each, and the nine automation tracks with their
  events. `Song.empty()` is a blank 4.2 song to fill.
- Bytes the model does not name are kept, so a song read and written without a change comes
  back byte for byte; unknown chunks directly under the catalog are kept at their position.
- The writer is canonical (items in the order HEAD, GLOB, USRI, DEVL, TRKL, minimal deltas); a
  file in another layout is read and normalized.
- A malformed or truncated file is a `SongError`, never a crash.
- ReBirth 1.x songs, Standard MIDI files with the song in a system-exclusive block
  (`RB1x.swift`): `isRb1x` tells them apart, `Song1x.parse` reads the tracks and the version,
  `Block1x.decode` the song block, and `write` gives the bytes back.
- Mods (`.rbm`) are read by `RBMod`.

The code is a close port of the Rust clone's `crates/rbs/src/lib.rs` (same function boundaries
and names, in Swift's camelCase); each file names the part it follows.

## `RBEngine` and `RBMod`

`RBEngine` renders songs as the original's DLL does, to the bit. It holds the engine core (the
process state, the sequencer with its tracks and merge, the frame with the mixer, and the
export), the TB-303 (`Tb303Device`, both sound models, and note mode), the TR-808
(`Tr808Device`) and the TR-909 (`Tr909Device`, with its flam), each with every instrument from
the drum samples and note mode, on the drum voices of `Drums.swift`, the delay
(`DelayDevice`), and the insert effects: the distortion (`DistDevice`), the PCF (`PcfDevice`)
and the compressor (`CompDevice`, on a channel or the master). The drum machines play when the
engine is given a sample set, such as the built-in kit of `RBMod`: the TR-808 on channel 2, the
TR-909 on channel 3; without one they are silent, the only placeholders left in a render:

```swift
import RBEngine
import RBMod

let engine = Engine(Tables(), Devices.implemented(samples: try Standard.builtinSamples()))
let samples = try exportSong(engine, song, idleBlocks)   // interleaved int16 stereo, 44.1 kHz
let wav = wavBytes(samples)                              // the WAV file the corpus hashes
```

`song` is the engine's model (`convert` of an `RBSong.Song`). It also holds the drum samples:
`Sample` (16-bit audio of the first channel, followed by 512 zero samples, read from AIFF as the
original's DLL reads it) and `SampleSet`, the 46 drum samples by resource ID (1000...1045). `Engine.setSamples` gives the
drum machines another set (a mod's), silencing their voices first.

A ReBirth 1.x song (`RBSong.Song1x`) is loaded by `load1x` (`convert1x` for the model), a port
of the Rust clone's `load/rb1x.rs`: its controller events become the nine automation tracks, and
the TR-909, which 1.x did not have, is switched off at the song's start as the original does.

The engine code is a close port of the Rust clone's `crates/orb-engine` (same function
boundaries, names and order of arithmetic); each file names the part it follows. Left out of
this port: the output routing and echo lines, the drum and ReWire taps, the panel's edit
messages, and the per-instrument drum outputs.

`RBMod` reads ReBirth mods (`.rbm`, `Docs/rbm.md`) and gives the engine their samples:

```swift
import RBMod

let mod = try Rbm.parse([UInt8](data))                 // throws RbmError
let table = try mod.keyTable(from: nil)                // a recrypted mod needs no other file
// or, for a mod that is not recrypted: try mod.keyTable(from: FileKeySource(url: rb20fulURL))
let loaded = try mod.loadSamples(table, builtin: try Standard.builtinSamples())
loaded.set.get(1000)                                   // the 808 bass drum, the mod's or built in
```

- The container is checked chunk by chunk (`Walk` can do it on slices of a file, without
  reading the samples); embedded files are found by name, ignoring ASCII case, first match.
- A recrypted mod (the Rust clone's `orb mod recrypt`) is descrambled with the 2,047 key bytes
  this package carries. Any other mod needs the user's `RB20FUL.DAT`, of which only the
  256-byte header and the mod's two 2,048-byte pages are read. Without it, a mod whose 46
  samples the embedded bytes still cover loads, as in the Rust app, and only a file they lack
  is refused; any other mod is refused with `keyNotCovered`, whose message names both fixes.
- A slot the mod has no file for keeps the built-in sample; a mod whose samples are noise
  (descrambled with the wrong key file) is refused.
- `Standard.builtinSamples()` is the original's built-in kit, from the standard mod this
  package carries.
- Writing mods (recrypting, packing) is left to the Rust clone's `orb` on the Mac.

## `RBLibrary`

`RBLibrary` is the app's library without its views, a port of the Rust app's `OrbLibrary` and of
`crates/orb-ui`'s mod lookup and openers:

```swift
import RBLibrary

let library = Library(root: documentsURL)
try library.prepare()                                     // makes Songs/ and Mods/
let copy = try library.importFile(at: pickedURL)          // copies in, or moves out of Inbox
let opened = try openSong(url: copy)                      // RBS 4.2 or 1.x; throws OpenMessage
let (kit, message) = library.kit(named: opened.modName, song: copy.lastPathComponent)
```

- `entries` lists a folder's files, its subfolders as sections; `matches` is the search.
- A song's mod is found by the name in its `INFO` chunk, ignoring ASCII case, the first file in
  byte order of the file names (`findInDir`); only the chunk headers and the `INFO` are read.
- A missing mod gives the built-in kit and a message; a mod that is not recrypted is read with
  `RB20FUL.DAT` beside the folders (`Library.keyFile`), or refused with a message naming both
  fixes. Every message (`OpenMessage`) names the file.
- Saving (`Save.swift`): `writeFile` writes through a `.tmp` file renamed over the target, so a
  failed write leaves the old file; `saveTarget(for:)` turns a typed name into `Songs/<name>.rbs`
  and says whether it exists; `RecoverySlot` is the recovery copy in `.Recovery/` and the file
  it belongs to.

## `RBPlayer` and `rbplay`

`RBPlayer` plays a song in real time. It follows the Rust clone's `crates/orb-player`:

```swift
import RBPlayer

let (player, audio) = Player.make(Tables(), samples)      // the UI side and the audio side
try player.load(song, samples: samples)                    // built here, swapped in by the audio side
let output = Output(audio)                                 // AVAudioEngine at 44.1 kHz
try output.start()
player.send(.play)                                         // every change is a Command
let s = player.snapshot()                                  // position, meters, what sounds
```

- The UI side sends commands through a fixed queue; the audio side applies them between engine
  calls, and publishes a snapshot (plain values) and, after a recording, a copy of the tracks.
- What the audio side lets go of (a song, a mod's samples, a preview) goes back through a
  garbage queue and is released on the UI side (`collectGarbage`), so the audio callback never
  frees memory, takes a lock, or allocates: the release engine render and every command path
  are checked with an allocation counter (`NoAllocTests`, `EngineNoAllocTests`).
- The output gives the export's samples exactly, at any render size (checked offline, in
  `AVAudioEngine`'s manual rendering mode).

`rbplay` plays a song file in song mode through the Mac's output, on the built-in kit or a mod,
and prints the bar and beat. It stops at the song's end (with its loop off, ReBirth's end at
bar 999) or on Ctrl-C:

```sh
swift run -c release rbplay Corpus/songs/diag/songs/full_mix.rbs
swift run -c release rbplay SONG.rbs --mod MOD.rbm                       # a recrypted mod
swift run -c release rbplay SONG.rbs --mod MOD.rbm --key RB20FUL.DAT     # any other mod
```

## `RBPanel` and the iPad app

`RBPanel` is the Rust clone's panel (`crates/orb-ui`) without its drawing toolkit: the layout
table, the panel's model and what each control does, the link that turns the model's events into
the player's commands and the snapshot back into lights and meters, the controller (one touch
path for every finger, the held buttons, the fine adjustment), and the draw list, the parts to
draw for a frame, bottom to top, each with its key, rectangle and rotation. It also draws the
plates' speckle as resvg does (`Speckle.swift`), as Apple's SVG renderer cannot.

The app (`App/`) shows the panel whole in a
landscape window, on a desk like the Rust app's, and draws the draw list with Core Animation
layers: one picture for the parts under the controls, one for the art over them, and a layer per
other item, changed only when its item changes. Every finger goes to the controller. The audio
host keeps the output on in the foreground, and through interruptions and route changes. A
three-finger tap on the logo shows the late audio calls and the frame rate. The app starts, as
OpenRB-338 does, on a new song with its template's four sample patterns in A1 (`Template.swift`,
`Link.load_new`), on the built-in kit.

The Library button in the left margin opens the songs and mods of the app's `Songs/` and
`Mods/` folders (subfolders at any depth are sections), which the Files app and Finder show; Import… and files sent to the app copy
into them. A song opens with the mod it names, and the 808's mod window shows the open mod
(`App/README.md` says where files go and how to recrypt mods).

Saving is `SongSession` (`Session.swift`, after the saving parts of `orb-ui`'s `menu.rs` and
`orb-ios`): the open song's document (`Document.swift`, after `document.rs`), whether it has
unsaved changes (every panel edit, a recorded take, a mod change), and Save, Save As and the
recovery copy. A save
composes the RBS 4.2 file from the song as read, the panel and the player's tracks (`compose`),
as OpenRB-338 does: every corpus song saved unedited reads back the same and renders to the
manifest's hash (`SaveCorpusTests`). A 1.x song is saved as 2.x. In the app, the Song menu under
Library has New, Save and Save As…; opening another song over unsaved changes asks Save / Don't
Save / Cancel; and a changed song is copied when the app goes to the background, and restored
at the next launch if iPadOS ended it (`App/README.md`, "Saving songs").

The art is OpenRB-338's SVG set, copied once (`App/README.md` says from where and the two
changes made for Apple's renderer). To build and install (set your own team and bundle id under Signing & Capabilities first; the
project ships with an empty team and `com.example.OpenRB338Swift`):

```sh
xcodebuild -project App/OpenRB338Swift.xcodeproj -scheme OpenRB338Swift \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' build
xcodebuild -project App/OpenRB338Swift.xcodeproj -scheme OpenRB338Swift -configuration Release \
  -destination 'platform=iOS,name=<the iPad>' -derivedDataPath /tmp/openrb-app build
xcrun devicectl device install app --device <the iPad> \
  /tmp/openrb-app/Build/Products/Release-iphoneos/OpenRB338Swift.app
```

On an iPad Air 13-inch (M4) the panel shows 1.5 s after launch and runs at 60 fps, the app uses
13.6 % of one core while playing, and no audio call was late in five minutes
(`App/README.md`).

## Tests

```sh
swift test
```

The tests need nothing outside this repository: they read the songs in `Corpus/songs/`, the
models in `Fixtures/`, and the package's resources, found from the test files' own paths. They
check that every corpus song reads to its fixture model and writes back byte for byte, that the
standard mod's files and 46 samples equal its fixture, and the formats' edge cases (song order,
deltas, unknown chunks, truncations, malformed models; mods built in the tests, a stand-in key
file, wrong keys).

The engine is checked on the corpus: a render passes when the sha256 of its WAV file, header
included, equals the manifest's (`Corpus/refs/manifest.json`). The golden test
(`CorpusGoldenTests`) renders every reference that uses the built-in kit: the 157 diagnostic
songs, the 11 exports of the original app at their own idle counts, and the 8 shipped songs
(41 minutes of audio, in release builds only). A mismatch reports its first differing frame
from the song's FLAC reference, decoded with `AVAudioFile`. The TB-303 songs also pass with the
delay switched off (against `Fixtures/tb303_nodelay.json`), and the export in steps equals the
whole export on the shipped song Calm (in release builds; in debug on the silent song). Control
tests silence the TB-303s, leave out the TR-808 or the TR-909, or bypass the delay, the
distortion, the PCF or the compressor, and check that the songs that use them then differ. Song bytes above their range (knobs above 127, pattern numbers
past 31) render without a trap, as the original's clamps and faults give them.

The player is checked on the same corpus (`RBPlayerTests`): every reference song, played
through the player at eight render sizes after the export's idle count, gives the export's
samples (`ExportEqualTests`), and so does the output in `AVAudioEngine`'s offline mode
(`OutputTests`). The Rust clone's player tests are ported under their names: the live commands,
the garbage queue, the mod change, the preview, the refused load, and the panel's message
sessions against the original's hashes (`LiveMessagesTests`). In release builds, the audio
callback is checked to allocate and free nothing through a session of every command
(`NoAllocTests`), and so is the engine alone (`EngineNoAllocTests`).

The whole suite (613 tests: 68 s in release and 504 s in debug, its
build included) takes about 16 minutes in debug, because the drum voices', the
effects' and the speckle's loops are slow unoptimised, and the shipped songs and the allocation
checks are skipped there; in release it takes about 5 minutes, build included, the shipped
songs included, and is the full check (both timed on 2026-12-12 on a busy Mac; the panel's
tests are about 80 s of the release run). Both runs pass:

```sh
swift test -c release
```

The player's threads are checked with the thread sanitizer (the allocation counter is off
under it). It takes about 20 minutes, most of it the corpus songs of `ExportEqualTests`; add
`--skip ExportEqual` for about a minute:

```sh
swift test --sanitize=thread --filter "RBPlayerTests|QueueTests"
```

The engine must give the original's bits, so its code must not fuse a multiply and an add. Swift does not fuse them; to check a release build, on the Mac and
for iOS (`RBPlayer.o` the same way):

```sh
swift build -c release
otool -tv .build/release/RBEngine.o | grep -cE '\s(fn?m(add|sub)|fml[as])\s'    # must print 0
xcodebuild -scheme OpenRB-Package -configuration Release -destination generic/platform=iOS \
  -derivedDataPath /tmp/openrb-ios build
otool -tv /tmp/openrb-ios/Build/Products/Release-iphoneos/RBEngine.o \
  | grep -cE '\s(fn?m(add|sub)|fml[as])\s'                                         # must print 0
```

ReBirth 1.x songs are checked against the Rust clone: three synthetic songs, made by the port of
its generator (`RBTestKit/RB1xSongs.swift`), render to the WAV hashes of its `orb render`
(`Fixtures/rb1x/`, `RB1xRenderTests`).

Three tests are opt-in, for your own songs and mods (they are not in the repository):

```sh
OPENRB_MOD_DIR=~/Documents/Rebirth/mods swift test -c release --filter OwnerModsTests
```

Every `.rbm` in the folder must load its 46 slots, or be refused for want of a key file.
`OPENRB_RB20FUL=/path/to/RB20FUL.DAT` gives the key file for mods that are not recrypted (then
every mod must load). `OPENRB_MOD_REF=/path/to/ref.json` compares each mod's outcome and slots
with the Rust clone's, exported with `export_fixture --dir` (`Fixtures/README.md`). With
`PBE2.rbm`, `Orbit2.rbm`, `Metallicon.rbm` and `MSM2.rbm` in the folder, the three mod sessions
of `LiveMessagesTests` run too (`--filter LiveMessages`).

```sh
OPENRB_SONG_DIR=~/Documents/Rebirth/songs OPENRB_MOD_DIR=~/Documents/Rebirth/mods \
  swift test -c release --filter OwnerSongsTests
```

Every song in the folder (RBS and 1.x) listed in `Corpus/refs/thirdparty_songs.json` must write
back unchanged, find a mod by the name it gives, and render with the original's mod file to
the original's sha256;
a song the list does not have is reported. On 2026-12-12, on the `rb-songs` download (1,268
distinct songs; the list was made from a larger collection), the 755 listed RBS songs and 305
listed 1.x songs all passed, in 27 minutes; 208 songs are not in the list.

The corpus, the resources and the fixtures come from the Rust clone of OpenRB-338 at commit
`1730dd7`: the corpus is copied from its `tests/`, the song fixtures were exported once with
its `tools/rbs.py json`, the mod fixture with a small program over its `crates/rbm`. Their
READMEs say how; nothing is regenerated by the build or the tests.
