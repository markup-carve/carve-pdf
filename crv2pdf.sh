#!/usr/bin/env bash
#
# crv2pdf - render Carve (.crv) documents to PDF / HTML / Markdown / text.
#
# Usage, options and environment variables: show_help below (crv2pdf --help).
#
# Pipeline:  render.php / render.mjs (Carve -> HTML) | wrap.py (+ frontmatter + CSS)
#            | print_cdp.py (Chrome DevTools -> PDF with page numbers).
set -euo pipefail

# The one place carve-pdf's version is written. `crv2pdf.sh` is the only file
# `make install` puts on PATH, and the repo has no manifest to hold it instead.
# tests/test.sh asserts this against the newest released CHANGELOG heading, so
# a tag cut from the changelog cannot disagree with what --version prints.
CRV2PDF_VERSION="0.2.4"

# Resolve through symlinks so a `~/.local/bin/crv2pdf` symlink still finds lib/ + themes/.
SELF="${BASH_SOURCE[0]}"
if command -v readlink >/dev/null 2>&1; then
  SELF="$(readlink -f "$SELF" 2>/dev/null || echo "$SELF")"
fi
HERE="$(cd "$(dirname "$SELF")" && pwd)"
LIB="$HERE/lib"
THEMES="$HERE/themes"

# --- parse args -------------------------------------------------------------
FORMAT="pdf"
STATIC=0
WATCH=0
OUT_DIR=""
INCLUDE_ROOT=""
INC_ARGS=()
PRINT_ARGS=()
WRAP_ARGS=()
CSS_FILES=()
PLANTUML_JAR="${CARVE_PLANTUML_JAR:-}"
PLANTUML_SERVER="${CARVE_PLANTUML_SERVER:-}"
META_FILE=""
THEME=""
POS=()
usage() { echo "usage: crv2pdf <input.crv> [output] [--pdf|--html|--md|--txt] [--static[=vector|images] with --html] [--css FILE]... [--theme NAME|DIR] [--watch] [--out-dir DIR] [--include-root DIR] [--no-includes] [--allow-remote] [--link-base URL] [--plantuml-jar PATH|--plantuml-server URL] [--version] [--help]" >&2; exit 2; }
show_help() {
  cat <<'HELP'
crv2pdf - render Carve (.crv) documents to PDF, HTML, Markdown or plain text

Usage:
  crv2pdf <input.crv> [output] [options]
  crv2pdf <a.crv> <b.crv>... [--out-dir DIR] [options]    several inputs
  crv2pdf --watch <input.crv> [output] [options]          rebuild on change

Without an output name, the result is written next to the input.

Output format:
  --pdf                  paginated PDF (default)
  --html                 standalone styled HTML document
  --md                   Markdown
  --txt                  plain text
  --format FORMAT        the same choice by name: pdf, html, md or txt
  --static[=vector]      with --html: render in Chrome and remove scripts
  --static=images        the same, with formulas and diagrams as PNG images

Output and watching:
  --out-dir DIR          write the output files to DIR
  -w, --watch            rebuild when the input, an include or a style changes

Styling:
  --css FILE             add a stylesheet (repeatable)
  --theme NAME|DIR       use a bundled theme or a theme directory

Includes, images and links:
  --include-root DIR     directory that includes must stay in, also allowed for
                         images (default: the input's directory)
  --no-includes          leave {{ path }} directives as written
  --allow-remote         also fetch http(s) images for PDF and --static output
  --link-base URL        resolve relative links against URL

PlantUML (off by default):
  --plantuml-jar PATH    render PlantUML with a local jar
  --plantuml-server URL  send PlantUML source to a server

Other:
  -V, --version          print the version
  -h, --help             print this help
  --                     treat everything after it as file names

Required tools:
  Node.js 20.19+ or PHP 8.2+, with its Carve 0.2 engine
                         every format
  python3                --pdf, --html
  websocket-client (Python package)
                         --pdf, --html --static
  Chrome or Chromium     --pdf, --html --static

Optional tools:
  Pygments (Python package)
                         highlighted code
  KaTeX, Mermaid, Chart.js and other npm packages
                         math, diagrams and charts
  java                   --plantuml-jar
  inotifywait            faster --watch

Environment variables:
  CARVE_RENDERER         js, php or auto (default: auto, which tries js first)
  CARVE_JS               carve-js checkout, dist directory or dist/index.js
  CARVE_PHP_AUTOLOAD     Composer autoloader that provides carve-php
  CARVE_KATEX            KaTeX dist directory
  CARVE_MERMAID          full path of mermaid.min.js, for diagrams
  CARVE_CHART            full path of chart.umd.js, for charts
  CARVE_PLANTUML_JAR     default for --plantuml-jar
  CARVE_PLANTUML_SERVER  default for --plantuml-server
  CARVE_SMART_LOCALE     locale for smart quotes (default: en)
  CARVE_PDF_FOOTER       footer text with {page} and {pages}; empty disables it
  CHROME_BIN             Chrome or Chromium binary
  CARVE_CHROME_NO_SANDBOX=1
                         start Chrome without its sandbox

More: https://github.com/markup-carve/carve-pdf/blob/main/docs/guide.md
HELP
}
need_value() {  # need_value <flag> <remaining args...>
  [ $# -ge 2 ] || { echo "crv2pdf: $1 needs a value" >&2; usage; }
}
while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) show_help; exit 0 ;;
    --version|-V) echo "crv2pdf $CRV2PDF_VERSION"; exit 0 ;;
    --pdf|--html|--md|--txt) FORMAT="${1#--}" ;;
    --static|--static=vector) STATIC=1 ;;
    --static=images) STATIC=images ;;
    --static=*) echo "crv2pdf: unknown static mode: ${1#--static=}" >&2; usage ;;
    --format=*) FORMAT="${1#--format=}" ;;
    --format) need_value "$@"; FORMAT="$2"; shift ;;
    --watch|-w) WATCH=1 ;;
    --out-dir) need_value "$@"; OUT_DIR="$2"; shift ;;
    --out-dir=*) OUT_DIR="${1#--out-dir=}" ;;
    --include-root) need_value "$@"; INCLUDE_ROOT="$2"; INC_ARGS+=(--include-root "$2"); shift ;;
    --include-root=*) INCLUDE_ROOT="${1#--include-root=}"; INC_ARGS+=(--include-root "$INCLUDE_ROOT") ;;
    --no-includes) INC_ARGS+=(--no-includes) ;;
    --allow-remote) PRINT_ARGS+=(--allow-remote) ;;
    --css) need_value "$@"; CSS_FILES+=("$2"); shift ;;
    --css=*) CSS_FILES+=("${1#--css=}") ;;
    --theme) need_value "$@"; THEME="$2"; shift ;;
    --theme=*) THEME="${1#--theme=}" ;;
    --link-base) need_value "$@"; WRAP_ARGS+=(--link-base "$2"); shift ;;
    --link-base=*) WRAP_ARGS+=(--link-base "${1#--link-base=}") ;;
    --plantuml-jar) need_value "$@"; PLANTUML_JAR="$2"; PLANTUML_SERVER=""; shift ;;
    --plantuml-jar=*) PLANTUML_JAR="${1#--plantuml-jar=}"; PLANTUML_SERVER="" ;;
    --plantuml-server) need_value "$@"; PLANTUML_SERVER="$2"; PLANTUML_JAR=""; shift ;;
    --plantuml-server=*) PLANTUML_SERVER="${1#--plantuml-server=}"; PLANTUML_JAR="" ;;
    --) shift; POS+=("$@"); break ;;
    # An unknown flag used to become the output path (`--bogus` wrote a PDF named --bogus).
    -?*) echo "crv2pdf: unknown option: $1" >&2; usage ;;
    *) POS+=("$1") ;;
  esac
  shift
done
[ -z "$PLANTUML_JAR" ] || [ -z "$PLANTUML_SERVER" ] || { echo "crv2pdf: choose one of CARVE_PLANTUML_JAR and CARVE_PLANTUML_SERVER" >&2; exit 2; }

case "$FORMAT" in
  pdf|html|md|txt) ;;
  *) echo "crv2pdf: unknown format: $FORMAT (want pdf, html, md or txt)" >&2; usage ;;
esac
[ "$STATIC" = 0 ] || [ "$FORMAT" = html ] || { echo "crv2pdf: --static requires --html" >&2; usage; }
[ ${#POS[@]} -ge 1 ] || usage

# Resolve trusted styles once so a typo fails before any output is written.
for i in "${!CSS_FILES[@]}"; do
  [ -f "${CSS_FILES[$i]}" ] && [ -r "${CSS_FILES[$i]}" ] || { echo "crv2pdf: stylesheet not readable: ${CSS_FILES[$i]}" >&2; exit 2; }
  CSS_FILES[i]="$(realpath "${CSS_FILES[i]}")"
done
THEME_CSS="$THEMES/base.css"
THEME_CONFIG=""
if [ -n "$THEME" ]; then
  if [[ "$THEME" != */* ]] && [ -d "$THEMES/$THEME" ]; then theme_dir="$THEMES/$THEME"
  elif [ -d "$THEME" ]; then theme_dir="$THEME"
  else echo "crv2pdf: theme not found: $THEME" >&2; exit 2; fi
  [ -r "$theme_dir/theme.css" ] && [ -r "$theme_dir/theme.json" ] || { echo "crv2pdf: theme needs theme.css and theme.json: $theme_dir" >&2; exit 2; }
  THEME_CSS="$(realpath "$theme_dir/theme.css")"
  THEME_CONFIG="$(realpath "$theme_dir/theme.json")"
fi

# Fail before rendering, with the fix named, rather than mid-pipeline.
if [ "$FORMAT" = "html" ] || [ "$FORMAT" = "pdf" ]; then
  if ! command -v python3 >/dev/null 2>&1; then
    echo "crv2pdf: --$FORMAT needs python3, which is not on PATH (--md and --txt work without it)" >&2
    exit 1
  fi
  if { [ "$FORMAT" = "pdf" ] || [ "$STATIC" != 0 ]; } && ! python3 -c 'import websocket' 2>/dev/null; then
    local_format="--pdf"; [ "$STATIC" = 0 ] || local_format="--html --static"
    echo "crv2pdf: $local_format needs the websocket-client Python package: pip install websocket-client" >&2
    exit 1
  fi
  if [ "$STATIC" != 0 ] && ! { command -v "${CHROME_BIN:-google-chrome}" >/dev/null 2>&1 || command -v google-chrome-stable >/dev/null 2>&1 || command -v chromium >/dev/null 2>&1 || command -v chromium-browser >/dev/null 2>&1 || command -v chrome >/dev/null 2>&1; }; then
    echo "crv2pdf: --html --static needs Chrome/Chromium (set CHROME_BIN)" >&2
    exit 1
  fi
fi

# Batch mode iff --out-dir is set, or several positionals that ALL end in .crv
# (so `crv2pdf input.crv output.pdf` stays single-file - output.pdf isn't .crv -
# even when output.pdf already exists). Otherwise single-file, with an optional
# explicit output as the 2nd positional.
BATCH=0
if [ -n "$OUT_DIR" ]; then
  BATCH=1
elif [ ${#POS[@]} -gt 1 ]; then
  ALL_CRV=1
  for p in "${POS[@]}"; do case "$p" in *.crv) ;; *) ALL_CRV=0 ;; esac; done
  [ $ALL_CRV -eq 1 ] && BATCH=1
fi

INPUTS=("${POS[0]}")
[ "$BATCH" = "0" ] || [ "$WATCH" = "1" ] || INPUTS=("${POS[@]}")

if [ "$BATCH" = "0" ] && [ "$WATCH" = "0" ] && [ ${#POS[@]} -gt 2 ]; then
  echo "crv2pdf: too many arguments: one input and an optional output (several inputs must all be .crv)" >&2
  usage
fi

# --- pick a renderer backend ------------------------------------------------
# `auto` asks each backend whether it can actually resolve its Carve engine,
# rather than trusting that an interpreter on PATH means a working backend. A
# machine with php installed but no MarkupCarve\Carve autoloader used to be sent
# to the php backend and fail there, even with a working node engine present.
# An explicit CARVE_RENDERER is honored as given, so asking for a backend
# reports that backend's own error instead of quietly using the other one.
# With Carve 0.2, js comes first.
RENDERER="${CARVE_RENDERER:-auto}"
if [ "$RENDERER" = "auto" ]; then
  if command -v node >/dev/null 2>&1 && node "$LIB/render.mjs" --probe >/dev/null 2>&1; then
    RENDERER="js"
  elif command -v php >/dev/null 2>&1 && php "$LIB/render.php" --probe >/dev/null 2>&1; then
    RENDERER="php"
  else
    {
      echo "crv2pdf: no usable Carve renderer backend."
      if command -v php >/dev/null 2>&1; then
        echo "  php:  on PATH, but no autoloader provides MarkupCarve\\Carve"
      else
        echo "  php:  not on PATH"
      fi
      if command -v node >/dev/null 2>&1; then
        echo "  node: on PATH, but the @markup-carve/carve package was not found"
      else
        echo "  node: not on PATH"
      fi
      echo "Install one engine here, or anywhere the matching variable can point:"
      echo "  composer require markup-carve/carve-php:^0.2   # CARVE_PHP_AUTOLOAD=.../vendor/autoload.php"
      echo "  npm install @markup-carve/carve@^0.2           # CARVE_JS=.../dist/index.js"
    } >&2
    exit 1
  fi
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/crv2pdf.XXXXXX")"
STATIC_TEMP=""
trap 'if [ -n "$STATIC_TEMP" ]; then rm -f "$STATIC_TEMP"; fi; rm -rf "$WORK"' EXIT
export CARVE_PLANTUML_NOTE_FILE="$WORK/plantuml-note"

render_meta() {  # render_meta <in> -> the engine's frontmatter block on stdout
  case "$RENDERER" in
    php) php "$LIB/render.php" --meta "$1" ;;
    js)  node "$LIB/render.mjs" --meta "$1" ;;
  esac
}

render() {  # render() <in> <format> -> writes $WORK/frag and $WORK/deps
  local meta_args=(); [ -z "$META_FILE" ] || meta_args=(--frontmatter-json "$META_FILE")
  case "$RENDERER" in
    php) php "$LIB/render.php" --format "$2" --deps "$WORK/deps" ${INC_ARGS[@]+"${INC_ARGS[@]}"} ${meta_args[@]+"${meta_args[@]}"} "$1" > "$WORK/frag" ;;
    js)  node "$LIB/render.mjs" --format "$2" --deps "$WORK/deps" ${INC_ARGS[@]+"${INC_ARGS[@]}"} ${meta_args[@]+"${meta_args[@]}"} "$1" > "$WORK/frag" ;;
    *)   echo "crv2pdf: unknown CARVE_RENDERER '$RENDERER' (want php|js|auto)" >&2; exit 2 ;;
  esac
}

refuse_source_output() {  # refuse_source_output <output>: 2 for a Carve source, 1 for any other refusal
  local out="$1" path="$1" named="$1" source target hops=0
  # Every hop is checked by hand: `realpath` fails on a missing target on macOS.
  while :; do
    # The Python writers drop a trailing slash, so the checks must not be stopped by one.
    while [[ "$path" == */ || "$path" == */. ]]; do path="${path%.}"; path="${path%/}"; done
    [ "$path" = "$out" ] || named="$out -> $path"
    for source in "${INPUTS[@]}"; do
      if [ "$source" -ef "$path" ]; then echo "crv2pdf: output would overwrite the input: $out (name another output file)" >&2; return 1; fi
    done
    case "$path" in
      *.[cC][rR][vV]|*.[cC][aA][rR][vV][eE])
        echo "crv2pdf: output cannot be a Carve source file: $named (name another output file, or use --out-dir for several inputs)" >&2
        return 2 ;;
    esac
    if [ ! -d "$(dirname -- "$path")" ]; then echo "crv2pdf: output directory does not exist: $named" >&2; return 1; fi
    [ -L "$path" ] || break
    if [ "$hops" -ge 40 ] || ! target="$(readlink -- "$path")"; then echo "crv2pdf: cannot resolve the output link: $out" >&2; return 1; fi
    case "$target" in /*) ;; *) [[ "$path" != */* ]] || target="${path%/*}/$target" ;; esac
    path="$target"
    hops=$((hops + 1))
  done
  # `cp` writes through a hard link, and its other name may be a source. PDF and static HTML replace the file.
  if [ "$FORMAT" != pdf ] && [ "$STATIC" = 0 ] && [ -f "$out" ] &&
     [ "$(stat -Lc %h "$out" 2>/dev/null || stat -Lf %l "$out" 2>/dev/null)" != 1 ]; then
    echo "crv2pdf: output is a file with more than one name: $out (a hard link, name another output file)" >&2
    return 1
  fi
}

build_one() {  # build_one <input.crv> <output>
  local in="$1" out="$2"
  META_FILE=""
  if [ ! -f "$in" ]; then echo "crv2pdf: input not found: $in" >&2; return 1; fi
  if [ ! -r "$in" ]; then echo "crv2pdf: cannot read input: $in" >&2; return 1; fi
  if [ ! -d "$(dirname "$out")" ]; then echo "crv2pdf: output directory does not exist: $(dirname "$out")" >&2; return 1; fi
  # A trailing slash hides a file from the checks below, but publish_pdf.py resolves it away.
  case "$out" in */) echo "crv2pdf: output path is a directory: $out" >&2; return 1 ;; esac
  if [ -d "$out" ]; then echo "crv2pdf: output path is a directory: $out" >&2; return 1; fi
  refuse_source_output "$out" || return 1

  # Every step returns explicitly: batch mode calls this as `build_one ... || rc=1`,
  # and a function called in an `||` list runs with `set -e` switched off.
  if [ "$FORMAT" = "md" ] || [ "$FORMAT" = "txt" ]; then
    render "$in" "$FORMAT" || return 1
    cp "$WORK/frag" "$out" || return 1
    echo "$out ($RENDERER backend, $FORMAT)"
    return 0
  fi

  # An engine without --meta leaves the file empty; meta.py then finds the block itself.
  render_meta "$in" > "$WORK/fm.json" 2>/dev/null || : > "$WORK/fm.json"
  python3 "$LIB/meta.py" "$in" "$WORK/fm.json" > "$WORK/meta.json" || return 1
  META_FILE="$WORK/meta.json"
  render "$in" html || return 1
  if [ -n "$PLANTUML_JAR$PLANTUML_SERVER" ]; then
    local plantuml_args=(--renderer "$RENDERER")
    [ -z "$PLANTUML_JAR" ] || plantuml_args+=(--jar "$PLANTUML_JAR")
    [ -z "$PLANTUML_SERVER" ] || plantuml_args+=(--server "$PLANTUML_SERVER")
    python3 "$LIB/plantuml.py" "${plantuml_args[@]}" "$WORK/frag" "$WORK/plantuml-frag" || return 1
    mv "$WORK/plantuml-frag" "$WORK/frag" || return 1
  fi
  local srcdir; srcdir="$(cd "$(dirname "$in")" && pwd)"
  local project_root="$srcdir"
  [ -z "$INCLUDE_ROOT" ] || project_root="$(realpath "$INCLUDE_ROOT")"
  local project_css="$project_root/carve-pdf.css"
  local custom=()
  [ ! -f "$project_css" ] || [ -r "$project_css" ] || { echo "crv2pdf: project stylesheet not readable: $project_css" >&2; return 1; }
  [ ! -f "$project_css" ] || custom+=(--custom-css "$project_css")
  for cssfile in "${CSS_FILES[@]}"; do custom+=(--custom-css "$cssfile"); done
  local mode=(); [ "$FORMAT" = "pdf" ] && mode=(--print)
  local asset_base=(); [ "$FORMAT" != "html" ] || asset_base=(--asset-base "$out")
  local theme_args=(); [ -z "$THEME_CONFIG" ] || theme_args=(--theme-config "$THEME_CONFIG")
  CARVE_PLANTUML_CONFIGURED="$([ -n "$PLANTUML_JAR$PLANTUML_SERVER" ] && echo 1 || echo 0)" python3 "$LIB/wrap.py" ${mode[@]+"${mode[@]}"} ${WRAP_ARGS[@]+"${WRAP_ARGS[@]}"} \
    --footer-out "$WORK/footer" --header-out "$WORK/header" --css-deps-out "$WORK/css-deps" --source-name "$in" \
    ${asset_base[@]+"${asset_base[@]}"} ${theme_args[@]+"${theme_args[@]}"} ${custom[@]+"${custom[@]}"} \
    "$WORK/frag" "$WORK/meta.json" "$srcdir" "$WORK/doc.html" \
    "$THEMES/carve-css/tokens.css" "$THEMES/carve-css/core.css" \
    "$THEMES/carve-css/extensions.css" "$THEMES/carve-css/recipes.css" \
    "$THEME_CSS" "$THEMES/print.css" >/dev/null || return 1

  if [ "$FORMAT" = "html" ]; then
    if [ "$STATIC" != 0 ]; then
      local outdir; outdir="$(cd "$(dirname "$out")" && pwd)" || return 1
      STATIC_TEMP="$(mktemp "$outdir/.$(basename "$out").crv2pdf-static.XXXXXX.html")" || return 1
      cp "$WORK/doc.html" "$STATIC_TEMP" || { rm -f "$STATIC_TEMP"; STATIC_TEMP=""; return 1; }
      local allow=(--allow-dir "$srcdir")
      if [ -n "$INCLUDE_ROOT" ]; then allow+=(--allow-dir "$INCLUDE_ROOT"); fi
      while IFS= read -r cssdep; do
        [ -z "$cssdep" ] || allow+=(--allow-file "$cssdep")
      done < "$WORK/css-deps"
      allow+=(${PRINT_ARGS[@]+"${PRINT_ARGS[@]}"})
      local snapshot=(--snapshot); [ "$STATIC" != images ] || snapshot=(--snapshot-images)
      if ! python3 "$LIB/print_cdp.py" "${snapshot[@]}" "$STATIC_TEMP" "$out" "${allow[@]}" >/dev/null; then
        rm -f "$STATIC_TEMP"; STATIC_TEMP=""
        echo "crv2pdf: static HTML rendering failed: $out" >&2
        return 1
      fi
      rm -f "$STATIC_TEMP"; STATIC_TEMP=""
      echo "$out ($RENDERER backend, static html)"
    else
      cp "$WORK/doc.html" "$out" || return 1
      echo "$out ($RENDERER backend, html)"
    fi
    return 0
  fi

  # Images may come from the input's directory, or the include root when one is set.
  local allow=(--allow-dir "$srcdir")
  if [ -n "$INCLUDE_ROOT" ]; then allow+=(--allow-dir "$INCLUDE_ROOT"); fi
  while IFS= read -r cssdep; do
    [ -z "$cssdep" ] || allow+=(--allow-file "$cssdep")
  done < "$WORK/css-deps"
  allow+=(${PRINT_ARGS[@]+"${PRINT_ARGS[@]}"})
  local author; author="$(python3 -c 'import json,sys; a=json.load(open(sys.argv[1])).get("author"); fmt=lambda x: str(x).lower() if isinstance(x,bool) else str(x); print(", ".join(map(fmt,a)) if isinstance(a,list) and all(isinstance(x,(str,int,float,bool)) for x in a) else (fmt(a) if isinstance(a,(str,int,float,bool)) else ""))' "$WORK/meta.json")"
  if [ -n "$author" ]; then allow+=(--author "$author"); fi

  local footer; footer="$(cat "$WORK/footer")"
  local header; header="$(cat "$WORK/header")"
  # A zero printer exit is not proof that it wrote a PDF. Start with an empty
  # target so an earlier successful build cannot hide a failed rebuild.
  local printed="$WORK/printed.pdf"
  : > "$printed" || { echo "crv2pdf: cannot prepare PDF output: $out" >&2; return 1; }
  python3 "$LIB/print_cdp.py" "$WORK/doc.html" "$printed" "$footer" --header "$header" --css-margins "${allow[@]}" >/dev/null || {
    echo "crv2pdf: PDF printing failed: $out" >&2
    return 1
  }
  if [ "$(head -c 4 "$printed")" != '%PDF' ]; then
    echo "crv2pdf: printer did not write a PDF: $out" >&2
    return 1
  fi
  python3 "$LIB/publish_pdf.py" "$printed" "$out" || { echo "crv2pdf: cannot write PDF: $out" >&2; return 1; }
  echo "PDF: $out ($RENDERER backend)"
}

out_for() {  # out_for <input> -> derived output path
  local in="$1" base
  base="$(basename "$in")"; case "$base" in .*.*|?*.*) base="${base%.*}";; esac; base="$base.$FORMAT"
  if [ -n "$OUT_DIR" ]; then mkdir -p "$OUT_DIR"; echo "$OUT_DIR/$base";
  else echo "$(dirname "$in")/$base"; fi
}

# --- watch mode -------------------------------------------------------------
if [ "$WATCH" = "1" ]; then
  [ ${#POS[@]} -le 2 ] || { echo "crv2pdf: --watch takes one input (and an optional output)" >&2; exit 2; }
  # With --out-dir a second name is no output, and the derived output could replace it.
  if [ -n "$OUT_DIR" ] && [ ${#POS[@]} -eq 2 ]; then echo "crv2pdf: --watch takes one input" >&2; exit 2; fi
  # Without --watch, a second .crv is another input; here it would be overwritten.
  if [ ${#POS[@]} -eq 2 ]; then
    refused=0; refuse_source_output "${POS[1]}" || refused=$?
    if [ "$refused" != 0 ]; then case "${POS[1]}" in *.[cC][rR][vV]|*.[cC][aA][rR][vV][eE]) refused=2 ;; esac; fi
    if [ "$refused" = 2 ]; then echo "crv2pdf: --watch takes one input" >&2; fi
    [ "$refused" = 0 ] || exit "$refused"
  fi
  IN="${POS[0]}"
  OUT="$(out_for "$IN")"; [ -n "$OUT_DIR" ] || OUT="${POS[1]:-$OUT}"
  build_one "$IN" "$OUT" || exit 1
  echo "[watch] $IN -> $OUT (Ctrl-C to stop)"
  # The renderers resolve includes from the input's real path, so watch that.
  in_real="$(readlink -f "$IN" 2>/dev/null || echo "$IN")"
  dir="$(cd "$(dirname "$in_real")" && pwd -P)"; base="$(basename "$in_real")"
  # Dependencies are written relative to the include root.
  root="$dir"
  if [ -n "$INCLUDE_ROOT" ]; then root="$(cd "$INCLUDE_ROOT" 2>/dev/null && pwd -P || echo "$dir")"; fi

  watched_files() {  # the input plus every file the last render read
    echo "$dir/$base"
    [ -f "$WORK/deps" ] && while IFS= read -r d; do echo "$root/$d"; done < "$WORK/deps"
    echo "$THEME_CSS"
    [ -z "$THEME_CONFIG" ] || echo "$THEME_CONFIG"
    echo "$root/carve-pdf.css"
    for cssfile in "${CSS_FILES[@]}"; do echo "$cssfile"; done
    [ ! -f "$WORK/css-deps" ] || cat "$WORK/css-deps"
    return 0
  }

  mtime() {  # nanosecond precision where available; include size for quick saves
    stat -c '%y:%s' "$1" 2>/dev/null || stat -f '%m:%z' "$1" 2>/dev/null || echo 0
  }
  signature() { watched_files | while IFS= read -r f; do echo "$f $(mtime "$f")"; done; }

  rebuild_until_stable() {
    local before after
    before="$(signature)"
    while true; do
      echo "[rebuild $(date +%T)]"
      build_one "$IN" "$OUT" || { echo "crv2pdf: watch rebuild failed: $OUT" >&2; exit 1; }
      after="$(signature)"
      last_sig="$after"
      [ "$after" = "$before" ] && break
      before="$after"
    done
  }

  if command -v inotifywait >/dev/null 2>&1; then
    # Rebuild the watch set after every event so newly imported CSS is watched.
    last_sig="$(signature)"
    while true; do
      if [ "$(signature)" != "$last_sig" ]; then
        rebuild_until_stable
        continue
      fi
      mapfile -t watch_dirs < <(
        { echo "$dir"; echo "$root"; watched_files | while IFS= read -r file; do dirname "$file"; done; } |
          while IFS= read -r candidate; do [ ! -d "$candidate" ] || realpath "$candidate"; done | sort -u
      )
      if f="$(inotifywait -t 1 -q -e close_write,moved_to,create,delete,moved_from --format '%w%f' "${watch_dirs[@]}")"; then
        :
      elif [ "$?" -eq 2 ]; then
        continue
      else
        echo "crv2pdf: file watcher stopped" >&2
        exit 1
      fi
      if watched_files | grep -qxF -- "$f"; then
        rebuild_until_stable
      fi
    done
  else
    # portable fallback: 1s mtime poll
    last="$(signature)"
    while true; do
      sleep 1
      now="$(signature)"
      if [ "$now" != "$last" ]; then
        echo "[rebuild $(date +%T)]"; build_one "$IN" "$OUT" || { echo "crv2pdf: watch rebuild failed: $OUT" >&2; exit 1; }
        last="$(signature)"
      fi
    done
  fi
  exit 0
fi

# --- batch mode -------------------------------------------------------------
if [ "$BATCH" = "1" ]; then
  if [ -n "$OUT_DIR" ]; then
    seen_names=(); seen_inputs=()
    for in in "${POS[@]}"; do
      name="$(basename "$in")"; case "$name" in .*.*|?*.*) name="${name%.*}";; esac; name="$name.$FORMAT"
      for i in "${!seen_names[@]}"; do
        if [ "${seen_names[$i]}" = "$name" ]; then
          echo "crv2pdf: output collision: ${seen_inputs[$i]} and $in both write $OUT_DIR/$name" >&2
          exit 2
        fi
      done
      seen_names+=("$name"); seen_inputs+=("$in")
    done
  fi
  rc=0
  for in in "${POS[@]}"; do
    build_one "$in" "$(out_for "$in")" || rc=1
  done
  exit $rc
fi

# --- single-file mode -------------------------------------------------------
IN="${POS[0]}"
OUT="${POS[1]:-$(out_for "$IN")}"
build_one "$IN" "$OUT"
