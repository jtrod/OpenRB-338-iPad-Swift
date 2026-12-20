# App: the iPad app "OpenRB-338 Swift"

The iPad app of this port: the panel, played by touch, over
`RBPanel` and `RBPlayer`.

## The art fixtures

The panel's art is not made here. It is the generated SVG set of
[OpenRB-338](https://github.com/pingw33n/OpenRB-338), copied once:

- `OpenRB338Swift/Assets.xcassets/Panel/<name>.imageset/<name>.svg`: the 251 SVG files of
  `assets/ui` (250 parts, and `panel.svg`, the whole panel, kept as the reference render), each
  with "Preserve Vector Data" and a single scale;
- `../Sources/RBPanel/Resources/layout.tsv`: `assets/ui/layout.tsv`, the layout table;
- `OpenRB338Swift/Fonts/`: the Inter fonts of `crates/orb-ui-art/fonts`, with their license
  (SIL Open Font License, `LICENSE.txt`).

Nothing here is regenerated or edited by hand, with one exception made for Apple's SVG
renderer, which paints a filtered rectangle as a
plain one:
- every speckle rectangle (an `feTurbulence` filter's, or a fill of a grain pattern) carries
  `fill-opacity="0"`; the app draws the speckle itself, from `Sources/RBPanel/Resources/speckle.tsv`;
- the 18 speckled parts the panel draws are split at their speckle group into `<part>` (up to
  and with the group) and `<part>_over` (the same header and definitions, then the rest).

The app icon (`OpenRB338Swift/Assets.xcassets/AppIcon.appiconset/icon.png`) is the Rust app's
`ios/OpenRB338/Assets.xcassets/AppIcon.appiconset/icon.png` with its hues turned 180° (Core
Image's `CIHueAdjust`, made opaque), so the two apps on the iPad look apart: cyan where the
Rust app's is orange.

To take a newer art set, copy the files again from a named commit of OpenRB-338, apply
these two changes again (`SpeckleTests` checks them), and update this README.

## The project

`OpenRB338Swift.xcodeproj` is written by hand: one iPad-only target with the
synced folder `OpenRB338Swift/` (add a file there and it is built), `Info.plist` for the keys
the build settings cannot set, and the repo's package (`..`) for `RBPanel` and `RBPlayer`.

```
xcodebuild -project App/OpenRB338Swift.xcodeproj -scheme OpenRB338Swift \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' build
```

## On an iPad

An iPad Air 13-inch (M4), a release build:

| Measure | Result |
|---|---|
| Launch to the panel | the panel shows 1.5 s after the audio starts (the plates' speckle 0.15 s of it) |
| Frame rate while playing | 60 fps (the debug overlay) |
| Late calls after five minutes | 0 (the debug overlay) |
| CPU use while playing | 13.6 % of one core (13.3 to 13.8 % over 15 s), 76 MiB, 7 threads (Instruments' Activity Monitor from the Mac, all processes) |

The song played was a pattern lit by hand.

The debug overlay: a three-finger tap on the logo shows the late calls and the frame rate in
the desk margin, in every build.

## The library of songs and mods

The app keeps its files in its Documents folder, which the Files app shows as
"On My iPad › OpenRB-338 Swift" and Finder shows under the iPad's Files tab:

- `Songs/`: songs (`.rbs`, ReBirth 2.x and 1.x). Subfolders of `Songs/`, at any depth, are
  sections of the list.
- `Mods/`: mods (`.rbm`). A song opens with the mod its file names, looked up by the mod's
  own name in `Mods/`. A song whose mod is missing plays on the built-in kit, with a message.
- `RB20FUL.DAT`, if you have it, goes beside the two folders (any case). It is needed only for
  a mod that is not recrypted; the app reads only its header and the mod's two key pages.

A recrypted mod loads with no other file. Recrypt mods on the Mac with the Rust repo's tool:
`orb mod recrypt --rb20ful RB20FUL.DAT MyMod.rbm -o MyMod-recrypted.rbm`, or a folder of
mods to another folder (see that repo's README). Without
`RB20FUL.DAT`, a mod that is not recrypted is refused with a message that names both fixes.

There are two ways to pick a file:

- the Library button at the top of the left margin, with the Songs and Mods tabs and a search;
- Import… in the library (the system file picker), or a file sent to the app (AirDrop, Share,
  a tap in the Files app). The file is copied into its folder and opened; a file already
  there with the same name and bytes is reused, so a file sent twice is listed once.

### Checking on the simulator

```
S=<simulator id>; B=com.example.OpenRB338Swift
D=$(xcrun simctl get_app_container $S $B data)/Documents
cp song.rbs "$D/Songs/"; cp mod.rbm "$D/Mods/"      # fill the library from the Mac
xcrun simctl openurl $S "file:///path/to/song.rbs"   # send a file to the app
xcrun simctl openurl $S "shareddocuments://$D"       # the app's folder in the Files app
```

In debug builds, script actions run at a time after launch, `-at <seconds> <action>`:

| Action | Does |
|---|---|
| `library` | shows the library |
| `search:<text>` | types in the library's search |
| `import:<path>` | imports and opens a file, as Import… does |
| `open:<file name>` | opens a song or mod of the library |
| `dismiss` | closes the library or the message |
| `play`, `stop` | the transport (and the panel's other actions) |

For example:
`xcrun simctl launch --terminate-running-process $S $B -at 5 open:Calm.rbs -at 8 play`
(`--terminate-running-process`: a copy already running would not take the actions).
Screenshots of the library and of the 808's mod window are in `docs/` (`library-*.jpg`,
`mod-window-*.jpg`).

## Saving songs

The Song menu sits under the Library button. Its header is the song's name, with
"(not saved)" while it has unsaved changes, when a dot also shows on the menu's icon. It has:

- **New**: the song the app starts with, on the built-in kit;
- **Save**: writes the song to its file. A song with no file (a new one) asks for a name, as
  Save As… does;
- **Save As…**: asks for a name and writes the song to `Songs/<name>.rbs`. A name already in
  the library asks "Replace …?" first. An empty name writes nothing and asks again.

A hardware keyboard has ⌘N, ⌘S and ⌘⇧S. A failed write says why in the message, and the song
keeps its changes.

A song is always saved as a ReBirth 2.x file (RBS 4.2). A 1.x song saved with Save goes over its
1.x file with a 2.x one. Use Save As… to keep the 1.x file. A song in song mode saves its
patterns and tracks with the panel settings of pattern mode, so a knob turned in a song-mode song
is not saved, as in OpenRB-338.

**The question.** Opening another song (from the library, by Import…, or sent from another app)
or New, over a song with unsaved changes, asks first: **Save** (then opens the other),
**Don't Save** (drops the changes), or **Cancel** (keeps the song as it is). A song sent from
another app is already copied into the library when the question shows. Opening a mod changes
the kit and asks nothing; the song is then changed, as it now names that mod.

**The recovery copy.** When the app goes to the background with unsaved changes, it writes
the song to `.Recovery/` in its Documents folder (a few milliseconds). If iPadOS ends the
app, the next launch opens that copy as the changed song, with the message
"Restored unsaved changes to <name>.". Save writes it to its own file, and the copy is
removed.

The script actions of this section, with the library's:

| Action | Does |
|---|---|
| `edit` | turns the first 303's cutoff (a change to the song) |
| `step` | flips the 808's bass drum step 2 (a change to the pattern, saved in either mode) |
| `new`, `save` | New and Save |
| `saveas:<name>` | Save As…, then types the name and presses Save (an empty name too) |
| `answer:save`, `answer:dont`, `answer:cancel` | the question's answers (`answer:cancel` also closes the name prompt and the Replace question) |
| `answer:replace` | the Replace question's Replace |
| `background` | writes the recovery copy, as going to the background does |

For example, from `App/`, with `S`, `B` and `D` as above: a song changed, Save As, and the
recovery copy restored:

```
cp ../Corpus/songs/shipped/Calm.rbs "$D/Songs/"
xcrun simctl launch --terminate-running-process $S $B -at 5 open:Calm.rbs -at 7 step -at 9 "saveas:Calm Two" -at 12 step -at 14 background
sleep 16                         # the actions run
xcrun simctl terminate $S $B
xcrun simctl launch $S $B        # "Restored unsaved changes to Calm Two.rbs."
```

Screenshots of the menu are in `docs/` (`song-menu-saved.jpg`, `song-menu-changed.jpg`).
