#!/usr/bin/env bash
#
# Printed-content gate.
#
# Paper cannot scroll, so a wide table or an unbreakable word that runs past the
# page edge is simply gone. This gate prints such content and reads the text
# back with pdftotext. It also checks the list delimiter an author wrote, the
# PDF outline and the author metadata. Skips (and says so) without Chrome,
# websocket-client or poppler.
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0; skip=0
ok()   { echo "  ok   - $1"; pass=$((pass+1)); }
bad()  { echo "  FAIL - $1"; fail=$((fail+1)); }
skipd(){ echo "  skip - $1"; skip=$((skip+1)); }

have_chrome() {
  [ -n "${CHROME_BIN:-}" ] && command -v "$CHROME_BIN" >/dev/null 2>&1 && return 0
  command -v google-chrome >/dev/null 2>&1 || command -v chromium >/dev/null 2>&1 \
    || command -v chromium-browser >/dev/null 2>&1
}

echo "== print content =="
if ! have_chrome; then
  skipd "no Chrome binary - printed content is UNMEASURED"
elif ! python3 -c 'import websocket' 2>/dev/null; then
  skipd "no websocket-client - printed content is UNMEASURED"
elif ! command -v pdftotext >/dev/null 2>&1 || ! command -v pdfinfo >/dev/null 2>&1; then
  skipd "no pdftotext/pdfinfo (poppler-utils) - printed content is UNMEASURED"
else
  word="WORDSTART$(printf 'x%.0s' $(seq 1 300))WORDEND"
  {
    printf -- '---\ntitle: Content\nauthor: Ada Lövelace\n---\n\n# Content\n\n'
    printf '%s\n\n' "$word"
    printf 'Inline `CODESTART%sCODEEND` here.\n\n' "$(printf 'y%.0s' $(seq 1 150))"
    head="" ; row=""
    for i in $(seq 0 13); do head="$head|= Header$i "; row="$row| value-$i-abcdefgh "; done
    printf '%s|\n%s|\n\n' "$head" "$row"
    printf '## Lists\n\n1) first\n2) second\n\nx\n\na) alpha\nb) beta\n\ny\n\nA) upper\nB) next\n'
  } > "$WORK/content.crv"

  "$HERE/crv2pdf.sh" "$WORK/content.crv" "$WORK/content.pdf" > "$WORK/content.out" 2>&1
  if [ ! -s "$WORK/content.pdf" ]; then
    bad "the content fixture prints ($(tr '\n' ' ' < "$WORK/content.out"))"
  else
    pdftotext -layout "$WORK/content.pdf" "$WORK/content.txt"
    flat="$(tr -d ' \n\r\f' < "$WORK/content.txt")"
    case "$flat" in *"$word"*) ok "a 300-character word survives in full" ;;
      *) bad "a 300-character word survives in full (x's printed: $(tr -cd 'x' <<< "$flat" | wc -c))" ;; esac
    case "$flat" in *CODEEND*) ok "a long inline code span survives" ;; *) bad "a long inline code span survives" ;; esac
    # A narrow cell wraps mid-word, so read the table back in drawing order.
    raw="$(pdftotext -raw "$WORK/content.pdf" - | tr -d ' \n\r\f')"
    case "$raw" in *Header13*) ok "the last column of a 14-column table survives" ;; *) bad "the last column of a 14-column table survives" ;; esac
    case "$raw" in *value-13-abcdefgh*) ok "the last cell of a 14-column table survives" ;; *) bad "the last cell of a 14-column table survives" ;; esac
    if grep -qE '^\s*1\)\s+first' "$WORK/content.txt"; then ok "a 1) list prints its ) delimiter"
    else bad "a 1) list prints its ) delimiter ($(grep -m1 first "$WORK/content.txt"))"; fi
    if grep -qE '^\s*a\)\s+alpha' "$WORK/content.txt"; then ok "an a) list prints its ) delimiter"
    else bad "an a) list prints its ) delimiter ($(grep -m1 alpha "$WORK/content.txt"))"; fi
    if grep -qE '^\s*A\)\s+upper' "$WORK/content.txt"; then ok "an A) list prints upper-case letters and its ) delimiter"
    else bad "an A) list prints upper-case letters and its ) delimiter ($(grep -m1 upper "$WORK/content.txt"))"; fi
    if grep -aq '/Outlines' "$WORK/content.pdf"; then ok "the PDF carries a heading outline"
    else bad "the PDF carries a heading outline"; fi
    author="$(pdfinfo "$WORK/content.pdf" 2>/dev/null | sed -n 's/^Author: *//p')"
    if [ "$author" = "Ada Lövelace" ]; then ok "frontmatter author is the PDF author"
    else bad "frontmatter author is the PDF author (got '$author')"; fi
    for run in 1 2; do SOURCE_DATE_EPOCH=86400 "$HERE/crv2pdf.sh" "$WORK/content.crv" "$WORK/epoch$run.pdf" >/dev/null 2>&1; sleep 1; done
    if cmp -s "$WORK/epoch1.pdf" "$WORK/epoch2.pdf"; then ok "SOURCE_DATE_EPOCH makes two runs identical"
    else bad "SOURCE_DATE_EPOCH makes two runs identical"; fi
    dates="$(TZ=UTC pdfinfo "$WORK/epoch1.pdf" 2>/dev/null | grep -cE '^(CreationDate|ModDate): .* Jan  2 00:00:00 1970')"
    if [ "$dates" = 2 ]; then ok "SOURCE_DATE_EPOCH sets both PDF dates"
    else bad "SOURCE_DATE_EPOCH sets both PDF dates (matched $dates)"; fi
    title="$(pdfinfo "$WORK/content.pdf" 2>/dev/null | sed -n 's/^Title: *//p')"
    if [ "$title" = "Content" ]; then ok "the PDF title survives the metadata update"
    else bad "the PDF title survives the metadata update (got '$title')"; fi
  fi

  if python3 - "$HERE" <<'PY'
import sys
sys.path.insert(0, sys.argv[1] + '/lib')
import assets
assert assets.locate('@hpcc-js/wasm-graphviz', 'file')
assert assets.locate('wavedrom', 'wavedrom')
assert assets.locate('abcjs', 'file')
assert assets.locate('vega', 'vega')
PY
  then
    "$HERE/crv2pdf.sh" "$HERE/examples/extensions.crv" "$WORK/extensions.html" --html > "$WORK/extensions-html.out" 2>&1
    "$HERE/crv2pdf.sh" "$HERE/examples/extensions.crv" "$WORK/extensions.pdf" > "$WORK/extensions-pdf.out" 2>&1
    if python3 "$HERE/lib/probe_cdp.py" "$WORK/extensions.html" "$HERE/tests/extensions-layout.js" > "$WORK/extensions-layout.json" 2> "$WORK/extensions-layout.err"; then
      if python3 - "$WORK/extensions-layout.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert d['referencePadding'] == '24px', d
assert d['glossaryBorders'] == ['3px', '0px'], d
assert d['glossaryPadding'] == ['16px', '0px'], d
assert d['indexPadding'] == '0px' and d['indexColumnGap'] != 'normal', d
assert all(v == {'display': 'block', 'breakInside': 'avoid', 'marginBottom': '14px'} for v in d['diagrams'].values()), d
assert d['waveImage'] == ['img:true'], d
assert d['vegaFontSize'] == '10px', d
PY
      then ok "generated lists and diagram styles are scoped and sized"
      else bad "generated lists and diagram styles are scoped and sized"; fi
    else bad "diagram style probe failed ($(tr -d '\n' < "$WORK/extensions-layout.err" | cut -c1-200))"; fi
    pdftotext -layout "$WORK/extensions.pdf" "$WORK/extensions.txt"
    if grep -q 'The citation \[1\]' "$WORK/extensions.txt" && grep -qE '^[[:space:]]*1\.[[:space:]]+Carve 0.2 language documentation' "$WORK/extensions.txt"; then
      ok "bibliography number matches the citation in print"
    else bad "bibliography number matches the citation in print"; fi
    if pdftotext -f 1 -l 1 "$WORK/extensions.pdf" - | grep -q 'Short tune'; then
      ok "ABC music that fits stays on page one"
    else bad "ABC music that fits stays on page one"; fi
    cat > "$WORK/diagram-errors.crv" <<'EOF'
```dot
digraph {
```

```wavedrom
{signal:[{name:'clk',wave:'p...'}]}
```

```abc
X:1
T:Still drawn
K:C
C D E F|
```
EOF
    "$HERE/crv2pdf.sh" "$WORK/diagram-errors.crv" "$WORK/diagram-errors.pdf" > "$WORK/diagram-errors.out" 2>&1
    pdftotext -layout "$WORK/diagram-errors.pdf" "$WORK/diagram-errors.txt"
    if grep -q 'syntax error' "$WORK/diagram-errors.out"; then ok "bad Graphviz source reports a browser error"
    else bad "bad Graphviz source reports a browser error"; fi
    if grep -q 'clk' "$WORK/diagram-errors.txt" && ! grep -q 'signal:' "$WORK/diagram-errors.txt"; then ok "WaveDrom still renders after a bad diagram"
    else bad "WaveDrom still renders after a bad diagram"; fi
    if grep -q 'Still drawn' "$WORK/diagram-errors.txt" && ! grep -q 'K:C' "$WORK/diagram-errors.txt"; then ok "ABC still renders after a bad diagram"
    else bad "ABC still renders after a bad diagram"; fi
  else
    skipd "diagram error recovery needs Graphviz, WaveDrom, and ABC libraries"
  fi

  if python3 - "$HERE" <<'PY'
import sys
sys.path.insert(0, sys.argv[1] + '/lib')
import assets
assert assets.locate('vega', 'vega')
PY
  then
    cat > "$WORK/bad-vega.crv" <<'EOF'
```vega-lite
{"data":
```
EOF
    "$HERE/crv2pdf.sh" "$WORK/bad-vega.crv" "$WORK/bad-vega.pdf" > "$WORK/bad-vega.out" 2>&1
    if pdftotext "$WORK/bad-vega.pdf" - | grep -q '"data":'; then ok "invalid Vega-Lite JSON remains visible in PDF"
    else bad "invalid Vega-Lite JSON remains visible in PDF"; fi
    cat > "$WORK/unsafe-vega.crv" <<'EOF'
```vega-lite
{"data":{"url":"file:///etc/passwd"},"mark":"bar","encoding":{"x":{"field":"x","type":"quantitative"}}}
```
EOF
    "$HERE/crv2pdf.sh" "$WORK/unsafe-vega.crv" "$WORK/unsafe-vega.pdf" > "$WORK/unsafe-vega.out" 2>&1
    if grep -q 'external Vega data blocked' "$WORK/unsafe-vega.out" &&
        pdftotext "$WORK/unsafe-vega.pdf" - | grep -q 'file:///etc/passwd'; then
      ok "Vega-Lite blocks file data and leaves the spec visible"
    else bad "Vega-Lite blocks file data and leaves the spec visible"; fi
  else
    skipd "Vega-Lite JSON fallback needs Vega libraries"
  fi
fi

echo "print content: passed $pass, failed $fail, skipped $skip"
[ "$fail" -eq 0 ]
