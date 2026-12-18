# ImageMagick policy for SciNote images (deploy note)

SciNote never calls ImageMagick: Active Storage uses libvips (`load_defaults` 7.2; this add-on refuses to boot otherwise), and the
previewers use Poppler, MuPDF, ffmpeg and LibreOffice. ImageMagick 7 is still installed because the `ruby:3.4-trixie` base image
ships it, with Debian's permissive default policy (only URL/HTTP/HTTPS coders and `@*` paths denied; MSL, MVG, TEXT, EPHEMERAL,
the PostScript/PDF family and the `gs` delegate allowed). CVE-2026-122006 (GHSA-f3w6-w445-fwh9, Active Storage < 8.1.4.1 /
< 8.0.5.2 with the `:mini_magick` processor) shows why that matters; we are on 8.1.4.1 with `:vips`, so not affected, and the
bundled mini_magick 4.13 could not apply Rails' shipped policy anyway. Defense in depth: deny everything.

Applied locally in `.trial/scinote-dev.def` (`%post`). For a production image (SciNote's `Dockerfile.production`, runner
stage, after the apt installs) add the same step:

```dockerfile
RUN cat > /etc/ImageMagick-7/policy.xml <<'POLICY'
<policymap>
  <policy domain="resource" name="memory" value="256MiB"/>
  <policy domain="resource" name="map" value="512MiB"/>
  <policy domain="resource" name="width" value="16KP"/>
  <policy domain="resource" name="height" value="16KP"/>
  <policy domain="resource" name="area" value="128MP"/>
  <policy domain="resource" name="disk" value="1GiB"/>
  <policy domain="resource" name="time" value="60"/>
  <policy domain="delegate" rights="none" pattern="*"/>
  <policy domain="coder" rights="none" pattern="*"/>
  <policy domain="module" rights="none" pattern="*"/>
  <policy domain="filter" rights="none" pattern="*"/>
  <policy domain="path" rights="none" pattern="@*"/>
</policymap>
POLICY
```

(heredoc `RUN` needs BuildKit / Dockerfile syntax 1.4+; otherwise `COPY` a file with this content to the same path.) A `module`
deny cannot be re-allowed by a later `coder` rule: if ImageMagick is ever needed, replace the wildcards with explicit raster allows
plus the deny list of `activestorage/lib/active_storage/image_magick/policy.xml` and MVG/SVG/MSVG/SVGZ.

Verify in the built image: `identify -list policy` lists only these rules; `convert rose: /tmp/x.png`, `convert msl:/dev/null
/tmp/x.png`, `convert some.svg /tmp/x.png` and `convert some.png /tmp/x.jpg` all fail with "not authorized"; the app boots and a
PNG/TIFF variant (libvips) still renders.
