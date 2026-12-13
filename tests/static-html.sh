#!/usr/bin/env bash
# Chrome gate for rendered, script-free HTML.
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0; skip=0
ok() { echo "  ok   - $1"; pass=$((pass+1)); }
bad() { echo "  FAIL - $1"; fail=$((fail+1)); }
skipd() { echo "  skip - $1"; skip=$((skip+1)); }

echo "== static HTML =="
if "$HERE/crv2pdf.sh" --pdf --static "$HERE/tests/fixtures/chart.crv" "$WORK/invalid.pdf" > "$WORK/invalid.log" 2>&1; then
  bad "--pdf --static is refused"
else
  rc=$?
  if [ "$rc" -eq 2 ] && grep -q -- '--static requires --html' "$WORK/invalid.log"; then
    ok "--pdf --static exits 2 with guidance"
  else
    bad "--pdf --static exits 2 with guidance"
  fi
fi
if "$HERE/crv2pdf.sh" --html --static=bogus "$HERE/tests/fixtures/chart.crv" "$WORK/bogus.html" > "$WORK/bogus.log" 2>&1; then
  bad "unknown static mode is refused"
else
  rc=$?
  if [ "$rc" -eq 2 ]; then ok "unknown static mode exits 2"; else bad "unknown static mode exits 2"; fi
fi

if ! { command -v "${CHROME_BIN:-google-chrome}" >/dev/null 2>&1 || command -v google-chrome-stable >/dev/null 2>&1 || command -v chromium >/dev/null 2>&1 || command -v chromium-browser >/dev/null 2>&1 || command -v chrome >/dev/null 2>&1; }; then
  skipd "no Chrome binary - static HTML rendering is UNMEASURED"
elif ! python3 -c 'import websocket' 2>/dev/null; then
  skipd "no websocket-client - static HTML rendering is UNMEASURED"
else
  mkdir "$WORK/source" "$WORK/output"
  cat > "$WORK/source/picture.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"><rect width="20" height="20" fill="red"/></svg>
SVG
  cat > "$WORK/source/static.crv" <<'CRV'
= Static HTML

![Local picture](../source/picture.svg)

```mermaid
graph LR; A-->B;
```

Inline $`E=mc^2` and display math:

$$`e^{i\pi}+1=0`

$$`a_{1}+a_{2}+a_{3}+a_{4}+a_{5}+a_{6}+a_{7}+a_{8}+a_{9}+a_{10}+a_{11}+a_{12}+a_{13}+a_{14}+a_{15}+a_{16}+a_{17}+a_{18}+a_{19}+a_{20}+a_{21}+a_{22}+a_{23}+a_{24}+a_{25}+a_{26}+a_{27}+a_{28}+a_{29}+a_{30}`

```chart
{"type":"bar","data":{"labels":["A"],"datasets":[{"data":[1]}]}}
```
CRV
  if "$HERE/crv2pdf.sh" "$WORK/source/static.crv" "$WORK/output/static.html" --html --static > "$WORK/render.log" 2>&1; then
    ok "static HTML render exits 0"
    if grep -qi '<script\b' "$WORK/output/static.html"; then bad "scripts removed"; else ok "scripts removed"; fi
    if grep -q '<!DOCTYPE html>' "$WORK/output/static.html"; then ok "doctype retained"; else bad "doctype retained"; fi
    if grep -q '<svg' "$WORK/output/static.html"; then ok "Mermaid SVG rendered"; else bad "Mermaid SVG rendered"; fi
    if grep -q 'katex' "$WORK/output/static.html"; then ok "math typeset"; else bad "math typeset"; fi
    if grep -qE '<img[^>]+src="data:image/png' "$WORK/output/static.html"; then ok "chart canvas converted to PNG"; else bad "chart canvas converted to PNG"; fi
    if grep -q 'src="../source/picture.svg"' "$WORK/output/static.html"; then ok "local image path stays relative"; else bad "local image path stays relative"; fi
    if compgen -G "$WORK/output/.*.crv2pdf-static.*.html" >/dev/null; then bad "temporary page removed"; else ok "temporary page removed"; fi
  else
    bad "static HTML render ($(tr '\n' ' ' < "$WORK/render.log" | cut -c1-240))"
  fi
  if "$HERE/crv2pdf.sh" "$WORK/source/static.crv" "$WORK/output/images.html" --html --static=images > "$WORK/images.log" 2>&1; then
    ok "image-mode static HTML render exits 0"
    if python3 - "$WORK/output/images.html" <<'PY'
from html.parser import HTMLParser
import base64
import struct
import sys

class Check(HTMLParser):
    def __init__(self):
        super().__init__()
        self.images = []
        self.scripts = 0
        self.svgs = 0
        self.mathml = 0

    def handle_starttag(self, tag, attrs):
        attr = dict(attrs)
        if tag == 'img': self.images.append(attr)
        if tag == 'script': self.scripts += 1
        if tag == 'svg': self.svgs += 1
        if 'katex-mathml' in attr.get('class', ''): self.mathml += 1

page = Check()
page.feed(open(sys.argv[1], encoding='utf-8').read())
images = page.images
shots = [img for img in images if 'carve-static-image' in img.get('class', '')]
assert not page.scripts and not page.svgs and not page.mathml
assert 'katex-mathml' not in open(sys.argv[1], encoding='utf-8').read()
assert len(images) >= 6 and len(shots) >= 4
assert any('katex ' in img.get('class', '') and img.get('alt') == 'E=mc^2'
           and 'vertical-align:' in img.get('style', '') for img in shots)
assert any('katex-display' in img.get('class', '') and r'e^{i\pi}' in img.get('alt', '') for img in shots)
assert any('mermaid' in img.get('class', '') for img in shots)
wide = next(img for img in shots if 'a_{30}' in img.get('alt', ''))
png = base64.b64decode(wide['src'].split(',', 1)[1])
assert struct.unpack('>I', png[16:20])[0] > 1588
assert any(img.get('src', '').startswith('data:image/png;base64,') and 'carve-static-image' not in img.get('class', '') for img in images)
assert any(img.get('src') == '../source/picture.svg' for img in images)
PY
    then ok "image mode replaces math and diagrams, retains chart and local image";
    else bad "image mode replaces math and diagrams, retains chart and local image"; fi
    if compgen -G "$WORK/output/.*.crv2pdf-static.*.html" >/dev/null; then bad "image-mode temporary page removed"; else ok "image-mode temporary page removed"; fi
  else
    bad "image-mode static HTML render ($(tr '\n' ' ' < "$WORK/images.log" | cut -c1-240))"
  fi
fi

echo "static HTML: passed $pass, failed $fail, skipped $skip"
[ "$fail" -eq 0 ]
