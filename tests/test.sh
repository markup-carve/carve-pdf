#!/usr/bin/env bash
#
# carve-pdf test harness. Renders fixtures with every available backend and
# asserts structural invariants (robust to pre-1.0 carve output drift). Also
# exercises the wrap.py frontmatter handling (page geometry validation).
#
# Runs whatever backends are present; fails if none are usable. Exit 0 = pass.
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$HERE/lib"
FIX="$HERE/tests/fixtures"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
ok()   { echo "  ok   - $1"; pass=$((pass+1)); }
bad()  { echo "  FAIL - $1"; fail=$((fail+1)); }
has()  { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }
hasnt(){ if grep -qF -- "$3" "$2"; then bad "$1 (unexpected: $3)"; else ok "$1"; fi; }
has_any() {
  if grep -qF "$3" "$2" || grep -qF "$4" "$2"; then
    ok "$1"
  else
    bad "$1 (missing both: $3, $4)"
  fi
}

# --- which backends can run? ------------------------------------------------
# js first: in Carve 0.2 it is the complete backend, and the front-end rows below use the first one.
backends=()
if command -v node >/dev/null 2>&1 && node "$LIB/render.mjs" "$FIX/marks.crv" >/dev/null 2>&1; then
  backends+=(js)
fi
if command -v php >/dev/null 2>&1 && php "$LIB/render.php" "$FIX/marks.crv" >/dev/null 2>&1; then
  backends+=(php)
fi
if [ ${#backends[@]} -eq 0 ]; then
  echo "no usable renderer backend (need php+carve-php or node+carve-js)" >&2
  exit 1
fi
echo "backends: ${backends[*]}"
if [ -n "${CI:-}" ] && [ ${#backends[@]} -ne 2 ]; then
  echo "CI requires both PHP and JS renderer backends" >&2
  exit 1
fi
if python3 "$HERE/tests/extensions.py" "${backends[@]}"; then
  ok "PlantUML server and SVG sanitization"
else
  bad "PlantUML server and SVG sanitization"
fi

render() {  # render <backend> <fixture> <outfile>
  case "$1" in
    php) php "$LIB/render.php" "$2" > "$3" 2>/dev/null ;;
    js)  node "$LIB/render.mjs" "$2" > "$3" 2>/dev/null ;;
  esac
}

# The extension sample covers both client fence wrappers and document transforms.
# Compare engine fragments so inline library versions and theme CSS cannot mask
# a backend difference.
for be in "${backends[@]}"; do
  render "$be" "$HERE/examples/extensions.crv" "$WORK/extensions.$be.html"
  has "$be citation entry" "$WORK/extensions.$be.html" '<ol class="references">'
  has "$be glossary link" "$WORK/extensions.$be.html" 'href="#gloss-renderer"'
  has "$be index list" "$WORK/extensions.$be.html" '<ul class="index">'
  has "$be sanitized SVG" "$WORK/extensions.$be.html" 'data:image/svg+xml,'
  has "$be numbered heading" "$WORK/extensions.$be.html" 'class="section-number"'
  has "$be wiki URL" "$WORK/extensions.$be.html" 'https://en.wikipedia.org/wiki/Portable%20Document%20Format'
  for feature in graphviz wavedrom abc vega-lite; do
    has "$be $feature wrapper" "$WORK/extensions.$be.html" "class=\"$feature\""
  done
done
if [[ " ${backends[*]} " == *" php "* && " ${backends[*]} " == *" js "* ]]; then
  cmp -s "$WORK/extensions.php.html" "$WORK/extensions.js.html" && ok "extension HTML matches across backends" || bad "extension HTML matches across backends"
fi

cat > "$WORK/extension-options.crv" <<'EOF'
---yaml
headingNumbers: { minLevel: 2 }
wikiBase: https://example.org/wiki/
---
# Unnumbered title
## Numbered section

:wiki[Hello!|page]
EOF
for be in "${backends[@]}"; do
  render "$be" "$WORK/extension-options.crv" "$WORK/extension-options.$be.html"
  has "$be inline heading options" "$WORK/extension-options.$be.html" '<h2><span class="section-number">1</span> Numbered section</h2>'
  has "$be RFC3986 wiki page" "$WORK/extension-options.$be.html" 'https://example.org/wiki/Hello%21'
done
if [[ " ${backends[*]} " == *" php "* && " ${backends[*]} " == *" js "* ]]; then
  cmp -s "$WORK/extension-options.php.html" "$WORK/extension-options.js.html" && ok "opt-in HTML matches across backends" || bad "opt-in HTML matches across backends"
fi

printf -- '---yaml\nwikiBase: https://example.org/wiki?view=1\n---\n\n:wiki[Page]\n' > "$WORK/wiki-query.crv"
for be in "${backends[@]}"; do
  render "$be" "$WORK/wiki-query.crv" "$WORK/wiki-query.$be.html"
  hasnt "$be wikiBase with a query is ignored" "$WORK/wiki-query.$be.html" 'example.org/wiki?view=1'
done

cat > "$WORK/unsafe-svg.crv" <<'EOF'
```img
<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><image href="file:///etc/passwd"/><script>alert(1)</script><text x="1" y="10">safe</text></svg>
```
EOF
for be in "${backends[@]}"; do
  render "$be" "$WORK/unsafe-svg.crv" "$WORK/unsafe-svg.$be.html"
  has "$be SVG kept safe text" "$WORK/unsafe-svg.$be.html" 'data:image/svg+xml,'
  hasnt "$be SVG removed local URL" "$WORK/unsafe-svg.$be.html" 'file:///etc/passwd'
  hasnt "$be SVG removed script" "$WORK/unsafe-svg.$be.html" 'alert(1)'
done

for be in "${backends[@]}"; do
  echo "== backend: $be =="
  m="$WORK/marks.$be.html"; render "$be" "$FIX/marks.crv" "$m"

  has  "bold"            "$m" "<strong>bold</strong>"
  has  "italic"          "$m" "<em>italic</em>"
  has  "underline"       "$m" "<u>underline</u>"
  has  "highlight"       "$m" "<mark>highlight</mark>"
  has  "insert"          "$m" "<ins>insert</ins>"
  has  "delete"          "$m" "<del>delete</del>"
  has  "superscript"     "$m" "<sup>2</sup>"
  has  "subscript"       "$m" "<sub>2</sub>"
  # PHP currently preserves the attribute spelling while JS emits the semantic
  # element; both remain keyboard input and the bundled theme styles both.
  has_any "kbd"           "$m" "<kbd>Ctrl</kbd>" '<span kbd="">Ctrl</span>'
  has  "abbr"            "$m" '<abbr title="HyperText Markup Language">HTML</abbr>'
  has  "admonition tip"  "$m" 'class="admonition tip"'
  has  "list-table->table" "$m" "<table>"
  hasnt "no raw list-table div" "$m" 'class="list-table"'
  has  "definition list" "$m" "<dl>"
  has  "footnote ref"    "$m" "doc-noteref"

  d="$WORK/diagram.$be.html"; render "$be" "$FIX/diagram.crv" "$d"
  has  "mermaid block"   "$d" '<pre class="mermaid"'

  c="$WORK/chart.$be.html"; render "$be" "$FIX/chart.crv" "$c"
  has  "chart block"     "$c" '<div class="chart"'
done

# --- admonitions: the engine's own container output --------------------------
# carve-php's core renders the label slot and leaves an untitled admonition
# without a generated heading; a legacy extension registered over it did neither.
printf '::: tip "Pro Tip" [Build]\nTipBody.\n:::\n\n::: note\nUntitledBody.\n:::\n' > "$WORK/adm.crv"
for be in "${backends[@]}"; do
  echo "== admonitions: $be =="
  a="$WORK/adm.$be.html"; render "$be" "$WORK/adm.crv" "$a"
  has   "titled admonition keeps its title" "$a" '>Pro Tip</p>'
  has   "the label slot is rendered"        "$a" 'class="div-label">Build</p>'
  hasnt "no heading is invented for an untitled admonition" "$a" '>Note</p>'
  has   "admonition is an aside"            "$a" '<aside class="admonition note"'
done

# --- frontmatter forms -------------------------------------------------------
cat > "$WORK/locale-de.crv" <<'EOF'
---yaml
lang: DE-at
author: Ada
date: 2026-10-29
---

body
EOF
"$HERE/crv2pdf.sh" "$WORK/locale-de.crv" "$WORK/locale-de.html" --html >/dev/null 2>&1
has "German byline and ISO date" "$WORK/locale-de.html" 'Von Ada · 29.10.2026'
cat > "$WORK/locale-en.crv" <<'EOF'
---yaml
lang: en
author: Ada
date: October 29, 2026
---

body
EOF
"$HERE/crv2pdf.sh" "$WORK/locale-en.crv" "$WORK/locale-en.html" --html >/dev/null 2>&1
has "English byline and non-ISO date stay unchanged" "$WORK/locale-en.html" 'By Ada · October 29, 2026'
printf '{"lang":"es-MX"}\n' > "$WORK/locale.json"
if [ "$(python3 "$LIB/locale_labels.py" "$WORK/locale.json")" = 'Página {page} de {pages}' ]; then
  ok "Spanish footer default keeps its accent"
else
  bad "Spanish footer default keeps its accent"
fi

# Opener: `---`, then one space and a format, or a format right after, or only
# trailing whitespace. Two spaces or a tab before the format is not an opener.
fm_case() {  # fm_case <name> <expected title or -> <printf format>
  printf -- "$3" > "$WORK/fm-$1.crv"
}
fm_case space   "Space Title" '--- yaml\ntitle: Space Title\n---\n\nbody\n'
fm_case tab     "Tab Title"   '---\t\ntitle: Tab Title\n---\n\nbody\n'
fm_case json    "JSON Title"  '---json\n{"title": "JSON Title", "author": "J"}\n---\n\nbody\n'
fm_case comment "Real Title"  '---\ntitle: Real Title # a comment\n---\n\nbody\n'
fm_case hash    "A # B"       '---\ntitle: "A # B" # trailing\n---\n\nbody\n'
fm_case twosp   "-"           '---  yaml\ntitle: Not Frontmatter\n---\n\nbody\n'
fm_case tabfmt  "-"           '---\tyaml\ntitle: Not Frontmatter\n---\n\nbody\n'
for be in "${backends[@]}"; do
  echo "== frontmatter: $be =="
  for spec in "space:Space Title" "tab:Tab Title" "json:JSON Title" "comment:Real Title" "hash:A # B" "twosp:fm-twosp" "tabfmt:fm-tabfmt"; do
    name="${spec%%:*}"; want="${spec#*:}"
    CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/fm-$name.crv" "$WORK/fm-$name.$be.html" >/dev/null 2>&1
    has "frontmatter $name: title is '$want'" "$WORK/fm-$name.$be.html" "<title>$want</title>"
  done
done

# A first-line opener with no closer is frontmatter to the end (carve#5016).
printf -- '---\ntitle: Open Title\n' > "$WORK/fm-open.crv"
for be in "${backends[@]}"; do
  CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/fm-open.crv" "$WORK/fm-open.$be.html" >/dev/null 2>&1
  has "frontmatter without closer: $be title is 'Open Title'" "$WORK/fm-open.$be.html" "<title>Open Title</title>"
done
if [ "$(python3 "$LIB/meta.py" "$WORK/fm-open.crv")" = '{"title": "Open Title"}' ]; then
  ok "meta.py fallback reads frontmatter without closer"
else
  bad "meta.py fallback reads frontmatter without closer"
fi

# --- braced table alignment (carve#5091) ---------------------------------------
for be in "${backends[@]}"; do
  a="$WORK/alignment.$be.html"; render "$be" "$FIX/alignment.crv" "$a"
  has "braced header alignment: $be header row" "$a" "<thead>"
  has "braced header alignment: $be center"     "$a" '<th scope="col" style="text-align: center;">Center</th>'
  has "braced header alignment: $be right"      "$a" '<th scope="col" style="text-align: right;">Right</th>'
  has "braced body alignment: $be overrides column" "$a" '<td style="text-align: left;">r</td>'
done

# --- includes ----------------------------------------------------------------
INC="$WORK/inc"
mkdir -p "$INC/doc/sub" "$INC/outside"
printf 'SECRET-OUTSIDE\n' > "$INC/outside/secret.crv"
ln -s ../outside/secret.crv "$INC/doc/link.crv"
printf 'Beta nested\n' > "$INC/doc/sub/b.crv"
printf 'Alpha\n\n{{ b.crv }}\n\n{{ gone.crv }}\n' > "$INC/doc/sub/a.crv"
printf 'Top\n\n{{ sub/a.crv }}\n' > "$INC/doc/nested.crv"
printf '{{ ../outside/secret.crv }}\n' > "$INC/doc/escape.crv"
printf '{{ link.crv }}\n' > "$INC/doc/symlink.crv"
printf 'Cycle one\n\n{{ c2.crv }}\n' > "$INC/doc/c1.crv"
printf 'Cycle two\n\n{{ c1.crv }}\n' > "$INC/doc/c2.crv"

for be in "${backends[@]}"; do
  echo "== includes: $be =="
  case "$be" in php) R=(php "$LIB/render.php") ;; js) R=(node "$LIB/render.mjs") ;; esac
  o="$WORK/inc.$be"

  "${R[@]}" --deps "$o.deps" "$INC/doc/nested.crv" > "$o.nested" 2> "$o.nested.err"
  has   "nested relative include expands"     "$o.nested" "Beta nested"
  # C2-N-061: a 0.2 include failure carries its cause code (include-not-found, include-outside-root).
  has   "missing target reports itself"       "$o.nested.err" "[include-not-found]"
  has   "warning names the file root-relative" "$o.nested.err" "in sub/a.crv"
  has   "missing target stays literal"        "$o.nested" "{{ gone.crv }}"
  hasnt "no host path in warnings"            "$o.nested.err" "$INC"
  if [ "$(cat "$o.deps")" = "$(printf 'sub/a.crv\nsub/b.crv')" ]; then ok "deps are the files read, root-relative"
  else bad "deps are the files read, root-relative (got: $(tr '\n' ' ' < "$o.deps"))"; fi

  "${R[@]}" --format md "$INC/doc/nested.crv" > "$o.md" 2>/dev/null
  has   "md output expands too"               "$o.md" "Beta nested"

  "${R[@]}" "$INC/doc/escape.crv" > "$o.escape" 2> "$o.escape.err"
  hasnt "traversal out of the input dir refused" "$o.escape" "SECRET-OUTSIDE"
  has   "traversal refusal reports itself"    "$o.escape.err" "[include-outside-root]"

  "${R[@]}" "$INC/doc/symlink.crv" > "$o.symlink" 2>/dev/null
  hasnt "symlink escape refused"              "$o.symlink" "SECRET-OUTSIDE"

  "${R[@]}" --include-root "$INC" "$INC/doc/escape.crv" > "$o.wide" 2>/dev/null
  has   "explicit root widens containment"    "$o.wide" "SECRET-OUTSIDE"

  "${R[@]}" --include-root "$INC" "$INC/doc/nested.crv" > "$o.wide.nested" 2>/dev/null
  has   "top-level path resolves against the input, not the root" "$o.wide.nested" "Beta nested"

  # A typed root resolves against the cwd: "." read against the input's directory would not reach ../outside.
  (cd "$INC" && "${R[@]}" --include-root . doc/escape.crv) > "$o.rel" 2> "$o.rel.err"
  has   "relative root resolves against the cwd" "$o.rel" "SECRET-OUTSIDE"

  "${R[@]}" --no-includes --deps "$o.off.deps" "$INC/doc/nested.crv" > "$o.off" 2> "$o.off.err"
  has   "--no-includes leaves directives literal" "$o.off" "{{ sub/a.crv }}"
  hasnt "--no-includes warns about nothing"   "$o.off.err" "include-"
  if [ ! -s "$o.off.deps" ]; then ok "--no-includes records no deps"; else bad "--no-includes records no deps"; fi

  "${R[@]}" "$INC/doc/c1.crv" > "$o.cycle" 2> "$o.cycle.err"
  has   "cycle reports itself"                "$o.cycle.err" "[include-cycle]"
  has   "cycle still renders the chain once"  "$o.cycle" "Cycle two"
done

# An engine that predates includes must say so rather than render directives as prose.
echo "== includes: engine without include support =="
# Every carve-php 0.2 engine has includes in its core (C2-N), so there is no 0.2 engine without them to fake.
if false; then
  cat > "$WORK/old-autoload.php" <<'EOF'
<?php
$loader = require getenv('REAL_AUTOLOAD');
$loader->unregister();
spl_autoload_register(static function (string $c) use ($loader): void {
    // Hide only what render.php probes: newer parsers load other Include* classes themselves.
    if (!str_ends_with($c, '\\IncludeExpander') && !str_ends_with($c, '\\FilesystemIncludeResolver')) {
        $loader->loadClass($c);
    }
});
EOF
  old_php() { REAL_AUTOLOAD="$CARVE_PHP_AUTOLOAD" CARVE_PHP_AUTOLOAD="$WORK/old-autoload.php" php "$LIB/render.php" "$@"; }
  old_php "$INC/doc/nested.crv" > "$WORK/old.php" 2> "$WORK/old.php.err"
  has   "old carve-php: directives reported literal" "$WORK/old.php.err" "include directives left literal"
  has   "old carve-php: still renders"        "$WORK/old.php" "{{ sub/a.crv }}"
  if old_php --include-root "$INC" "$INC/doc/nested.crv" >/dev/null 2>&1; then
    bad "old carve-php: explicit root is fatal"
  else ok "old carve-php: explicit root is fatal"; fi
else
  echo "  skip - old carve-php rows: every carve-php 0.2 engine has includes"
fi
if [ -n "${CARVE_JS:-}" ] && [[ " ${backends[*]} " == *" js "* ]]; then
  if [ -d "$CARVE_JS/dist" ]; then jsdist="$CARVE_JS/dist"; elif [ -d "$CARVE_JS" ]; then jsdist="$CARVE_JS"; else jsdist="$(dirname "$CARVE_JS")"; fi
  mkdir -p "$WORK/oldjs"
  for f in "$jsdist"/*; do [ "$(basename "$f")" = node.js ] || ln -s "$f" "$WORK/oldjs/"; done
  old_js() { CARVE_JS="$WORK/oldjs/index.js" node "$LIB/render.mjs" "$@"; }
  old_js "$INC/doc/nested.crv" > "$WORK/old.js" 2> "$WORK/old.js.err"
  has   "old carve-js: directives reported literal" "$WORK/old.js.err" "include directives left literal"
  has   "old carve-js: still renders"         "$WORK/old.js" "{{ sub/a.crv }}"
  if old_js --include-root "$INC" "$INC/doc/nested.crv" >/dev/null 2>&1; then
    bad "old carve-js: explicit root is fatal"
  else ok "old carve-js: explicit root is fatal"; fi
else
  echo "  skip - old carve-js rows need CARVE_JS"
fi

echo "== includes: crv2pdf front end =="
CARVE_RENDERER="${backends[0]}" "$HERE/crv2pdf.sh" --md --include-root "$INC" "$INC/doc/escape.crv" "$WORK/front.md" >/dev/null 2>&1
has   "crv2pdf passes --include-root"         "$WORK/front.md" "SECRET-OUTSIDE"
(cd "$INC" && CARVE_RENDERER="${backends[0]}" "$HERE/crv2pdf.sh" --md --include-root=. doc/escape.crv "$WORK/front-rel.md") >/dev/null 2>&1
has   "crv2pdf resolves a relative root against the cwd" "$WORK/front-rel.md" "SECRET-OUTSIDE"
CARVE_RENDERER="${backends[0]}" "$HERE/crv2pdf.sh" --md --no-includes "$INC/doc/nested.crv" "$WORK/front-off.md" >/dev/null 2>&1
has   "crv2pdf passes --no-includes"          "$WORK/front-off.md" "{{ sub/a.crv }}"

# --- Carve 0.2 port: host features rebuilt over the 0.2 API ------------------
echo "== Carve 0.2 host features =="
printf 'He said "hi" [x](https://example.com) and [y](/local).\n' > "$WORK/host.crv"
if [[ " ${backends[*]} " == *" js "* ]]; then
  node "$LIB/render.mjs" "$WORK/host.crv" > "$WORK/host.js.html" 2>/dev/null
  has   "js: an external link opens in a new tab" "$WORK/host.js.html" '<a href="https://example.com" rel="nofollow noopener" target="_blank">x</a>'
  hasnt "js: a local link stays as written"       "$WORK/host.js.html" '<a href="/local" rel='
  has   "js: smart quotes default to English"      "$WORK/host.js.html" '“hi”'
  CARVE_SMART_LOCALE=de node "$LIB/render.mjs" "$WORK/host.crv" > "$WORK/host.de.html" 2>/dev/null
  has   "js: CARVE_SMART_LOCALE picks the quotes"  "$WORK/host.de.html" '„hi“'
  printf '= Top\n\n::: toc\n\n:::\n\n== Sub\n' > "$WORK/toc.crv"
  node "$LIB/render.mjs" "$WORK/toc.crv" > "$WORK/toc.js.html" 2>/dev/null
  has   "js: a ::: toc marker lists the headings" "$WORK/toc.js.html" '<li><a href="#Sub">Sub</a></li>'
  node "$LIB/render.mjs" --format txt "$FIX/marks.crv" > "$WORK/marks.txt" 2>/dev/null
  has   "js: txt is the plain-text export"         "$WORK/marks.txt" "Tip body."
fi
if [[ " ${backends[*]} " == *" php "* ]]; then
  php "$LIB/render.php" --format md "$FIX/marks.crv" > "$WORK/marks.php.md" 2>/dev/null
  has   "php: md is the Markdown export"          "$WORK/marks.php.md" "# Heading one"
  php "$LIB/render.php" --format txt "$FIX/marks.crv" > "$WORK/marks.php.txt" 2>/dev/null
  has   "php: txt is the plain-text export"       "$WORK/marks.php.txt" "Tip body."
  php "$LIB/render.php" "$WORK/host.crv" > "$WORK/host.php.html" 2>/dev/null
  has   "php: an external link opens in a new tab" "$WORK/host.php.html" '<a href="https://example.com" rel="nofollow noopener" target="_blank">x</a>'
  hasnt "php: a local link stays as written"       "$WORK/host.php.html" '<a href="/local" rel='
  has   "php: smart quotes default to English"      "$WORK/host.php.html" '“hi”'
  CARVE_SMART_LOCALE=de php "$LIB/render.php" "$WORK/host.crv" > "$WORK/host.php.de.html" 2>/dev/null
  has   "php: CARVE_SMART_LOCALE picks the quotes"  "$WORK/host.php.de.html" '„hi“'
  printf '= Top\n\n::: toc\n\n:::\n\n== Sub\n' > "$WORK/toc.php.crv"
  php "$LIB/render.php" "$WORK/toc.php.crv" > "$WORK/toc.php.html" 2>/dev/null
  has   "php: a ::: toc marker lists the headings" "$WORK/toc.php.html" '<li><a href="#Sub">Sub</a></li>'
fi

cat > "$WORK/toc-text.crv" <<'EOF'
::: toc
:::

= <https://example.org>

> == Aside

== $`x`

== Cost $$

== R$&D

{#short depth=1}
::: toc
:::
EOF
python3 -c 'print("::: toc\n:::\n\n" * 200 + "".join(f"= Chapter {i}\n\n" for i in range(200)))' > "$WORK/toc-many.crv"
printf -- '---\r\nwikiBase: https://example.com/wiki\r\n---\r\n:wiki[My Page|page]\r\n' > "$WORK/wiki-crlf.crv"
tr -d '\r' < "$WORK/wiki-crlf.crv" > "$WORK/wiki-lf.crv"
for be in "${backends[@]}"; do
  toc="$WORK/toc-text.$be.html"; render "$be" "$WORK/toc-text.crv" "$toc"
  has "$be toc keeps a URL heading" "$toc" '<li><a href="#https-example-org">https://example.org</a>'
  has "$be toc keeps a formula" "$toc" '<li><a href="#x"><span class="math inline" role="math">\(x\)</span></a></li>'
  has "$be toc keeps dollar signs" "$toc" '<li><a href="#Cost">Cost $$</a></li>'
  has "$be toc keeps an ampersand after a dollar sign" "$toc" '<li><a href="#R-D">R$&amp;D</a></li>'
  hasnt "$be toc leaves out a quoted heading" "$toc" 'href="#Aside"'
  [ "$(grep -c 'href="#https-example-org"' "$toc")" -eq 2 ] && [ "$(grep -c 'href="#Cost"' "$toc")" -eq 1 ] && ok "$be toc depth limits the levels" || bad "$be toc depth limits the levels"
  render "$be" "$WORK/toc-many.crv" "$WORK/toc-many.$be.html"
  has "$be repeated toc renders" "$WORK/toc-many.$be.html" '<li><a href="#Chapter-199">Chapter 199</a></li>'
  [ "$(wc -c < "$WORK/toc-many.$be.html")" -lt 1000000 ] && ok "$be repeated toc stays within the output budget" || bad "$be repeated toc stays within the output budget"
  for eol in lf crlf; do
    case "$be" in
      php) php "$LIB/render.php" --format txt "$WORK/wiki-$eol.crv" ;;
      js) node "$LIB/render.mjs" --format txt "$WORK/wiki-$eol.crv" ;;
    esac > "$WORK/wiki-$eol.$be.txt" 2>/dev/null
    [ "$(cat "$WORK/wiki-$eol.$be.txt")" = page ] && ok "$be txt export of a wiki link, $eol" || bad "$be txt export of a wiki link, $eol"
  done
done
if [[ " ${backends[*]} " == *" js "* ]]; then
  printf -- '---\nwikiBase: https://e.org/w\n---\n::: toc "Contents"\nSee :wiki[One|World].\n\n```mermaid\na\n```\n:::\n\n= A\n\n= See :wiki[One|World] :index[ABC]\n' > "$WORK/toc-body.crv"
  render js "$WORK/toc-body.crv" "$WORK/toc-body.html"
  has "js toc keeps its title" "$WORK/toc-body.html" '<p class="admonition-title">Contents</p>'
  has "js toc body keeps a wiki link" "$WORK/toc-body.html" '<a href="https://e.org/w/One"'
  has "js toc body keeps a diagram" "$WORK/toc-body.html" '<pre class="mermaid"'
  has "js toc with a body lists the headings" "$WORK/toc-body.html" '<li><a href="#A">A</a></li>'
  has "js toc entry shows a wiki link as text" "$WORK/toc-body.html" '<li><a href="#See">See World </a></li>'
  mkdir -p "$WORK/distdir"
  printf 'export const VERSION = "0.2.99"; export const render = () => "";\n' > "$WORK/distdir/index.js"
  printf 'export const tabs = () => {};\n' > "$WORK/distdir/extensions.js"
  printf '{"type":"module"}\n' > "$WORK/distdir/package.json"
  [ "$(CARVE_JS="$WORK/distdir" node "$LIB/render.mjs" --probe)" = 0.2.99 ] && ok "CARVE_JS may name a dist directory" || bad "CARVE_JS may name a dist directory"
fi

# Backend parity for tabs, toc, autolinks, metadata, exports and title fallback.
for be in "${backends[@]}"; do
  render "$be" "$FIX/audit-panels.crv" "$WORK/audit-panels.$be.html"
  has "$be tabs render panels" "$WORK/audit-panels.$be.html" '<section class="tabs-panel">'
  has "$be tabs render labels" "$WORK/audit-panels.$be.html" '<h3 class="tabs-label">'
  has "$be toc uses div" "$WORK/audit-panels.$be.html" '<div class="toc">'
  CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$FIX/audit-panels.crv" "$WORK/audit-panels-wrapped.$be.html" >/dev/null 2>&1
  has "$be title skips generated tab label" "$WORK/audit-panels-wrapped.$be.html" '<title>Heading</title>'
  printf '<https://example.com>\n' > "$WORK/autolink.crv"
  render "$be" "$WORK/autolink.crv" "$WORK/autolink.$be.html"
  has "$be autolink opens externally" "$WORK/autolink.$be.html" 'target="_blank"'
  printf '= First heading\n\n---yaml\ntitle: Later\n---\n' > "$WORK/later.crv"
  CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/later.crv" "$WORK/later.$be.html" >/dev/null 2>&1
  has "$be first heading is title" "$WORK/later.$be.html" '<title>First heading</title>'
  printf '= Results[^n]\n\n[^n]: A note.\n' > "$WORK/heading-note.crv"
  CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/heading-note.crv" "$WORK/heading-note.$be.html" >/dev/null 2>&1
  has "$be title omits heading footnote number" "$WORK/heading-note.$be.html" '<title>Results</title>'
  case "$be" in php) R=(php "$LIB/render.php");; js) R=(node "$LIB/render.mjs");; esac
  for fmt in md txt; do
    "${R[@]}" --format "$fmt" "$INC/doc/escape.crv" > "$WORK/export.$be.$fmt" 2> "$WORK/export.$be.$fmt.err"
    has "$be $fmt include warning" "$WORK/export.$be.$fmt.err" '[include-outside-root]'
  done
done

# Frontmatter values are normalized before they reach HTML or PDF metadata.
cat > "$WORK/meta-values.crv" <<'EOF'
---yaml
title: [A, B]
author: [Ann, Bob]
date: [2026, 12]
kicker: [One, Two]
tags: [1, 2]
footer: [Page, 1]
description: [Alpha, Beta]
---

Body.
EOF
cat > "$WORK/meta-dicts.crv" <<'EOF'
---json
{"title":{"bad":"value"},"author":{"bad":"value"},"date":{"bad":"value"},"kicker":{"bad":"value"},"tags":{"bad":"value"},"footer":{"bad":"value"},"description":{"bad":"value"}}
---

Body.
EOF
cat > "$WORK/meta-tags.crv" <<'EOF'
---json
{"tags":[1,2]}
---

Body.
EOF
for be in "${backends[@]}"; do
  CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/meta-values.crv" "$WORK/meta-values.$be.html" > /dev/null 2> "$WORK/meta-values.$be.err"
  has "$be list title is joined" "$WORK/meta-values.$be.html" '<title>A, B</title>'
  has "$be list author is joined" "$WORK/meta-values.$be.html" 'By Ann, Bob'
  has "$be list kicker is joined" "$WORK/meta-values.$be.html" 'One, Two'
  CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/meta-tags.crv" "$WORK/meta-tags.$be.html" > /dev/null 2> "$WORK/meta-tags.$be.err"
  has "$be numeric tags are joined" "$WORK/meta-tags.$be.html" '1, 2'
  hasnt "$be list does not print Python repr" "$WORK/meta-values.$be.html" "['"
  CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/meta-dicts.crv" "$WORK/meta-dicts.$be.html" > /dev/null 2> "$WORK/meta-dicts.$be.err"
  has "$be dict title falls back to filename" "$WORK/meta-dicts.$be.html" '<title>meta-dicts</title>'
  has "$be invalid footer keeps default page numbers" "$WORK/meta-dicts.$be.html" 'counter(page)'
  for key in title author date kicker tags footer description; do
    has "$be invalid $key warns" "$WORK/meta-dicts.$be.err" "warning: ignoring $key"
  done
done
cat > "$WORK/meta-empty.crv" <<'EOF'
---
title:
lang:
author:
  - José
  - 李
footer:
---

Body.
EOF
cat > "$WORK/meta-quoted.crv" <<'EOF'
---
author: ["Li,Wei", 'Smith, Amy', O'Brien, D'Arcy]
description: Snow & "Rain"
---

Body.
EOF
for be in "${backends[@]}"; do
  if CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/meta-empty.crv" "$WORK/meta-empty.$be.html" > /dev/null 2>&1; then
    has "$be author on several lines is joined" "$WORK/meta-empty.$be.html" 'By José, 李'
    has "$be empty title falls back to filename" "$WORK/meta-empty.$be.html" '<title>meta-empty</title>'
    has "$be empty lang falls back to English" "$WORK/meta-empty.$be.html" '<html lang="en">'
    hasnt "$be empty footer disables page numbers" "$WORK/meta-empty.$be.html" 'counter(page)'
    hasnt "$be no description, no meta element" "$WORK/meta-empty.$be.html" 'name="description"'
  else bad "$be empty frontmatter values render"; fi
  CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/meta-quoted.crv" "$WORK/meta-quoted.$be.html" > /dev/null 2>&1
  has "$be commas inside quotes stay in the item" "$WORK/meta-quoted.$be.html" "By Li,Wei, Smith, Amy, O&#x27;Brien, D&#x27;Arcy"
  has "$be description is escaped metadata" "$WORK/meta-quoted.$be.html" '<meta name="description" content="Snow &amp; &quot;Rain&quot;">'
done
mkdir -p "$WORK/one" "$WORK/two" "$WORK/outputs" "$WORK/names/sub"
printf 'Body.\n' > "$WORK/one/same.crv"
printf 'Body.\n' > "$WORK/two/same.crv"
if "$HERE/crv2pdf.sh" --html --out-dir "$WORK/outputs" "$WORK/one/same.crv" "$WORK/two/same.crv" > "$WORK/collision.out" 2>&1; then
  bad "batch basename collision is rejected"
else
  [ "$?" -eq 2 ] && ok "batch basename collision exits 2" || bad "batch basename collision exits 2"
fi
has "collision names the first input" "$WORK/collision.out" "$WORK/one/same.crv"
has "collision names the second input" "$WORK/collision.out" "$WORK/two/same.crv"
[ ! -e "$WORK/outputs/same.html" ] && ok "collision writes no output" || bad "collision writes no output"
printf 'Body.\n' > "$WORK/names/notes"
(cd "$WORK/names" && "$HERE/crv2pdf.sh" --html ./notes >/dev/null 2>&1)
[ -e "$WORK/names/notes.html" ] && ok "extensionless ./notes gets notes.html" || bad "extensionless ./notes gets notes.html"
python3 -c 'from pathlib import Path; import sys; Path(sys.argv[1]).unlink()' "$WORK/names/notes.html"
(cd "$WORK/names/sub" && "$HERE/crv2pdf.sh" --html ../notes >/dev/null 2>&1)
[ -e "$WORK/names/notes.html" ] && [ ! -e "$WORK/names/sub/..html" ] && ok "extensionless ../notes keeps its basename" || bad "extensionless ../notes keeps its basename"

# The source must survive an output path that names it, whatever the spelling.
guard="$WORK/guard"; mkdir -p "$guard/other"
for ext in md txt html; do
  printf 'A "quoted" word.\n' > "$guard/doc.$ext"
  if (cd "$guard" && "$HERE/crv2pdf.sh" --"$ext" "doc.$ext") > "$guard/log" 2>&1; then
    bad "--$ext on a .$ext input is refused"
  else ok "--$ext on a .$ext input is refused"; fi
  [ "$(cat "$guard/doc.$ext")" = 'A "quoted" word.' ] && ok "--$ext keeps the .$ext source" || bad "--$ext keeps the .$ext source"
done
has "the refusal names the file" "$guard/log" "crv2pdf: output would overwrite the input: ./doc.html"
ln -s ../doc.md "$guard/other/link.txt"
if "$HERE/crv2pdf.sh" --txt "$guard/doc.md" "$guard/other/link.txt" > /dev/null 2>&1; then
  bad "an output symlink to the input is refused"
else ok "an output symlink to the input is refused"; fi
"$HERE/crv2pdf.sh" --md --out-dir "$guard" "$guard/doc.md" "$WORK/one/same.crv" > /dev/null 2>&1
rc=$?
[ "$rc" -eq 1 ] && [ -s "$guard/same.md" ] && ok "a refused batch input fails the batch, the rest is built" || bad "a refused batch input fails the batch, the rest is built"
[ "$(cat "$guard/doc.md")" = 'A "quoted" word.' ] && ok "symlink and batch output keep the source" || bad "symlink and batch output keep the source"
"$HERE/crv2pdf.sh" --md "$guard/doc.md" "$guard/copy.md" > /dev/null 2>&1 && [ -s "$guard/copy.md" ] && ok "a matching extension with another output works" || bad "a matching extension with another output works"

# No run may replace a Carve source, whatever the first name, the letter case or the link.
sources="$WORK/sources"; mkdir -p "$sources"
refuses_source() {  # refuses_source <label> <exit> <file to keep> <named in the message> <args...>
  local label="$1" want="$2" keep="$3" named="$4" got=0; shift 4
  printf 'Keep me.\n' > "$sources/$keep"
  # Python for the time limit: an accepted --watch never ends.
  (cd "$sources" && python3 -c 'import subprocess, sys; sys.exit(subprocess.run(sys.argv[1:], timeout=60).returncode)' \
    "$HERE/crv2pdf.sh" "$@") > "$sources/log" 2>&1 || got=$?
  if [ "$got" = "$want" ] && [ "$(cat "$sources/$keep")" = 'Keep me.' ] && grep -qF -- "$named" "$sources/log"; then ok "$label"
  else bad "$label (exit $got, $(head -c 200 "$sources/log" | tr '\n' ' '))"; fi
}
for name in README.md notes.txt a.carve a.crv; do printf 'Input.\n' > "$sources/$name"; done
ln -s b.crv "$sources/one-hop.out"
ln -s one-hop.out "$sources/two-hops.out"
formats="md txt html"
python3 -c 'import websocket' 2>/dev/null && formats="$formats pdf"
for fmt in $formats; do
  refuses_source "--$fmt README.md b.crv is refused" 1 b.crv "Carve source file: b.crv" "--$fmt" README.md b.crv
  refuses_source "--$fmt notes.txt b.crv is refused" 1 b.crv "Carve source file: b.crv" "--$fmt" notes.txt b.crv
  refuses_source "--$fmt a.carve b.carve is refused" 1 b.carve "Carve source file: b.carve" "--$fmt" a.carve b.carve
  refuses_source "--$fmt a.crv B.CRV is refused" 1 B.CRV "Carve source file: B.CRV" "--$fmt" a.crv B.CRV
  refuses_source "--$fmt to a symlink to a .crv is refused" 1 b.crv "Carve source file: two-hops.out -> b.crv" "--$fmt" a.crv two-hops.out
  refuses_source "--$fmt to b.crv/ is refused" 1 b.crv "b.crv/" "--$fmt" README.md b.crv/
  for second in b.crv B.CRV b.carve two-hops.out; do
    refuses_source "--$fmt --watch a.crv $second is refused" 2 "${second/two-hops.out/b.crv}" "$second" "--$fmt" --watch a.crv "$second"
  done
done
ln -s b.crv/ "$sources/slash-source.out"
ln -s README.md/ "$sources/slash-input.out"
ln -s README.md/../README.md "$sources/dots-input.out"
printf 'Keep me.\n' > "$sources/linked.crv"
ln "$sources/linked.crv" "$sources/hard.out"
for fmt in $formats; do
  refuses_source "--$fmt to a symlink to b.crv/ is refused" 1 b.crv "Carve source file: slash-source.out -> b.crv" "--$fmt" README.md slash-source.out
  refuses_source "--$fmt to a symlink to the input with a slash is refused" 1 README.md "overwrite the input: slash-input.out" "--$fmt" README.md slash-input.out
  refuses_source "--$fmt to a symlink through a file is refused" 1 README.md "dots-input.out" "--$fmt" README.md dots-input.out
  # The PDF is a new file under the old name, so it leaves other hard links alone.
  [ "$fmt" = pdf ] || refuses_source "--$fmt to a hard link of another source is refused" 1 linked.crv "more than one name: hard.out" "--$fmt" README.md hard.out
done
printf '#!/bin/sh\nexit 1\n' > "$sources/readlink"; chmod +x "$sources/readlink"
PATH="$sources:$PATH" refuses_source "an output link that cannot be read is refused" 1 b.crv "cannot resolve the output link: one-hop.out" --md README.md one-hop.out
refuses_source "a missing .crv is no output either" 1 b.crv "Carve source file: new.crv" --md README.md new.crv
[ ! -e "$sources/new.crv" ] && ok "the refused output is not created" || bad "the refused output is not created"
printf 'Keep me.\n' > "$sources/other.md"
ln "$sources/other.md" "$sources/a.txt"
refuses_source "a batch output that is a hard link to another input is refused" 1 other.md "overwrite the input: ./a.txt" --txt --out-dir . a.crv other.md
mkdir -p "$sources/watched"
refuses_source "--watch --out-dir takes no second name" 2 watched/a.txt "takes one input" --txt --watch --out-dir watched a.crv watched/a.txt
cp "$sources/a.crv" "$sources/twice.crv"
refuses_source "--watch refuses its input as a second .crv" 2 twice.crv "takes one input" --txt --watch twice.crv twice.crv
refuses_source "--watch into a missing directory fails as a build" 1 b.crv "output directory does not exist: no/x.txt" --txt --watch a.crv no/x.txt
grep -q 'takes one input' "$sources/log" && bad "and does not blame the inputs" || ok "and does not blame the inputs"
ln -s -- -notes.txt "$sources/dash.txt"; printf 'Old.\n' > "$sources/-notes.txt"
if (cd "$sources" && "$HERE/crv2pdf.sh" --txt a.crv dash.txt) > /dev/null 2>&1 && grep -q 'Input' "$sources/-notes.txt"; then
  ok "a link to a name with a leading hyphen works"; else bad "a link to a name with a leading hyphen works"; fi
if (cd "$sources" && "$HERE/crv2pdf.sh" --md a.crv b.crv) > /dev/null 2>&1 && [ -s "$sources/a.md" ] && [ -s "$sources/b.md" ]; then
  ok "a.crv b.crv are two inputs"; else bad "a.crv b.crv are two inputs"; fi
if (cd "$sources" && "$HERE/crv2pdf.sh" --html --out-dir out README.md b.crv a.carve) > /dev/null 2>&1 && [ -s "$sources/out/b.html" ] && [ -s "$sources/out/a.html" ]; then
  ok "--out-dir takes inputs of any type"; else bad "--out-dir takes inputs of any type"; fi

# A browser that is missing or cannot start leaves no temporary profile.
if python3 -c 'import websocket' 2>/dev/null; then
  py="$(command -v python3)"
  mkdir -p "$WORK/nochrome" "$WORK/profiles"
  printf '\177ELF' > "$WORK/nochrome/broken"; chmod +x "$WORK/nochrome/broken"
  printf '<p>x</p>' > "$WORK/nochrome/in.html"; printf '1' > "$WORK/nochrome/e.js"
  for chrome in missing broken; do
    for script in "print_cdp.py|$WORK/nochrome/out.pdf" "probe_cdp.py|$WORK/nochrome/e.js"; do
      if TMPDIR="$WORK/profiles" PATH="$WORK/nochrome" CHROME_BIN="$chrome" "$py" "$LIB/${script%%|*}" "$WORK/nochrome/in.html" "${script#*|}" > /dev/null 2>&1; then
        bad "${script%%|*} fails with a $chrome browser"
      elif [ -n "$(ls -A "$WORK/profiles")" ]; then
        bad "${script%%|*} leaves no profile with a $chrome browser"
      else ok "${script%%|*} leaves no profile with a $chrome browser"; fi
    done
  done
fi

# --- version surface ---------------------------------------------------------
# CRV2PDF_VERSION in crv2pdf.sh is the single source of truth, and the tag is
# cut from the newest released CHANGELOG heading. Asserting one against the
# other is what stops `crv2pdf --version` from naming a version nobody shipped.
echo "== version =="
ver_printed="$("$HERE/crv2pdf.sh" --version 2>/dev/null)"
ver_changelog="$(grep -m1 -oE '^## \[[0-9]+\.[0-9]+\.[0-9]+\]' "$HERE/CHANGELOG.md" | tr -d '#[] ')"
if [ -n "$ver_changelog" ]; then
  if [ "$ver_printed" = "crv2pdf $ver_changelog" ]; then
    ok "--version agrees with the newest CHANGELOG release ($ver_changelog)"
  else
    bad "--version agrees with the newest CHANGELOG release (printed '$ver_printed', CHANGELOG says $ver_changelog)"
  fi
else
  bad "CHANGELOG.md carries a released version heading"
fi

echo "== watch with a second .crv =="
watch="$WORK/watch-second"
mkdir "$watch"
printf 'First.\n' > "$watch/a.crv"
printf 'Second.\n' > "$watch/b.crv"
rc=0
# Python, not `timeout`: macOS has no such command, and an accepted watch never ends.
python3 -c 'import subprocess, sys; sys.exit(subprocess.run(sys.argv[1:], timeout=20).returncode)' \
  "$HERE/crv2pdf.sh" --md --watch "$watch/a.crv" "$watch/b.crv" > "$watch/log" 2>&1 || rc=$?
if [ "$rc" = 2 ]; then ok "--watch refuses a second .crv"; else bad "--watch refuses a second .crv (exit $rc)"; fi
if [ "$(cat "$watch/b.crv")" = 'Second.' ]; then ok "the second .crv is untouched"; else bad "the second .crv is untouched"; fi

echo "== help =="
# Only what the script itself runs is on PATH: help must work before the tools are installed.
mkdir "$WORK/help-bin"
for tool in bash cat dirname readlink; do ln -s "$(command -v "$tool")" "$WORK/help-bin/$tool"; done
for flag in --help -h; do
  if PATH="$WORK/help-bin" bash "$HERE/crv2pdf.sh" "$flag" > "$WORK/help" 2>"$WORK/help-err" && [ ! -s "$WORK/help-err" ]; then
    ok "$flag prints to stdout and exits 0 without the rendering tools"
  else
    bad "$flag prints to stdout and exits 0 without the rendering tools"
  fi
  has "$flag shows the usage" "$WORK/help" "crv2pdf <input.crv> [output]"
  has "$flag shows the required tools" "$WORK/help" "Required tools:"
done
missing=""
parser="$(sed -n '/^while \[ \$# -gt 0 \]/,/^done$/p' "$HERE/crv2pdf.sh")"
options="$(grep -E '^ +--?[a-z]' <<< "$parser" | sed 's/).*//' | grep -oE -- '--?[A-Za-z][a-z-]*' | sort -u)"
for option in $options; do
  grep -qE -- "(^|[ ,])$option([][ ,=]|\$)" "$WORK/help" || missing="$missing $option"
done
if [ -n "$options" ] && [ -z "$missing" ]; then ok "--help lists every option"; else bad "--help lists every option (missing:$missing)"; fi

# The tag-time gate runs tests/version-gate.sh over a tag name, which only a
# tag push supplies. Both controls run here so a PR proves the check can go red
# as well as green; a gate only ever exercised on the happy path is not a gate.
if "$HERE/tests/version-gate.sh" "$ver_changelog" >/dev/null 2>&1; then
  ok "version-gate accepts the version the repo claims"
else
  bad "version-gate accepts the version the repo claims"
fi
if "$HERE/tests/version-gate.sh" 9.9.9 >/dev/null 2>&1; then
  bad "version-gate refuses a tag the repo does not claim"
else
  ok "version-gate refuses a tag the repo does not claim"
fi

# --- code fence line options -------------------------------------------------
for be in "${backends[@]}"; do
  output="$WORK/fences.$be.html"
  if CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$FIX/fences.crv" "$output" >/dev/null 2>&1 &&
     python3 - "$output" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
def block(name):
    match = re.search(r'<pre\b[^>]*\bid="' + name + r'"[^>]*>.*?</pre>', s, re.S)
    assert match, name
    return match.group()
def lines(markup):
    return re.findall(r'<span class="(line[^"]*)" style="--indent:[^"]*" data-line-number="([^"]*)">', markup)
numbered = block("numbered")
assert [int(n) for _, n in lines(numbered)] == [42, 43, 44, 45, 46]
assert [i for i, (classes, _) in enumerate(lines(numbered), 1) if "code-highlight" in classes] == [1, 3, 4, 5]
assert 'title="src/Lines.php"' in numbered
figure = re.search(r'<figure\b[^>]*\bid="captioned"[^>]*>.*?</figure>', s, re.S)
assert figure and "Listing 1: Changed call" in figure.group()
captioned = re.search(r'<pre\b.*?</pre>', figure.group(), re.S).group()
assert [int(n) for _, n in lines(captioned)] == [8, 9, 10]
assert "code-highlight diff add" in captioned and 'title="src/diff.js"' in captioned
noted = block("noted-diff")
assert [int(n) for _, n in lines(noted)] == [12, 13]
assert "code-highlight diff add" in noted and 'data-callout="6"' in noted
unknown = block("unknown")
assert [int(n) for _, n in lines(unknown)] == [1, 2]
assert [i for i, (classes, _) in enumerate(lines(unknown), 1) if "code-highlight" in classes] == [2]
long = block("long-lines")
assert "carve-long" in long and [int(n) for _, n in lines(long)] == list(range(99, 119))
assert [i for i, (classes, _) in enumerate(lines(long), 1) if "code-highlight" in classes] == [16]
PY
  then ok "$be fence line options"; else bad "$be fence line options"; fi
done

# --- wrap.py: page-geometry validation --------------------------------------
echo "== wrap.py page geometry =="
render "${backends[0]}" "$FIX/marks.crv" "$WORK/frag.html"

# valid paper/margin -> @page override present
echo '{"paper":"Letter","margin":"12mm"}' > "$WORK/ok.json"
python3 "$LIB/wrap.py" "$WORK/frag.html" "$WORK/ok.json" "$FIX" "$WORK/ok.html" "$HERE/themes/carve-css/tokens.css" "$HERE/themes/carve-css/core.css" "$HERE/themes/carve-css/extensions.css" "$HERE/themes/carve-css/recipes.css" "$HERE/themes/base.css" "$HERE/themes/print.css" 2>/dev/null
has  "valid paper inlined"  "$WORK/ok.html" "size: Letter;"
has  "recipe theme inlined" "$WORK/ok.html" "--carve-tree-indent"
has  "Carve theme scope"     "$WORK/ok.html" '<body class="carve">'
has  "PHP syntax highlighted" "$WORK/ok.html" 'syntax-highlighted'
has  "Carve syntax highlighted" "$WORK/ok.html" 'class="tok-gs">strong</span>'

# injection attempt -> rejected, not inlined
printf '{"paper":"A4; } body { background: red } @page {"}' > "$WORK/evil.json"
python3 "$LIB/wrap.py" "$WORK/frag.html" "$WORK/evil.json" "$FIX" "$WORK/evil.html" "$HERE/themes/carve-css/tokens.css" "$HERE/themes/carve-css/core.css" "$HERE/themes/carve-css/extensions.css" "$HERE/themes/carve-css/recipes.css" "$HERE/themes/base.css" "$HERE/themes/print.css" 2>/dev/null
hasnt "css injection rejected" "$WORK/evil.html" "background: red"

# no heading starts a page; only an explicit page break does
echo '{"pageBreaks":"h2"}' > "$WORK/flow.json"
python3 "$LIB/wrap.py" "$WORK/frag.html" "$WORK/flow.json" "$FIX" "$WORK/flow.html" "$HERE/themes/base.css" "$HERE/themes/print.css" 2>/dev/null
hasnt "a stale pageBreaks key adds no break" "$WORK/flow.html" "h2 { break-before: page"

for theme in base classic/theme; do
  has "$theme body text uses the document font token" "$HERE/themes/$theme.css" 'font: 13px/1.62 var(--carve-font-body, var(--font-body));'
done

# Without their libraries, JSON diagrams print as code. A copy outside the repo finds none.
mkdir -p "$WORK/bare/repo"
cp -R "$LIB" "$HERE/themes" "$WORK/bare/repo/"
cat > "$WORK/json.crv" <<'EOF'
{#sales .wide}
```chart
{"type":"bar","data":{"labels":["a<b"]}}
```

{#v .chart}
```vega-lite
{"mark":"bar"}
```
EOF
for be in "${backends[@]}"; do
  render "$be" "$WORK/json.crv" "$WORK/json.$be.frag"
  env -u CARVE_CHART -u CARVE_VEGA python3 "$WORK/bare/repo/lib/wrap.py" "$WORK/json.$be.frag" "$WORK/flow.json" "$FIX" "$WORK/json.$be.html" "$HERE/themes/base.css" 2>/dev/null
  has "$be chart without Chart.js is code" "$WORK/json.$be.html" '<pre id="sales" class="chart wide"><code class="language-chart">{&quot;type&quot;:&quot;bar&quot;,&quot;data&quot;:{&quot;labels&quot;:[&quot;a&lt;b&quot;]}}</code></pre>'
  has "$be vega-lite with an id and a class is code" "$WORK/json.$be.html" '<pre id="v" class="vega-lite chart"><code class="language-vega-lite">{&quot;mark&quot;:&quot;bar&quot;}</code></pre>'
done

# --- make check: the preflight must name every optional dependency ----------
# A preflight that omits a dependency reports ready and then degrades, which is
# how Pygments went missing from it. These assertions are what stops the next
# one going unnoticed; they check the target's output, not the host's state, so
# they hold whether or not a given dependency is installed here.
echo "== preflight =="
make -C "$HERE" check > "$WORK/check.out" 2>&1 || true
for dep in renderer python3 pygments websocket-client chrome inotifywait katex mermaid chart.js @hpcc-js/wasm-graphviz wavedrom abcjs vega @terrastruct/d2; do
  has "make check reports $dep" "$WORK/check.out" "$dep"
done
has "make check separates required from optional" "$WORK/check.out" "optional:"

# The one fatal condition, and the one thing that must never be fatal. Both are
# asserted by running the target, because a check that cannot fail is worth
# nothing and a check that fails on an optional dependency blocks an install.
if make -C "$HERE" check >/dev/null 2>&1; then
  ok "make check passes when an engine resolves"
else
  bad "make check passes when an engine resolves"
fi

# --- front-end output and dependency errors ----------------------------------
echo "== front end: output and dependency errors =="
CARVE_RENDERER="${backends[0]}" "$HERE/crv2pdf.sh" --html "$FIX/marks.crv" "$WORK/quiet.html" > "$WORK/quiet.out" 2>&1
hasnt "--html prints no temp-dir path" "$WORK/quiet.out" "crv2pdf."
has   "--html reports the output it wrote" "$WORK/quiet.out" "$WORK/quiet.html"

# Trusted project and CLI CSS, theme selection, and checked nested PDF tokens.
mkdir -p "$WORK/style-doc" "$WORK/style-root"
cat > "$WORK/style-doc/input.crv" <<'EOF'
---yaml
pdf:
  accent: "#0a5"
  font-size: 10.5pt
---

# Styled
EOF
echo '.carve h1 { color: green; }' > "$WORK/style-doc/carve-pdf.css"
echo '.carve h1 { color: blue; }' > "$WORK/cli.css"
"$HERE/crv2pdf.sh" --html --theme classic --css "$WORK/cli.css" \
  "$WORK/style-doc/input.crv" "$WORK/styled.html" >/dev/null 2>&1
has "document pdf accent token" "$WORK/styled.html" '--carve-accent: #0a5;'
has "document pdf font size token" "$WORK/styled.html" '--pdf-font-size: 10.5pt;'
has "project stylesheet included" "$WORK/styled.html" 'color: green;'
has "CLI stylesheet included" "$WORK/styled.html" 'color: blue;'
mkdir -p "$WORK/export"
echo 'body { background: url("asset.png"); }' > "$WORK/style-doc/assets.css"
"$HERE/crv2pdf.sh" --html --css "$WORK/style-doc/assets.css" \
  "$WORK/style-doc/input.crv" "$WORK/export/styled.html" >/dev/null 2>&1
has "exported HTML resolves CSS asset from final output" "$WORK/export/styled.html" 'url("../style-doc/asset.png")'
hasnt "exported HTML has no temporary CSS path" "$WORK/export/styled.html" 'crv2pdf.'
if python3 - "$WORK/styled.html" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
assert s.index('--carve-accent: #0a5;') < s.index('color: green;') < s.index('color: blue;')
PY
then ok "style cascade order"
else bad "style cascade order"; fi
echo '.carve h1 { color: purple; }' > "$WORK/style-root/carve-pdf.css"
"$HERE/crv2pdf.sh" --html --include-root "$WORK/style-root" \
  "$WORK/style-doc/input.crv" "$WORK/root-style.html" >/dev/null 2>&1
has "include root chooses project CSS" "$WORK/root-style.html" 'color: purple;'
hasnt "include root excludes input project CSS" "$WORK/root-style.html" 'color: green;'
if "$HERE/crv2pdf.sh" --html --css "$WORK/missing.css" \
  "$WORK/style-doc/input.crv" "$WORK/no-style.html" > "$WORK/missing-css.out" 2>&1; then
  bad "missing --css is rejected"
else ok "missing --css is rejected"; fi
has "missing --css is named" "$WORK/missing-css.out" 'stylesheet not readable'

# A module that refuses to import stands in for a missing websocket-client.
mkdir -p "$WORK/nows"; echo 'raise ImportError("shadowed")' > "$WORK/nows/websocket.py"
if PYTHONPATH="$WORK/nows" CARVE_RENDERER="${backends[0]}" "$HERE/crv2pdf.sh" "$FIX/marks.crv" "$WORK/nows.pdf" > "$WORK/nows.out" 2>&1; then
  bad "--pdf without websocket-client fails"
else
  ok "--pdf without websocket-client fails"
fi
has   "missing websocket-client names the package" "$WORK/nows.out" "pip install websocket-client"
hasnt "missing websocket-client prints no traceback" "$WORK/nows.out" "Traceback"

# --- front end: argument validation and failure propagation ------------------
echo "== front end: arguments and failures =="
if "$HERE/crv2pdf.sh" "$FIX/marks.crv" --bogus > "$WORK/bogus.out" 2>&1; then bad "an unknown flag is refused"
else ok "an unknown flag is refused"; fi
has   "the unknown flag is named" "$WORK/bogus.out" "--bogus"
[ -e "$HERE/--bogus" ] && { bad "an unknown flag is not used as the output path"; rm -f "$HERE/--bogus"; } || ok "an unknown flag is not used as the output path"
if "$HERE/crv2pdf.sh" "$FIX/marks.crv" "$WORK/x.docx" --format=docx > "$WORK/fmt.out" 2>&1; then bad "an unknown --format is refused"
else ok "an unknown --format is refused"; fi
[ -e "$WORK/x.docx" ] && bad "an unknown --format writes nothing" || ok "an unknown --format writes nothing"

CARVE_RENDERER="${backends[0]}" "$HERE/crv2pdf.sh" --html "$FIX/marks.crv" "$WORK/no/such/dir/x.html" > "$WORK/nodir.out" 2>&1
has   "a missing output directory is reported" "$WORK/nodir.out" "output directory does not exist"
hasnt "a missing output directory prints no traceback" "$WORK/nodir.out" "Traceback"
if "$HERE/crv2pdf.sh" --md "$FIX/marks.crv" "$WORK/one.md" "$WORK/two.md" > "$WORK/extra.out" 2>&1; then bad "an extra positional argument is refused"
else ok "an extra positional argument is refused"; fi
[ -e "$WORK/one.md" ] && bad "an extra positional argument writes nothing" || ok "an extra positional argument writes nothing"

mkdir -p "$WORK/unreadable"; cp "$FIX/marks.crv" "$WORK/unreadable/locked.crv"; chmod 000 "$WORK/unreadable/locked.crv"
if [ "$(id -u)" = "0" ]; then
  echo "  skip - unreadable input cannot be simulated as root"
else
  for be in "${backends[@]}"; do
    CARVE_RENDERER="$be" "$HERE/crv2pdf.sh" --html "$WORK/unreadable/locked.crv" "$WORK/locked.html" > "$WORK/locked.$be.out" 2>&1
    has   "$be: unreadable input is reported" "$WORK/locked.$be.out" "cannot read"
    hasnt "$be: unreadable input prints no stack trace" "$WORK/locked.$be.out" "    at "
  done
fi
chmod 600 "$WORK/unreadable/locked.crv"

# A renderer that fails mid-batch must fail the batch and leave no output behind.
printf '<?php exit(3);\n' > "$WORK/broken-autoload.php"
cp "$FIX/marks.crv" "$WORK/batch-a.crv"; cp "$FIX/marks.crv" "$WORK/batch-b.crv"
for fmt in html md; do
  rm -f "$WORK/out-$fmt"/*
  if CARVE_RENDERER=php CARVE_PHP_AUTOLOAD="$WORK/broken-autoload.php" \
      "$HERE/crv2pdf.sh" "--$fmt" --out-dir "$WORK/out-$fmt" "$WORK/batch-a.crv" "$WORK/batch-b.crv" >/dev/null 2>&1; then
    bad "batch --$fmt: a failing render fails the batch"
  else ok "batch --$fmt: a failing render fails the batch"; fi
  if ls "$WORK/out-$fmt"/batch-* >/dev/null 2>&1; then bad "batch --$fmt: a failing render writes no output"
  else ok "batch --$fmt: a failing render writes no output"; fi
done

# --- no absolute author paths anywhere in the tree ---------------------------
# These shipped once as resolver fallbacks: they leak the author's directory
# layout into the release tarball, and they mask a broken default resolution by
# succeeding on one machine only.
echo "== no absolute host paths =="
leaks="$(git -C "$HERE" grep -nIE '(/media/[a-z]+|/home/[a-z]+|/Users/[a-z]+)/' -- \
  ':!tests/*' ':!docs/*' ':!CHANGELOG.md' 2>/dev/null || true)"
if [ -z "$leaks" ]; then
  ok "no absolute host path is baked into the shipped files"
else
  bad "no absolute host path is baked into the shipped files"
  echo "$leaks" | sed 's/^/         /'
fi

# Browser suites render once per installed backend.
if [ "${CARVE_SKIP_BROWSER:-0}" != 1 ]; then
  for be in "${backends[@]}"; do
    echo "== browser suites: $be =="
    if ! CARVE_RENDERER="$be" python3 "$HERE/tests/styling.py"; then fail=$((fail+1)); fi
    for suite in styling-watch theme-snapshot panels listings fences resources print-content print-styles static-html; do
      if ! CARVE_RENDERER="$be" "$HERE/tests/$suite.sh"; then
        fail=$((fail+1))
      fi
    done
  done
fi

echo
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
