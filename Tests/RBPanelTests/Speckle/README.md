# resvg's speckle filters, for `SpeckleTests`

One-time exports made with the Rust repo's tools, for
the output alpha of three of the panel art's speckle filters, as resvg computes it, which
`Sources/RBPanel/Speckle.swift` must give byte for byte.

| File | Filter (as in the art) | Region |
|---|---|---|
| `grLs_2x.alpha` | the light grain `grLs` (stitched) | its 64 x 64 pattern tile at 2x: 128 x 128 |
| `grDs_2x.alpha` | the dark grain `grDs` (stitched) | its 64 x 64 pattern tile at 2x: 128 x 128 |
| `blotD_2x.alpha` | the dark blots `blotD` | a 70 x 115 plate at 2x whose user space is moved by (-16, -50), as in `bg_pattern_1`: 140 x 230 |

Each `.alpha` file is one byte a pixel (the alpha, 0 to 255), rows from the top. Each was
rendered from the `.svg` beside it, which draws the filtered rectangle alone over an opaque
background (white over black for the light grain, black over white for the others), with the
Rust repo's `ui-art check` (resvg 0.49.0, whose `feTurbulence` is the same as the 0.45.1 the
Rust app draws with) at commit `4b3c400`, built outside that repo. The alpha was read back
from the 2x render: the light grain's red value, the others' 255 minus it.
