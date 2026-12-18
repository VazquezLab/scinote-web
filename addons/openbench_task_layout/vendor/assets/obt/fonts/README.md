# MesloLGS Nerd Font Mono (editor font)

The font of the writing and reading surfaces (collaborative Notes, every TinyMCE editor, the label template ZPL editor, Handsontable
data cells and cell editor, rendered rich text, shareable-link text and tables, the Notes versions viewer, inventory item cells),
applied by `app/views/openbench_task_layout/_editor_font_styles.html.erb`. Licenses and notices: [`LICENSE`](LICENSE). Its
licensing issues (Apple Menlo basis, OFL / Apache-2.0 combination, logo glyphs) were **accepted by the repository owner on
2026-12-15**; the descriptions stay in `LICENSE`.

## What it is

Meslo LG S 1.21 (André Berg; from Apple Menlo, from Bitstream Vera; "LG" = the line-gap variants, "S" = the small line gap)
patched with the Nerd Fonts icon sets by the official Nerd Fonts release **v3.5.1**, variant **"Nerd Font Mono"**. Family name in the files:
`MesloLGS Nerd Font Mono`; version `Version 1.210;Nerd Fonts 3.5.1`; 13295-13555 code points per face (Latin, Greek, Cyrillic,
box drawing, Powerline, Font Awesome 6, Material Design Icons, Codicons, Devicons, Octicons, Weather Icons, Seti-UI, Font Logos,
Pomicons, IEC).

It replaces the 2020 powerlevel10k "MesloLGS NF" build (romkatv/powerlevel10k-media@28dd1bd9) the owner originally referenced.
The owner chose the newest official build (2026-12-15). Measured against the 2020 build: the compared text glyphs (U+0020-024F,
U+0370-03FF, U+2000-206F; 656-659 code points per face) have identical outlines and advances, and the line metrics give the same
line height (1.26 em), so text in those ranges lays out exactly as before. Compatibility change: Nerd Fonts v3 moved the Material
Design Icons from U+F500-FD46 to U+F0001 and up (2066 old code points are gone; text using them falls back).

### Why "Mono"

The release ships three variants of MesloLGS, measured with fontTools (Regular):

| variant | family | isFixedPitch | advances | icon glyphs drawn beyond their cell |
|---|---|---|---|---|
| Nerd Font **Mono** (shipped) | MesloLGS Nerd Font Mono | 1 | all one cell (1233/2048 em) | 47 of 10610 |
| Nerd Font | MesloLGS Nerd Font | 0 | all one cell | 9733 of 10610 (up to ~1.5 cells, to the right) |
| Nerd Font Propo | MesloLGS Nerd Font Propo | 0 | text one cell, icons 1536-2048 | proportional icons |

Mono is strictly monospaced like the powerlevel10k "MesloLGS NF" (isFixedPitch 1, every glyph advances one cell) and draws all but
47 of its 10610 icon glyphs inside their cell (measured coverage), so icons do not run over the next character in a document, a
table cell or the ZPL editor (the 47 overhang slightly). Its icons are smaller than powerlevel10k's (which overhang both sides, a
terminal trick). Propo makes icon runs proportional (meant for GUI chrome).

## Source (pinned)

https://github.com/ryanoasis/nerd-fonts/releases/tag/v3.5.1 (latest release per the GitHub releases API on 2026-12-15; published
2026-08-21; tag commit `b894ea7803af6aade63d60a4381e006098ec9c4d`), asset `Meslo.tar.xz`, sha256
`6b6624632dc6873dfb7681c3f818e7c01ab601ab707690b6440933bbe57e2b11` (equal to the asset digest GitHub reports), downloaded into an
empty directory; only the four files below plus `LICENSE.txt` and `README.md` were extracted.

| source file (in Meslo.tar.xz) | sha256 | bytes |
|---|---|---|
| `MesloLGSNerdFontMono-Regular.ttf` | d14fdc035e41392917b9d665f91af5570b717191b63875532b5bb1b5d5aafcf8 | 2944312 |
| `MesloLGSNerdFontMono-Bold.ttf` | 640778cf27cf13d44f29d8d7cfddfdbd2979d6fce30732295d9ee5d610b000c4 | 2961420 |
| `MesloLGSNerdFontMono-Italic.ttf` | 11d958b5b54017a9e896f8a159b37a24b8998b1937577160a56f2ec2fb2a3f8b | 2903580 |
| `MesloLGSNerdFontMono-BoldItalic.ttf` | f6f421d599ab25cac00f88eb9a7ed5ff56bc8f618dfe0642a59ca6d033798648 | 2919904 |
| `LICENSE.txt` (Meslo's Apache-2.0 notice; in `LICENSE`, section 2) | e3c320c90d84c53de4d61afa417d2c19949fa95e12d1c14a2a38a23306ad07b9 | 573 |
| `README.md` (icon set table, used for `LICENSE`) | 2990fb0e5f6e1453ec181d3a4bcd805bf744797dc743f9bdb589f37259f98207 | 4129 |

## Modification: TTF -> WOFF2 only

The files here are the TTFs converted to WOFF2 (container format change, Brotli compression). Glyph outlines, hinting, metrics,
cmaps and names are unchanged; the WOFF2 encoder only sets `head.flags` bit 11 (font data transformed for WOFF2), recomputes
`head.checkSumAdjustment` and re-encodes `glyf`/`loca`. Converted with fontTools 4.69.1 + brotli 1.2.1 (the current releases) in
an Apptainer image (not part of the app build):

    # fonttools.def
    Bootstrap: docker
    From: python@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7   # python:3.13-slim
    %files
        requirements.txt /opt/requirements.txt
    %post
        pip install --no-cache-dir --only-binary=:all: --require-hashes -r /opt/requirements.txt

    # requirements.txt
    fonttools==4.69.1 --hash=sha256:20e9dfac71694d9eeae48bb53c877bdf43b914794d69a769940728a1929cc835
    brotli==1.2.1 --hash=sha256:264fd5b200f6f6170cb551a4b9fcaabf8aa846ddaefe72db4d5f49f9d3743df9

    # per face (recalcTimestamp=False keeps head.modified; output is deterministic: two runs gave identical bytes)
    from fontTools.ttLib import TTFont
    f = TTFont(src_ttf, recalcTimestamp=False); f.flavor = 'woff2'; f.save(out_woff2)

Each output was then compared with its source TTF: same table set and glyph order, every cmap subtable, every name record, hmtx,
per-glyph outlines (coordinates, contour ends, flags) and TrueType instructions, the head fields unitsPerEm, bounding box,
macStyle, fontRevision, created and modified, and every table other than head/glyf/loca byte-identical.

| file | sha256 | bytes | glyphs | code points |
|---|---|---|---|---|
| `MesloLGSNerdFontMono-Regular.woff2` | 0fc6e091e8cf58717a6cd38c3d5f7df2e3cccbb6f4baa5f8b5d64d49d172ff70 | 1294944 | 13579 | 13554 |
| `MesloLGSNerdFontMono-Bold.woff2` | 6661a7e293b792e7cd1a88ac51119b32120b2db4b43808ea75879cecdaccaa77 | 1301200 | 13580 | 13555 |
| `MesloLGSNerdFontMono-Italic.woff2` | 9b16f5e82605921ccac448997ac4ec3a6b3a72c510b3c461ae9f9e13b319f781 | 1271744 | 13318 | 13295 |
| `MesloLGSNerdFontMono-BoldItalic.woff2` | 5d2378487438b61ef58886d9735ba9a7036f24cf500daab29931371df527ee8d | 1276380 | 13319 | 13295 |

## Licensing in short

Meslo LG: Apache-2.0 (André Berg; also Nerd Fonts' own metadata for Meslo, bin/scripts/lib/fonts.json at the tag: licenseId
"Apache-2.0", no RFN); lineage notices Bitstream Vera and Arev. Nerd Fonts' LICENSE states in general that its patched fonts are
SIL OFL 1.1 (patcher and scripts MIT, incl. the generated Braille patterns). Icon sets: CC BY 4.0 (Codicons; Font Awesome Free
icons, built by Nerd Fonts from the release SVGs), SIL OFL 1.1 (Weather Icons, Pomicons, the 12 Fira Code progress glyphs
U+EE00-U+EE0B), Apache-2.0 (Material Design Icons, except icons Pictogrammers leaves under their own licences: brand and logo
icons), MIT (Devicons, Octicons, Font Awesome Extension, Seti-UI, Powerline Extra, IEC Power Symbols, Hack extraglyphs), Powerline
Symbols' own permission notice (Nerd Fonts' audit: "Free License"), Unlicense (Font Logos 1.4.0: 134 glyphs, U+F300-U+F385; the
archive's README table still says 1.3.0, see `LICENSE`). Full texts and the accepted issues: `LICENSE`. OFL fonts may be bundled
with software but not sold by themselves; no Reserved Font Name is used. CC BY 4.0 attribution: the copyright lines and the license
in `LICENSE`, section 6, plus the note there on how Nerd Fonts built and placed the icons and that the font was converted to WOFF2.

## Serving

| notice file | sha256 | bytes |
|---|---|---|
| `LICENSE` | cc3d68e9937c9e7a809ec2971438c9b298c675be48b5674c0e450857c2f35981 | 56696 |

`/obt/assets/MesloLGSNerdFontMono-LICENSE.txt` serves `LICENSE` (also without sign-in); every font response links it
(`Link: <...>; rel="license"`) and the `@font-face` style names it in a comment, so the notices travel with the delivered fonts.

`/obt/assets/MesloLGSNerdFontMono-*.woff2` (exact allow-list in `NotesController#asset`, `font/woff2`, cached 1 h private, URLs
carry `?v=<sha256 prefix>`, computed once per app process: replacing a font file takes an app restart, as any deploy does, to
publish the new URLs). The four font files are served without sign-in (shareable-link visitors are anonymous); every other asset
still requires it. Same origin, so the CSP's `font-src 'self'` covers it. A face is downloaded only when text renders in it
(`font-display: swap`).
