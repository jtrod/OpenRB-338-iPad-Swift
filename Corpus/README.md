# Reference corpus

Copied whole from OpenRB-338's Rust clone (the "Rust repo"), `tests/songs` and `tests/refs`, at
commit `1730dd793bdf92332ce22e2c2b7d412f257377fb` with
`git archive 1730dd7 tests/songs tests/refs`. Nothing here is edited; an update is a deliberate
re-copy in its own change.

## `songs/`: 184 RBS 4.2 song files

| Folder | Songs | What |
|---|---|---|
| `shipped/` | 18 | The songs that ship with ReBirth RB-338 2.0 |
| `diag/songs/` | 157 | Diagnostic songs, each isolating one engine feature; `diag/specs/` holds the JSON each was built from |
| `edit_init/` | 6 | Inputs and outputs of the Edit menu's Initialize commands, as ReBirth 2.01 saved them |
| `fx_chain/songs/` | 3 | The effect plugins' test songs; `fx_chain/specs/` holds their JSON |

The folders' `README.md` files describe the sets in detail. Their `.py` and `.sh` files are the
Rust repo's generators, kept for the record: nothing in this repository runs them.

## `refs/`: reference renders

- `manifest.json` (and its readable form `MANIFEST.md`): for each reference, the song's sha256,
  the render length and the sha256 of the exact WAV the engine must produce.
- `diag/` (157 FLAC files) and `app/` (11): the reference audio. A FLAC decodes to the exact WAV
  whose sha256 the manifest lists.
- `modapp/`: fitted parameters of the original app's exports of songs with mods (hash only).
- `thirdparty_songs.json`, `thirdparty_mods.json`: manifests of third-party files that are not
  committed.

The song-file tests (`Tests/RBSongTests`) read `songs/`; `refs/` is for the engine changes.
