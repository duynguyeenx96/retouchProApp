# S8 — filling the place of a deleted object

`fetch_and_shrink_lama.py` downloads LaMa (big-lama) as Core ML from
`mlboydaisuke/LaMa-CoreML` (Apache-2.0, SHA-256 pinned, 215 MB) and stores its weights in
8 bits: `models/LaMa.mlpackage`, 53 MB. 800 × 800 in and out, 0.6 s a run on an M1 Pro.

Against the original, in the filled area of one photo (levels of 255):

| Weights | Size | Rectangle over a person | Outline of the person |
| --- | --- | --- | --- |
| linear with a zero point (used) | 53 MB | 5.5 | 2.4 |
| the same, without `conv_transpose` | 58 MB | 5.5 | |
| palette, uniform | 53 MB | 27 | |
| linear, symmetric | 53 MB | 69 | |

`models/` is not tracked: run the script once in a fresh clone, in an environment with
`coremltools==9.0`.
