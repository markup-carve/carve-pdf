#!/usr/bin/env bash
#
# Print-style gate: the constructs a visual audit found broken on paper stay
# fixed. Each value is resolved by a browser, because each defect was one rule
# undoing another across the vendored carve-css and this repository's themes.
#
# Skips cleanly when Chrome or websocket-client is absent, and says so.
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$HERE/lib"
FIX="$HERE/tests/fixtures/print-styles.crv"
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

echo "== print styles: rendered page (computed style) =="
if ! have_chrome; then
  skipd "no Chrome binary - print styles are UNMEASURED"
elif ! python3 -c 'import websocket' 2>/dev/null; then
  skipd "no websocket-client - print styles are UNMEASURED"
else
  html="$WORK/print-styles.html"
  if ! "$HERE/crv2pdf.sh" "$FIX" "$html" --html >/dev/null 2>&1; then
    bad "could not render the fixture to HTML"
  elif ! python3 "$LIB/probe_cdp.py" "$html" "$HERE/tests/print-styles.js" > "$WORK/probe.json" 2>"$WORK/probe.err"; then
    bad "probe_cdp.py failed: $(tr -d '\n' < "$WORK/probe.err" | cut -c1-200)"
  else
    python3 - "$WORK/probe.json" > "$WORK/verdicts" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
out = []
def v(ok, name): out.append(("ok" if ok else "FAIL") + "\t" + name)

body_hrs = [h for h in d["hrs"] if not h["inEndnotes"]]
fonts = d["fonts"]
for kind in ("body", "paragraph", "heading"):
    v(fonts[kind] == fonts["expected"] and "Times" not in fonts[kind],
      f"{kind} uses the body font stack ({fonts[kind]})")
v(fonts["inline"] == fonts["block"], f"inline and block code use one mono stack ({fonts['inline']} vs {fonts['block']})")
v(d["longBreak"] == "auto" and d["shortBreak"] == "avoid", "long code splits while short code stays together")
palette = {
    "o-Table-Header": ("rgb(0, 92, 197)", "700", "normal"),
    "o-Table-Alignment": ("rgb(227, 98, 9)", "400", "normal"),
    "o-Table-Rowspan": ("rgb(111, 66, 193)", "700", "normal"),
    "o-Table-Colspan": ("rgb(111, 66, 193)", "700", "normal"),
    "p-Table": ("rgb(149, 157, 165)", "400", "normal"),
    "p-Table-Continuation": ("rgb(34, 134, 58)", "700", "normal"),
    "p-Caption": ("rgb(188, 76, 0)", "700", "normal"),
    "gu-Caption": ("rgb(87, 96, 106)", "400", "italic"),
}
for name, (color, weight, style) in palette.items():
    got = d["carveTokens"].get(name)
    v(got is not None and (got["color"], got["weight"], got["style"]) == (color, weight, style),
      f"carve fence {name} follows the syntax palette ({got})")
v(d["calloutIndent"] == "0px", f"a code callout badge stays inside its line ({d['calloutIndent']})")
v(d["definitionBreak"] == "avoid", "definition terms stay with their definitions")
v(d["tableBreak"] == "auto" and d["rowBreak"] == "avoid", "long tables split between whole rows")
v(d["headerWrap"] == {"overflowWrap": "break-word", "wordBreak": "normal", "hyphens": "auto"},
  f"table headings break at words when possible ({d['headerWrap']})")
for lead in d["leadIns"]:
    v(lead["found"] and lead["breakAfter"] == "avoid", f"lead-in stays with {lead['selector']} ({lead})")
if d["chartLibrary"]:
    v(d["chartCanvas"] > 0, "Chart.js draws inside its chart container")
else:
    out.append("SKIP\tChart.js is not installed - charts are UNMEASURED")
v('\\(not math\\)' in d["literalMath"] and 'katex' not in d["literalMath"], "literal math delimiters in prose stay literal")
v(d["diffMarkerIndent"] == "0px", f"a diff marker stays inside its line ({d['diffMarkerIndent']})")
note_hrs = [h for h in d["hrs"] if h["inEndnotes"]]
v(body_hrs and all(h["display"] != "none" for h in body_hrs), f"every thematic break prints ({body_hrs})")
v(note_hrs and all(h["display"] != "none" for h in note_hrs), f"the footnote separator prints ({note_hrs})")
v(d["headingBreak"] == "auto", f"a top-level heading does not start a page ({d['headingBreak']})")
pb = d["pageBreakHr"]
v(pb == {"breakBefore": "page", "border": "none", "height": "0px"},
  f"a page-break thematic break starts a page and draws no rule ({pb})")
v(d["ins"]["boxShadow"] == "none" and "underline" in d["ins"]["line"],
  f"an insertion is underlined without a box-shadow ({d['ins']})")
v(d["strikeColor"] == d["bodyColor"], f"a plain strikethrough keeps the body ink ({d['strikeColor']} vs {d['bodyColor']})")
v(d["abbrAfter"]["display"] == "inline-block", f"an abbreviation's expansion is not underlined with it ({d['abbrAfter']})")
v(d["nestedMarginBottom"] == "0px", f"a nested list adds no gap inside its item ({d['nestedMarginBottom']})")
v(d["lastCellBorderBottom"] not in ("0px", ""), f"a table's last row is closed ({d['lastCellBorderBottom']})")
f = d["figure"]
v(abs(f["leftGap"] - f["rightGap"]) <= 2, f"a figure's image is centred over its caption ({f})")
g = d["groupCaption"]
v(abs(g["width"] - g["groupWidth"]) <= 2 and g["align"] == "center", f"a figure group's caption spans and centres ({g})")
v(d["quotedPreStyle"] == "normal", f"code in a quote is not italic ({d['quotedPreStyle']})")
v(d["titleLabel"] == '"src/Header.php"', f"a fence header prints ({d['titleLabel']})")
for kind in ("tabs", "codeGroups"):
    panels = d[kind]
    v(len(panels) == 2, f"{kind}: 2 panels (saw {len(panels)})")
    for i, p in enumerate(panels, 1):
        v(p["marginTop"] == "0px", f"{kind} panel {i}: no gap above it ({p['marginTop']})")
        v(p["labelPaddingLeft"] not in ("0px", ""), f"{kind} panel {i}: label inset inside its band ({p['labelPaddingLeft']})")
typeset = [m for m in d["math"] if m["katex"]]
if typeset:
    for m in typeset:
        v(m["background"] in ("rgba(0, 0, 0, 0)", "transparent") and m["border"] == "0px",
          f"typeset math drops the TeX-source box ({m})")
else:
    out.append("SKIP\tno KaTeX - typeset math styling is UNMEASURED")
if d["diagramText"]:
    v(max(d["diagramText"]) <= d["bodySize"] + 1,
      f"diagram text stays at body size ({max(d['diagramText'])}px vs {d['bodySize']}px)")
else:
    out.append("SKIP\tno Mermaid - diagram text size is UNMEASURED")
v(d["bylineBreak"] == "avoid", f"the byline keeps with the content above it ({d['bylineBreak']})")
v(d["tocLinks"] > 0, f"a ::: toc marker is filled with links ({d['tocLinks']})")
g = d["taskGlyphs"]
states = {k: v for k, v in g.items() if k != "skipped task"}
v(len(set(states.values())) == len(states) == 7, f"each task state has its own glyph ({g})")
v(g.get("skipped task") == g.get("open task"), f"a [_] task is an open task ({g})")
v(d["calloutBadges"] == ['"1"', '"12"'], f"callout list badges show their numbers ({d['calloutBadges']})")
v(d["codeCallouts"] == ["1", "12"], f"callout markers stay in highlighted code ({d['codeCallouts']})")
opts = d["lineOptions"]
v(opts["numbers"] == ["42", "43"] and "42" not in opts["copiedText"] and opts["gutterContent"] == '"42"' and opts["gutterSelection"] == "none",
  f"line numbers are generated outside selectable code ({opts})")
v(opts["wrapRows"] > 1, f"a numbered line wraps inside its row ({opts['wrapRows']})")
v("linear-gradient" in opts["highlight"], "selected code row has a printed background")
v(opts["badgeSize"][0] == opts["badgeSize"][1] and opts["codeBadgeSize"][0] == opts["codeBadgeSize"][1],
  f"single-digit note badges are round ({opts})")
v(float(opts["twoDigitBadgeSize"][0][:-2]) >= float(opts["twoDigitBadgeSize"][1][:-2]),
  f"two-digit note badge is round or a pill ({opts['twoDigitBadgeSize']})")
v(not d["mathFenceInPre"] and d["mathFence"], "a math fence is display math, not a code block")
v(d["attributedMathFence"] == "DIV", f"a math fence with attributes keeps them and is display math ({d['attributedMathFence']})")
print("\n".join(out))
PY
    while IFS=$'\t' read -r verdict name; do
      [ -n "${name:-}" ] || continue
      case "$verdict" in ok) ok "$name" ;; SKIP) skipd "$name" ;; *) bad "$name" ;; esac
    done < "$WORK/verdicts"
  fi
fi

echo "print styles: passed $pass, failed $fail, skipped $skip"
[ "$fail" -eq 0 ]
