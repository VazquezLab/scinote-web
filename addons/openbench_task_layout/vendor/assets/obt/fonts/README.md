# MesloLGS NF (editor font)

The default font of the editors (collaborative Notes, every TinyMCE rich-text editor, the label template ZPL editor), applied by
`app/views/openbench_task_layout/_editor_font_styles.html.erb`. Licenses and notices: [`LICENSE`](LICENSE) (read its
**open questions**: to be settled before any public push of these files or any deployment beyond the owner's dev instance).

## What it is

"MesloLGS-NFPL" (the name used by https://github.com/kalaschnik/meslolgs-nf-template) = **Nerd Font + PowerLevel10k**: Roman
Perepelitsa's **"MesloLGS NF"**, i.e. Meslo LG S 1.210 (André Berg; from Apple Menlo, from Bitstream Vera) patched with Nerd
Fonts icons by romkatv/nerd-fonts (`font-patcher -q -s -c`: single-width icons, complete glyph set), made for powerlevel10k.
Family name in the files: `MesloLGS NF`; version `1.210`; 5989-6382 code points per face (Latin, Greek, Cyrillic, box drawing,
Powerline, Font Awesome 4, Material Design Icons, Devicons, Octicons, Weather Icons, Seti-UI, Font Logos, Pomicons, IEC).

## Source (pinned)

The four faces are byte-identical to the template's files at kalaschnik/meslolgs-nf-template@783514c4d3b38b7bbac91974c805b9f0e3a6a9b8
(git blob SHA-1 equal) and were downloaded from their canonical
location, https://github.com/romkatv/powerlevel10k-media at commit `28dd1bd968b0c9cd4add7a3b80b264acdc53bcc7` (2020-03-22,
"regenerate MesloLGS NF font", built with romkatv/nerd-fonts@8a04d68e). The license file is the template's
`MesloLGS-NF-License.txt` (at 783514c4) = powerlevel10k-media's `MesloLGS NF License.txt` (at
145eb9fbc2f42ee408dacd9b22d8e6e0e553f83d; not present in the 28dd1bd9 tree), blob e07201aa; reproduced in `LICENSE`.

| source file | git blob | sha256 | bytes |
|---|---|---|---|
| `MesloLGS NF Regular.ttf` | e9e4de5fb0c771853d123da3c872b188caab3340 | 9192e07bc2e8aa973931b86f2ac6946d727319b07f1fdf1a90756b0da9accdcb | 1292408 |
| `MesloLGS NF Bold.ttf` | 6142dd042c3d38e757f648f7a2864c73c158257f | ebdc86f4dbac57ec81e3b7b6f2e6fa182b4ac74e928f2035d398000404f42b71 | 1301900 |
| `MesloLGS NF Italic.ttf` | 90ca569664d9ad469fd82c9a2b2673c05400af77 | ffbb03ec5ae9be0bed5609c423f1846c59d94641c4f6a2ddf94e24f8c7958290 | 1251424 |
| `MesloLGS NF Bold Italic.ttf` | be059c0cb6815e8f63b99809040c1fc0b70ffdef | 7fed7e876c1a911ebdd83cb861d4d26fc81376da2018ac8d704a99897c35b83c | 1260156 |
| `MesloLGS NF License.txt` | e07201aa032710d1e371a30a929fcac4dcc6c680 | 0eb25f1a4e86320ceae5f650cb75e628117c3f575bc2e332bb13cd08c3be438e | 560 |

A newer build of the same family exists (powerlevel10k-media@145eb9fb, "update MesloLGS NF to v2.3.3", 2023: Nerd Fonts 2.3.3
icons incl. Codicons (CC BY 4.0), about twice the size). It is not used: this directory ships exactly what the template links.

## Modification: TTF -> WOFF2 only

The files here are the TTFs converted to WOFF2 (container format change, Brotli compression). Glyph outlines, hinting, metrics,
cmaps and names are unchanged; the WOFF2 encoder only sets `head.flags` bit 11 (font data transformed for WOFF2), recomputes
`head.checkSumAdjustment` and re-encodes `glyf`/`loca`. Converted with fontTools 4.69.1 + brotli 1.2.1 in an Apptainer image (not part of the app build):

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

    # per face (recalcTimestamp=False keeps head.modified; output is deterministic)
    from fontTools.ttLib import TTFont
    f = TTFont(src_ttf, recalcTimestamp=False); f.flavor = 'woff2'; f.save(out_woff2)

Each output was then compared with its source TTF: same table set and glyph order, every cmap subtable, every name record, hmtx,
per-glyph outlines (coordinates, contour ends, flags) and TrueType instructions, the head fields unitsPerEm, bounding box,
macStyle, fontRevision, created and modified, and every table other than head/glyf/loca byte-identical.

| file | sha256 | bytes | glyphs | code points |
|---|---|---|---|---|
| `MesloLGS-NF-Regular.woff2` | 1f06fa5a7622912a02f835a5a706f5d34ae48f349f6594aa6f96f6b73f49bf61 | 563260 | 6407 | 6382 |
| `MesloLGS-NF-Bold.woff2` | b63c938d0beb78bcf00e283d02dbebedcdbcd9580a5ad27f553a3b4bc4de67ed | 566760 | 6280 | 6255 |
| `MesloLGS-NF-Italic.woff2` | 7e7d792c1a6f1b25f4734c28db0d162350c2062c830f2408877e0e4964d0a3f5 | 539312 | 6140 | 6117 |
| `MesloLGS-NF-BoldItalic.woff2` | e4d7036d84817da8d7d8090b1960d21d0198fff92eeeb8a2211b8dae11c804cb | 542620 | 6013 | 5989 |

## Licensing in short

Stated license (powerlevel10k): Apache-2.0 (Meslo LG, André Berg). Lineage notices: Bitstream Vera, Arev. Embedded icon sets:
SIL OFL 1.1 (Font Awesome 4, Weather Icons, Material Design Icons, Pomicons: relicensed to OFL 1.1 by its author in 2022, glyphs
unchanged since 2014), MIT (Nerd Fonts patcher, Powerline, Powerline Extra, Devicons, Octicons, Font Awesome Extension, IEC Power
Symbols, Seti-UI), Unlicense (Font Logos). Three questions are open for the owner (Apple Menlo basis; OFL section 5 vs the stated
Apache-2.0; rights to the third-party logo artwork in Font Logos and similar glyphs); see `LICENSE`. OFL fonts may be bundled with software but not sold by themselves; no Reserved Font Name is used.

## Serving

`/obt/assets/MesloLGS-NF-*.woff2` (exact allow-list in `NotesController#asset`, signed-in users only, `font/woff2`, cached 1 h
private, URLs carry `?v=<sha256 prefix>`, computed once per app process: replacing a font file takes an app restart, as any
deploy does, to publish the new URLs). Same origin, so the CSP's `font-src 'self'` covers it. A face is downloaded only when
text renders in it (`font-display: swap`).
