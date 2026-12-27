#!/usr/bin/env python3
"""Assemble a print-ready HTML document from a Carve HTML fragment + metadata.

Usage: wrap.py [--print] [--link-base URL] [--asset-base FILE] [--source-name FILE] [--theme-config FILE]
               [--custom-css FILE]... <fragment.html> <meta.json> <base_dir> <out.html> <css...>

<meta.json> is the frontmatter as JSON (produced by meta.py).
<base_dir> is the source .crv's directory. The document gets no <base>: with
--print (the intermediate Chrome prints) relative image paths are resolved
against <base_dir> and print_cdp.py decides what may load; without it (the
--html output) they stay relative to where the HTML is written.
--link-base resolves relative links against a URL. Without it they stay as
written in HTML and print as plain text in a PDF, where they could only point
into the build machine's filesystem.
Recognized keys: title, description, author, date, kicker, tags, lang.
Each CSS file is inlined into its own <style> block so imports remain valid.
"""
import base64
import html
import json
import os
import re
import sys
from pathlib import Path
from urllib.parse import quote as url_quote, unquote, urljoin, urlsplit

# assets.py owns where the optional client libraries live, so `make check`
# reports on the same paths the renderer reads rather than its own copy of them.
import assets
import locale_labels

USAGE = "usage: wrap.py [--print] [--link-base URL] [--asset-base FILE] [--source-name FILE] [--theme-config FILE] [--custom-css FILE]... <fragment.html> <meta.json> <base_dir> <out.html> <css...>"
PRINT = False
LINK_BASE = None
THEME_CONFIG = None
FOOTER_OUT = None
HEADER_OUT = None
CUSTOM_CSS = []
CSS_DEPS_OUT = None
ASSET_BASE = None
SOURCE_NAME = None
positional = []
argv = sys.argv[1:]
while argv:
    arg = argv.pop(0)
    if arg == "--print":
        PRINT = True
    elif arg == "--link-base":
        LINK_BASE = argv.pop(0) if argv else sys.exit(USAGE)
    elif arg.startswith("--link-base="):
        LINK_BASE = arg[len("--link-base="):]
    elif arg == "--theme-config":
        THEME_CONFIG = Path(argv.pop(0)) if argv else sys.exit(USAGE)
    elif arg == "--footer-out":
        FOOTER_OUT = Path(argv.pop(0)) if argv else sys.exit(USAGE)
    elif arg == "--header-out":
        HEADER_OUT = Path(argv.pop(0)) if argv else sys.exit(USAGE)
    elif arg == "--custom-css":
        CUSTOM_CSS.append(Path(argv.pop(0))) if argv else sys.exit(USAGE)
    elif arg == "--css-deps-out":
        CSS_DEPS_OUT = Path(argv.pop(0)) if argv else sys.exit(USAGE)
    elif arg == "--source-name":
        SOURCE_NAME = Path(argv.pop(0)).stem if argv else sys.exit(USAGE)
    elif arg == "--asset-base":
        ASSET_BASE = Path(argv.pop(0)) if argv else sys.exit(USAGE)
    else:
        positional.append(arg)
if len(positional) < 4:
    sys.exit(USAGE)

frag_path, meta_path, base_dir, out_path = map(Path, positional[:4])
css_paths = [Path(p) for p in positional[4:]]
base_dir = base_dir.resolve()
asset_base_dir = (ASSET_BASE or out_path).resolve().parent

fragment = frag_path.read_text(encoding="utf-8")
if os.environ.get("CARVE_PLANTUML_CONFIGURED") != "1" and re.search(r'<code\b[^>]*(?<![\w:-])class="[^"]*language-(?:plantuml|puml)\b', fragment):
    sys.stderr.write("wrap.py: plantuml/puml left unrendered: pass --plantuml-jar PATH or --plantuml-server URL\n")
# Reveal all disclosure widgets (details + spoilers) in print - there is no
# click to open a PDF. Adds `open` to any <details> that lacks it.
fragment = re.sub(r"<details(?![^>]*\bopen\b)", "<details open", fragment)


# Fence names an older Pygments does not know, mapped to the nearest lexer it
# has. Only consulted when the name itself fails, so a native lexer wins.
LEXER_FALLBACKS = {
    "yml": "yaml",
    "jsonc": "json",
    "json5": "javascript",
    "jsonl": "json",
    "tsx": "jsx",
    "vb": "vbnet",
    "env": "bash",
    "dotenv": "bash",
    "svg": "xml",
    "patch": "diff",
    "vue": "html",
    "svelte": "html",
    "astro": "html",
    "latte": "html",
    "hbs": "handlebars",
    "mustache": "handlebars",
    "gql": "graphql",
    "neon": "yaml",
}

# Fence names that say "no language"; they get no label.
DIAGRAM_FENCES = {"mermaid", "chart", "dot", "graphviz", "wavedrom", "abc", "vega-lite", "d2", "plantuml", "puml"}
UNLABELED_FENCES = {"", "text", "txt", "plain", "plaintext", "none", *DIAGRAM_FENCES}

FENCE_BLOCK = re.compile(r"<pre(?P<pre>[^>]*)><code(?P<code>[^>]*)>(?P<body>.*?)</code></pre>", re.DOTALL)


def fence_language(code_attrs: str) -> str:
    classes = re.search(r'class="([^"]*)"', code_attrs)
    if not classes:
        return ""
    return next((name[9:] for name in classes.group(1).split() if name.startswith("language-")), "")


def label_fences(fragment_html: str) -> str:
    """Carry each fence's language onto its <pre> as `data-lang` for the label."""

    def replace(match):
        pre_attrs = match.group("pre")
        language = fence_language(match.group("code"))
        if language.lower() in UNLABELED_FENCES or "data-lang=" in pre_attrs:
            return match.group(0)
        label = html.escape(language, quote=True)
        return f'<pre{pre_attrs} data-lang="{label}"><code{match.group("code")}>{match.group("body")}</code></pre>'

    return FENCE_BLOCK.sub(replace, fragment_html)


DIFF_MARKER = re.compile(r"^[+\- ]")


def pre_classes(pre_attrs: str) -> list:
    found = re.search(r'class="([^"]*)"', pre_attrs)
    return found.group(1).split() if found else []


def with_class(attrs: str, name: str) -> str:
    found = re.search(r'class="([^"]*)"', attrs)
    if not found:
        return f'{attrs} class="{name}"'
    names = found.group(1).split()
    if name not in names:
        names.append(name)
    return attrs[:found.start(1)] + " ".join(names) + attrs[found.end(1):]


def render_diff(source: str, highlight_block) -> str:
    """Per-line `{.diff}` presentation, the shape of carve-grammars' renderLanguageDiff.

    The marker-stripped lines are highlighted as ONE block so a comment, string
    or `<?php` opened on one line still colors the next; Pygments closes and
    reopens its spans at every newline, so the result splits back into lines.
    """
    lines = source[:-1].split("\n") if source.endswith("\n") else source.split("\n")
    markers = [line[0] if DIFF_MARKER.match(line) else "" for line in lines]
    bodies = [line[1:] if marker else line for line, marker in zip(lines, markers)]
    rendered = highlight_block("\n".join(bodies)).split("\n")
    if len(rendered) != len(lines):
        # A marker on the wrong line is worse than no color.
        rendered = [html.escape(body) for body in bodies]
    out = []
    for marker, body in zip(markers, rendered):
        line_class = {"+": "line diff add", "-": "line diff remove"}.get(marker, "line")
        marker_span = f'<span class="diff-marker">{html.escape(marker)}</span>' if marker else ""
        indent = len(marker) + leading_columns(re.sub(r"<[^>]*>", "", body))
        out.append(f'<span class="{line_class}" style="--indent:{indent}">{marker_span}{body}</span>')
    return "\n".join(out)


def leading_columns(line: str) -> int:
    return sum(4 if char == "\t" else 1 for char in re.match(r"[ \t]*", line).group())


def wrap_lines(rendered: str, source: str) -> str:
    lines = rendered.split("\n")
    original = source.split("\n")
    if original and original[-1] == "":
        original.pop()
    if lines and lines[-1] == "" and len(lines) > len(original):
        lines.pop()
    if len(lines) != len(original):
        return rendered.rstrip("\n")
    # The newline sits inside the block span: copied code keeps its lines, and no blank row renders.
    last = len(lines) - 1
    return "".join(f'<span class="line" style="--indent:{leading_columns(raw)}">{line}{"" if at == last else chr(10)}</span>'
                   for at, (raw, line) in enumerate(zip(original, lines)))


# A code callout is the engine's only markup inside a fence body, always last on its line.
CALLOUT = re.compile(r'<b class="callout" data-callout="\d+">\d+</b>[ \t]*$')


def split_callouts(body: str):
    """Fence body without its callout markers, and the marker for each line."""
    lines = body.split("\n")
    markers = [m.group(0).rstrip() if (m := CALLOUT.search(line)) else "" for line in lines]
    plain = [CALLOUT.sub("", line) if marker else line for line, marker in zip(lines, markers)]
    return "\n".join(plain), markers


def restore_callouts(rendered: str, markers: list, is_diff: bool) -> str:
    lines = rendered.split("\n")
    while len(markers) > len(lines) and not markers[-1]:
        markers = markers[:-1]
    # Highlighting drops trailing empty lines, and a marker-only line is one once
    # its marker is out; nothing else can be missing, so the slots come back empty.
    lines += [""] * (len(markers) - len(lines))
    if len(lines) != len(markers):
        return rendered
    out = []
    for line, marker in zip(lines, markers):
        if marker and is_diff and line.endswith("</span>"):
            line = line[:-len("</span>")] + marker + "</span>"
        elif marker:
            line += marker
        out.append(line)
    return "\n".join(out)


def code_line_options(rendered: str, pre_attrs: str, source: str):
    numbers = "line-numbers" in pre_classes(pre_attrs)
    found = re.search(r'\bdata-highlight="([^"]*)"', pre_attrs)
    if not numbers and not found:
        return rendered, pre_attrs
    count = len(source.splitlines())
    start_match = re.search(r'\bdata-line-start="([^"]*)"', pre_attrs)
    start_text = html.unescape(start_match.group(1)) if start_match else ""
    def positive(text):
        if not re.fullmatch(r"[1-9][0-9]*", text):
            return None
        try:
            return int(text)
        except ValueError:
            return None

    start = positive(start_text) or 1
    selected = set()
    if found:
        for part in html.unescape(found.group(1)).split(","):
            if re.fullmatch(r"[1-9][0-9]*", part):
                number = positive(part)
                if number is not None and number <= count:
                    selected.add(number)
            elif (range_match := re.fullmatch(r"([1-9][0-9]*)-([1-9][0-9]*)", part)):
                first, last = (positive(value) for value in range_match.groups())
                if first is not None and last is not None and first <= last and first <= count:
                    selected.update(range(first, min(last, count) + 1))
    line = 0

    def decorate(match):
        nonlocal line
        line += 1
        tag = match.group(0)
        if line in selected:
            tag = tag.replace('class="line', 'class="line code-highlight', 1)
        if numbers:
            tag = tag[:-1] + f' data-line-number="{start + line - 1}">'
        return tag

    rendered = re.sub(r'<span class="line(?: [^"]*)?" style="--indent:[^"]*">', decorate, rendered)
    if numbers:
        gutter = len(str(start + max(count - 1, 0))) + 1
        style = re.search(r'\bstyle="([^"]*)"', pre_attrs)
        if style:
            pre_attrs = pre_attrs[:style.end(1)] + f';--line-gutter:{gutter}ch' + pre_attrs[style.end(1):]
        else:
            pre_attrs += f' style="--line-gutter:{gutter}ch"'
    return rendered, pre_attrs


def highlight_code(fragment_html: str) -> str:
    """Highlight named fences statically so HTML and PDF need no client JS.

    A `{.diff}` fence is highlighted line by line with its marker stripped, as
    the carve-grammars diff helper does, so `- old()` tokenizes as `old()`.
    """
    try:
        from pygments import highlight
        from pygments.formatters import HtmlFormatter
        from pygments.lexers import get_lexer_by_name
        from pygments.util import ClassNotFound
        from carve_lexer import CarveLexer, CsvLexer, TsvLexer
        from blade_lexer import BladeLexer
    except ImportError:
        if re.search(r'<code[^>]*class="[^"]*language-', fragment_html):
            sys.stderr.write("wrap.py: Pygments not found; leaving code fences unhighlighted\n")
        highlight = None

    def lexer_for(language: str, source: str):
        name = language.lower()
        if highlight is None or not name or name in DIAGRAM_FENCES:
            return None
        # stripnl=False keeps leading blank lines, which a `{.diff}` pairs with markers.
        if name in ("carve", "crv"):
            return CarveLexer(stripnl=False)
        if name == "blade":
            return BladeLexer(stripnl=False)
        if name == "csv":
            return CsvLexer(stripnl=False)
        if name == "tsv":
            return TsvLexer(stripnl=False)
        # Pygments reads PHP only after an opening tag; a snippet without one
        # would come out as unhighlighted HTML text.
        options = {"startinline": True} if name == "php" and "<?" not in source else {}
        try:
            return get_lexer_by_name(name, stripnl=False, **options)
        except ClassNotFound:
            fallbacks = [LEXER_FALLBACKS[name]] if name in LEXER_FALLBACKS else []
            if name == "tsx":
                fallbacks.append("typescript")
            for fallback in fallbacks:
                try:
                    return get_lexer_by_name(fallback, stripnl=False)
                except ClassNotFound:
                    continue
            return None

    def replace(match):
        pre_attrs, code_attrs = match.group("pre"), match.group("code")
        body, callouts = split_callouts(match.group("body"))
        source = html.unescape(body)
        language = fence_language(code_attrs)
        if language.lower() in DIAGRAM_FENCES:
            return match.group(0)
        lexer = lexer_for(language, source)
        is_diff = "diff" in pre_classes(pre_attrs)
        if lexer is None:
            highlight_block = html.escape
        else:
            formatter = HtmlFormatter(nowrap=True, classprefix="tok-")
            code_attrs = with_class(code_attrs, "syntax-highlighted")

            def highlight_block(text):
                # Pygments appends a newline only when one is missing, so add it
                # ourselves and strip exactly that one: a trailing blank line in
                # the source keeps its place.
                return highlight(text + "\n", lexer, formatter)[:-1]

        if is_diff:
            pre_attrs = with_class(pre_attrs, "has-diff")
            rendered = render_diff(source, highlight_block)
        else:
            rendered = highlight_block(source)
        if any(callouts):
            rendered = restore_callouts(rendered, callouts, is_diff)
        if is_diff:
            rendered = re.sub(r'</span>\n(?=<span class="line)', '\n</span>', rendered)
        else:
            rendered = wrap_lines(rendered, source)
        rendered, pre_attrs = code_line_options(rendered, pre_attrs, source)
        if len(source.splitlines()) > 15:
            pre_attrs = with_class(pre_attrs, "carve-long")
        return f"<pre{pre_attrs}><code{code_attrs}>{rendered}</code></pre>"

    return FENCE_BLOCK.sub(replace, fragment_html)


def _is_relative(url: str) -> bool:
    """A path reference: no scheme, not protocol-relative, not a fragment."""
    if url == "" or url.startswith(("#", "//")):
        return False
    return urlsplit(url).scheme == ""


IMG_SRC = re.compile(r'(<img\b[^>]*?\bsrc=")([^"]*)(")')
IMG_SRCSET = re.compile(r'(<img\b[^>]*?\bsrcset=")([^"]*)(")')
SRCSET_CANDIDATE = re.compile(r"[\s,]*(?P<url>[^\s,][^\s]*?)(?=,*(?:\s|$))(?P<desc>[^,]*)?")
A_HREF = re.compile(r'<a\b(?P<attrs>[^>]*?)\bhref="(?P<url>[^"]*)"(?P<rest>[^>]*)>')


def file_url(url: str) -> str:
    """A relative URL as a file: URL; an SVG view lives in the query or fragment."""
    parsed = urlsplit(url)
    resolved = (base_dir / unquote(parsed.path)).as_uri()
    if parsed.query:
        resolved += "?" + parsed.query
    if parsed.fragment:
        resolved += "#" + parsed.fragment
    return resolved


def rewrite_images(fragment_html: str) -> str:
    """For printing, point relative images at the source directory.

    A path-absolute src stays a filesystem path; print_cdp.py refuses whatever
    lands outside the allowed directories either way.
    """

    def replace(match):
        url = html.unescape(match.group(2))
        if not _is_relative(url) or url.startswith("/"):
            return match.group(0)
        return match.group(1) + html.escape(file_url(url), quote=True) + match.group(3)

    def replace_set(match):
        value = html.unescape(match.group(2))
        out, pos = [], 0
        # The HTML srcset grammar: a URL is a run of non-space characters (it may
        # hold commas, as a data: URL does), trailing commas end a bare candidate,
        # and a descriptor runs to the next comma.
        for m in SRCSET_CANDIDATE.finditer(value):
            url, descriptor = m.group("url"), m.group("desc") or ""
            if _is_relative(url) and not url.startswith("/"):
                url = file_url(url)
            out.append(value[pos:m.start("url")] + url + descriptor)
            pos = m.end("desc") if m.group("desc") is not None else m.end("url")
        out.append(value[pos:])
        return match.group(1) + html.escape("".join(out), quote=True) + match.group(3)

    return IMG_SRCSET.sub(replace_set, IMG_SRC.sub(replace, fragment_html))


dropped_links = 0


def rewrite_links(fragment_html: str) -> str:
    def replace(match):
        global dropped_links
        url = html.unescape(match.group("url"))
        if url.startswith("//") and (PRINT or LINK_BASE):
            # A PDF has no scheme to inherit; the temporary page's would be file:.
            joined = urljoin(LINK_BASE, url) if LINK_BASE else "https:" + url
            if urlsplit(joined).scheme not in ("http", "https"):
                joined = "https:" + url
            target = html.escape(joined, quote=True)
            return f'<a{match.group("attrs")}href="{target}"{match.group("rest")}>'
        if PRINT and url == "":
            # Safe mode empties an unsafe href; Chrome would print the temporary page's URL.
            return f'<a{match.group("attrs")}{match.group("rest").lstrip()}>'
        if not _is_relative(url):
            return match.group(0)
        if LINK_BASE:
            target = html.escape(urljoin(LINK_BASE, url), quote=True)
            return f'<a{match.group("attrs")}href="{target}"{match.group("rest")}>'
        if not PRINT:
            return match.group(0)
        # A PDF resolves it into the build machine's filesystem; keep the text.
        dropped_links += 1
        return f'<a{match.group("attrs")}data-href="{match.group("url")}"{match.group("rest")}>'

    return A_HREF.sub(replace, fragment_html)


fragment = rewrite_links(fragment)
if PRINT:
    fragment = rewrite_images(fragment)
if dropped_links:
    sys.stderr.write(
        f"wrap.py: {dropped_links} relative link(s) print as plain text; "
        "pass --link-base URL to keep them as links\n"
    )


OL_PAREN = re.compile(r'<ol\b(?=[^>]*\bdata-delim="\)")[^>]*>')
PAREN_STYLES = {"a": "lower-alpha", "A": "upper-alpha", "i": "lower-roman", "I": "upper-roman"}


def mark_paren_lists(fragment_html: str) -> str:
    """Name the counter style of a lettered or roman `a)` list in a class.

    carve-css tells `type="a"` from `type="A"` with the `s` selector flag,
    which Chrome does not support, so print.css keys on this class instead.
    """

    def replace(match):
        tag = match.group(0)
        kind = re.search(r'\btype="([aAiI])"', tag)
        if not kind:
            return tag
        return with_class(tag[:-1], "carve-delim-" + PAREN_STYLES[kind.group(1)]) + ">"

    return OL_PAREN.sub(replace, fragment_html)


fragment = mark_paren_lists(fragment)


# A captioned listing carries its attributes on the figure; its line options still
# describe the code, so copy only those options to the pre used by the highlighter.
CODE_FIGURE = re.compile(r'(<figure\b(?P<figure>[^>]*)>\s*)<pre\b(?P<pre>[^>]*)>')
def figure_code_options(match):
    figure_attrs, pre_attrs = match.group("figure"), match.group("pre")
    for name in ("diff", "line-numbers"):
        if name in pre_classes(figure_attrs):
            pre_attrs = with_class(pre_attrs, name)
    for name in ("data-line-start", "data-highlight"):
        found = re.search(r'\b' + name + r'="([^"]*)"', figure_attrs)
        if found and not re.search(r'\b' + name + r'=', pre_attrs):
            pre_attrs += f' {name}="{found.group(1)}"'
    return f'{match.group(1)}<pre{pre_attrs}>'
fragment = CODE_FIGURE.sub(figure_code_options, fragment)
fragment = label_fences(highlight_code(fragment))
fragment = re.sub(r'<figure\b[^>]*>.*?</figure>',
                  lambda m: re.sub(r'^<figure\b[^>]*', lambda tag: with_class(tag.group(), "carve-long-listing"), m.group())
                  if re.search(r'<pre\b[^>]*\bcarve-long\b', m.group()) else m.group(),
                  fragment, flags=re.DOTALL)
try:
    meta = json.loads(meta_path.read_text(encoding="utf-8") or "{}")
except Exception:
    meta = {}
if not isinstance(meta, dict):
    meta = {}


def scalar_text(value):
    return str(value).lower() if isinstance(value, bool) else str(value)


def metadata_text(key):
    value = meta.get(key)
    if value is None:
        print(f"wrap.py: warning: ignoring {key}: expected scalar values", file=sys.stderr)
        return None
    if isinstance(value, list):
        if all(isinstance(item, (str, int, float, bool)) for item in value):
            value = ", ".join(scalar_text(item) for item in value)
        else:
            print(f"wrap.py: warning: ignoring {key}: expected scalar values", file=sys.stderr)
            return None
    elif not isinstance(value, (str, int, float, bool)):
        print(f"wrap.py: warning: ignoring {key}: expected scalar values", file=sys.stderr)
        return None
    return scalar_text(value)


for key in ("title", "author", "date", "kicker", "tags", "footer", "description"):
    if key in meta:
        value = metadata_text(key)
        if value is None:
            del meta[key]
        else:
            meta[key] = value


CSS_DEPENDENCIES = set()
CSS_RESOURCES = set()


def css_unescape(value: str) -> str:
    """Decode CSS escapes in a URL before interpreting it as a path."""
    out = []
    i = 0
    while i < len(value):
        if value[i] != "\\" or i + 1 == len(value):
            out.append(value[i])
            i += 1
            continue
        i += 1
        if value[i] in "\r\n\f":
            i += 2 if value[i:i + 2] == "\r\n" else 1
        elif value[i] in "0123456789abcdefABCDEF":
            end = i
            while end < len(value) and end - i < 6 and value[end] in "0123456789abcdefABCDEF":
                end += 1
            codepoint = int(value[i:end], 16)
            out.append(chr(codepoint) if 0 < codepoint <= 0x10ffff and not 0xd800 <= codepoint <= 0xdfff else "\ufffd")
            i = end
            if i < len(value) and value[i].isspace():
                i += 2 if value[i:i + 2] == "\r\n" else 1
        else:
            char = value[i]
            out.append(f"%{ord(char):02X}" if char in "?#:" else char)
            i += 1
    return "".join(out)


def local_target(path: Path, raw: str):
    decoded = css_unescape(raw.strip())
    parsed = urlsplit(decoded)
    if not decoded or parsed.scheme or decoded.startswith(("/", "#", "//")):
        return None, parsed
    return (path.resolve().parent / unquote(parsed.path)).resolve(), parsed


def css_string_end(source: str, at: int) -> int:
    quote = source[at]
    at += 1
    while at < len(source):
        if source[at] == "\\":
            at += 2
        elif source[at] == quote:
            return at + 1
        else:
            at += 1
    return len(source)


def css_url_token(source: str, at: int):
    """Return the path span, value and token end for a CSS url() token."""
    start = at + 4
    while start < len(source) and source[start].isspace():
        start += 1
    quote = source[start:start + 1]
    if quote in ("'", '"'):
        end = css_string_end(source, start)
        value_start, value_end = start + 1, end - 1
        close = end
        while close < len(source) and source[close].isspace():
            close += 1
    else:
        close = start
        while close < len(source):
            if source[close] == "\\":
                close += 2
            elif source[close] == ")":
                break
            else:
                close += 1
        if close >= len(source):
            close = -1
        value_start = start
        value_end = close if close >= 0 else len(source)
        while value_end > value_start and source[value_end - 1].isspace():
            value_end -= 1
    if close < 0 or close >= len(source) or source[close] != ")":
        return None
    return value_start, value_end, source[value_start:value_end], close + 1


def css_resource_tokens(source: str):
    """Yield import and URL paths without touching quoted text or comments."""
    i = 0
    while i < len(source):
        if source.startswith("/*", i):
            end = source.find("*/", i + 2)
            i = len(source) if end < 0 else end + 2
        elif source[i] in "\"'":
            i = css_string_end(source, i)
        elif source[i:i + 7].lower() == "@import" and (i + 7 == len(source) or not source[i + 7].isalnum()):
            start = i + 7
            while start < len(source):
                if source[start].isspace():
                    start += 1
                elif source.startswith("/*", start):
                    end = source.find("*/", start + 2)
                    if end < 0:
                        break
                    start = end + 2
                else:
                    break
            if start < len(source) and source[start] in "\"'":
                end = css_string_end(source, start)
                yield "import", start + 1, end - 1, source[start + 1:end - 1]
                i = end
            elif source[start:start + 4].lower() == "url(":
                token = css_url_token(source, start)
                if token:
                    yield "import", *token[:3]
                    i = token[3]
                else:
                    i += 1
            else:
                i += 1
        elif source[i:i + 4].lower() == "url(" and (i == 0 or not (source[i - 1].isalnum() or source[i - 1] in "_-")):
            token = css_url_token(source, i)
            if token:
                yield "url", *token[:3]
                i = token[3]
            else:
                i += 1
        else:
            i += 1


def css_dependencies(path: Path):
    """Record local imports and their assets' allowlisted and watched roots."""
    path = path.resolve()
    if path in CSS_DEPENDENCIES:
        return
    CSS_DEPENDENCIES.add(path)
    try:
        source = path.read_text(encoding="utf-8")
    except OSError:
        sys.stderr.write(f"wrap.py: imported stylesheet not readable: {path}\n")
        return
    for kind, _, _, raw in css_resource_tokens(source):
        target, _ = local_target(path, raw)
        if target and kind == "import":
            css_dependencies(target)
        elif target:
            CSS_RESOURCES.add(target)


def css_file(path: Path) -> str:
    """Inline a trusted sheet and resolve its local assets from that sheet."""
    source = path.read_text(encoding="utf-8")
    css_dependencies(path)

    def resource_url(raw):
        target, parsed = local_target(path, raw)
        if target is None:
            return raw
        resolved = target.as_uri() if PRINT else url_quote(
            os.path.relpath(target, asset_base_dir).replace(os.sep, "/"), safe="/.-_~"
        )
        if parsed.query:
            resolved += "?" + parsed.query
        if parsed.fragment:
            resolved += "#" + parsed.fragment
        return resolved

    # The same token scan discovers imports for the resource allowlist and
    # rewrites URLs. A later import on the same line cannot be missed here.
    out = []
    cursor = 0
    for _, start, end, raw in css_resource_tokens(source):
        out.append(source[cursor:start])
        out.append(resource_url(raw))
        cursor = end
    out.append(source[cursor:])
    return "".join(out)


# Each sheet gets its own style element. An import at the start of a theme or
# host sheet must remain at the start of a stylesheet to be valid CSS.
style_parts = [css_file(p) for p in css_paths if p.is_file()]
built_count = len(style_parts)
css = ""


def esc(v) -> str:
    return html.escape(str(v), quote=True)


# --- page geometry + break-control overrides (from frontmatter) -------------
# Frontmatter can come from untrusted documents, so paper/margin are strictly
# validated before being inlined into a <style> block (else a crafted value
# could break out of @page and inject arbitrary CSS / remote resource loads).
_PAPER_NAMED = re.compile(
    r"^(a[0-9]|b[0-9]|c[0-9]|letter|legal|ledger|tabloid)"
    r"(\s+(portrait|landscape))?$",
    re.IGNORECASE,
)
_DIMS = re.compile(r"^\d+(\.\d+)?(mm|cm|in|pt|pc|px)(\s+\d+(\.\d+)?(mm|cm|in|pt|pc|px))?$", re.IGNORECASE)
_MARGIN = re.compile(r"^(\d+(\.\d+)?(mm|cm|in|pt|pc|px)\s*){1,4}$", re.IGNORECASE)


def _valid(value, *patterns):
    v = str(value).strip()
    return v if any(p.match(v) for p in patterns) else None


overrides = []
theme = {}
if THEME_CONFIG:
    try:
        theme = json.loads(THEME_CONFIG.read_text(encoding="utf-8"))
        if not isinstance(theme, dict):
            raise ValueError("theme.json must contain an object")
    except (OSError, ValueError) as exc:
        sys.exit(f"wrap.py: invalid theme config: {exc}")


def geometry(name, *patterns):
    # Theme is trusted but still syntax checked so bad settings fail visibly.
    for origin, data in (("frontmatter", meta), ("theme", theme)):
        if name not in data:
            continue
        value = _valid(data[name], *patterns)
        if value:
            return value
        sys.stderr.write(f"wrap.py: ignoring invalid `{name}` {origin}: {data[name]!r}\n")
    return None


paper = geometry("paper", _PAPER_NAMED, _DIMS)
margin = geometry("margin", _MARGIN)


def landscape_size(value: str) -> str:
    parts = value.split()
    if _PAPER_NAMED.fullmatch(value):
        return parts[0] + " landscape"
    if len(parts) == 1:
        return parts[0] + " " + parts[0]
    scale = {"mm": 1, "cm": 10, "in": 25.4, "pt": 25.4 / 72,
             "pc": 25.4 / 6, "px": 25.4 / 96}
    def millimeters(part):
        match = re.fullmatch(r"(\d+(?:\.\d+)?)(mm|cm|in|pt|pc|px)", part, re.IGNORECASE)
        return float(match.group(1)) * scale[match.group(2).lower()]
    return " ".join(parts if millimeters(parts[0]) >= millimeters(parts[1]) else parts[::-1])


if paper or margin:
    decls = ""
    if paper:
        decls += f" size: {paper};"
    if margin:
        decls += f" margin: {margin};"
    overrides.append(f"@page {{{decls} }}")
if paper:
    overrides.append(f"@page carve-landscape {{ size: {landscape_size(paper)}; }}")
if overrides:
    css += "\n/* frontmatter overrides */\n" + "\n".join(overrides) + "\n"

# A document can set only these checked values. It cannot name CSS files.
pdf = meta.get("pdf")
if isinstance(pdf, dict):
    token_rules = {
        "accent": ("--carve-accent", re.compile(r"#[0-9a-fA-F]{3}(?:[0-9a-fA-F]{3})?\Z")),
        "font": ("--carve-font-body", re.compile(r"[A-Za-z][A-Za-z0-9 -]{0,79}\Z")),
        "font-size": ("--pdf-font-size", re.compile(r"(?:[6-9]|[12][0-9]|30)(?:\.\d{1,2})?(?:pt|px)\Z")),
        "line-height": ("--carve-line-height", re.compile(r"(?:1(?:\.\d{1,2})?|2(?:\.\d{1,2})?)\Z")),
    }
    declarations = []
    for name, value in pdf.items():
        rule = token_rules.get(name)
        if name == "line-height" and isinstance(value, (int, float)) and not isinstance(value, bool):
            value = str(value)
        if not rule or not isinstance(value, str) or not rule[1].fullmatch(value) or (name == "font-size" and float(value[:-2]) > 30):
            sys.stderr.write(f"wrap.py: ignoring invalid pdf token `{name}`: {value!r}\n")
            continue
        css_value = json.dumps(value) if name == "font" else value
        declarations.append(f"{rule[0]}: {css_value};")
    if declarations:
        css += "\n:root { " + " ".join(declarations) + " }\n"


def css_string(value: str) -> str:
    # Escaping '<' also prevents an untrusted </style> from ending the HTML
    # style element, even though it would be harmless inside CSS syntax.
    return '"' + ''.join(('\\%x ' % ord(ch)) if ch in '\\\"<\n\r\f' else ch for ch in value) + '"'


footer = str(os.environ.get(
    "CARVE_PDF_FOOTER",
    theme.get("footer", meta.get("footer", locale_labels.labels(meta.get("lang"))[1])),
))
header_text = str(theme.get("header", ""))
if FOOTER_OUT:
    FOOTER_OUT.write_text(footer, encoding="utf-8")
if HEADER_OUT:
    HEADER_OUT.write_text(header_text, encoding="utf-8")


def margin_content(value: str) -> str:
    return " ".join("counter(page)" if part == "{page}" else "counter(pages)" if part == "{pages}" else css_string(part)
                    for part in re.split(r"(\{page\}|\{pages\})", value) if part)

margin_boxes = []
if footer:
    margin_boxes.append("@bottom-center { content: " + margin_content(footer) + "; font: 9px sans-serif; color: #8a8a8a; }")
if header_text:
    margin_boxes.append("@top-center { content: " + css_string(header_text) + "; font: 9px sans-serif; color: #8a8a8a; }")
if margin_boxes:
    css += "\n@page { " + " ".join(margin_boxes) + " }\n"

# Trusted project and CLI styles always come last. This includes their @page
# rules, so hosts can replace the built-in footer or geometry outright.
if re.search(r'<(?:ol class="references"|dl class="glossary"|ul class="index")', fragment):
    style_parts.append(css_file(Path(__file__).resolve().parent.parent / "themes" / "generated-lists.css"))
if re.search(r'class="(?:abc|vega-lite|graphviz|wavedrom)"', fragment):
    style_parts.append(css_file(Path(__file__).resolve().parent.parent / "themes" / "diagram-layout.css"))
if (any("line-numbers" in pre_classes(m.group(1)) for m in re.finditer(r'<pre\b([^>]*)>', fragment))
        or '<span class="line code-highlight' in fragment):
    style_parts.append(css_file(Path(__file__).resolve().parent.parent / "themes" / "code-line-options.css"))
if CUSTOM_CSS:
    style_parts.extend(css_file(p) for p in CUSTOM_CSS)
if css:
    style_parts.insert(built_count, css)
if CSS_DEPS_OUT:
    CSS_DEPS_OUT.write_text("\n".join(str(p) for p in sorted(CSS_DEPENDENCIES | CSS_RESOURCES)) + "\n", encoding="utf-8")
styles = "\n".join(f"<style>\n{part}\n</style>" for part in style_parts)


# --- optional client-side renderers (math / diagrams / charts) --------------
# KaTeX, Mermaid, and Chart.js all run in Chrome before printToPDF. They share a
# single window.__carveReady promise that print_cdp awaits, so multiple
# renderers in one document all complete before the PDF is captured. Each is
# only wired in when (a) the document uses it and (b) its library is found.
# A library the document asks for and we cannot supply is reported. Letting it
# degrade in silence is how a PDF quietly loses its math.
def _library(env_name, feature, package, kind):
    found, ignored = assets.resolve(env_name, package, kind)
    if ignored is not None:
        sys.stderr.write(
            f"wrap.py: ignoring ${env_name}={ignored!r}: not found there, trying the defaults\n"
        )
    if found is None:
        names = "vega vega-lite vega-embed" if package == "vega" else package
        sys.stderr.write(
            f"wrap.py: {feature} left unrendered: no {names} found. "
            f"Install it (npm install {names}) or point ${env_name} at it.\n"
        )
    return found


def json_as_code(fragment_html: str, name: str) -> str:
    """Show the JSON of each `name` block as code, for a build without its library."""
    block = re.compile(r'<div\b(?P<attrs>[^>]*)><script type="application/json">(?P<json>.*?)</script></div>', re.S)

    def replace(match):
        found = re.search(r'\sclass="([^"]*)"', match["attrs"])
        # The renderer writes the type first; an author's class follows it.
        if not found or found.group(1).split()[:1] != [name]:
            return match.group(0)
        attrs = match["attrs"].replace(' role="img"', "", 1).replace(f' aria-label="{name}"', "", 1)
        code = html.escape(match["json"])
        return f'<pre{attrs}><code class="language-{name}">{code}</code></pre>'

    return block.sub(replace, fragment_html)


KATEX_FONT_SRC = re.compile(r"src:\s*url\(fonts/(?P<name>[^)]+?\.woff2)\)[^;}]*")


def inline_katex_fonts(root: Path, kcss: str) -> str:
    """Embed KaTeX's woff2 fonts as data: URIs.

    The page then needs no file: access to node_modules, and the --html output
    names no path on the build machine.
    """

    def replace(match):
        font = root / "fonts" / match.group("name")
        if not font.is_file():
            return match.group(0)
        data = base64.b64encode(font.read_bytes()).decode("ascii")
        return f'src:url(data:font/woff2;base64,{data}) format("woff2")'

    return KATEX_FONT_SRC.sub(replace, kcss)


def client_assets():
    global fragment
    head_parts, lib_scripts, init_steps = [], [], []

    def inline_script(path):
        source = path.read_text(encoding="utf-8").replace("</script", "<\\/script")
        return f"<script>{source}</script>"

    def module_import(path):
        # A blob URL lets an ES module run in the file: print page without
        # exposing a node_modules path to Chrome.
        source = path.read_text(encoding="utf-8")
        literal = json.dumps(source).replace("<", "\\u003c")
        return f"import(URL.createObjectURL(new Blob([{literal}],{{type:'text/javascript'}})))"

    # KaTeX (math) - synchronous render
    if 'class="math' in fragment:
        root = _library("CARVE_KATEX", "math", "katex", "dir")
        if root:
            kcss = inline_katex_fonts(root, (root / "katex.min.css").read_text(encoding="utf-8"))
            head_parts.append(f"<style>{kcss}</style>")
            lib_scripts.append(f"<script>{(root / 'katex.min.js').read_text(encoding='utf-8')}</script>")
            lib_scripts.append(f"<script>{(root / 'contrib' / 'auto-render.min.js').read_text(encoding='utf-8')}</script>")
            init_steps.append(
                "document.querySelectorAll('.math.inline,.math.display').forEach(function(el){renderMathInElement(el,{delimiters:["
                "{left:'\\\\[',right:'\\\\]',display:true},"
                "{left:'\\\\(',right:'\\\\)',display:false}],throwOnError:true});});"
            )

    # Mermaid (diagrams) - async render to SVG
    if re.search(r'class="[^"]*\bmermaid\b', fragment):
        src = _library("CARVE_MERMAID", "mermaid diagrams", "mermaid", "file")
        if src:
            lib_scripts.append(inline_script(src))
            init_steps.append(
                "document.querySelectorAll('pre.mermaid').forEach(function(el){el.textContent=el.textContent;});"
                # Mermaid draws at 16px in its own font; a diagram reads as part of the
                # page at the body's size and family, and layout follows the font.
                "if(window.mermaid){var bf=getComputedStyle(document.body).fontFamily;"
                "mermaid.initialize({startOnLoad:false,fontFamily:bf,fontSize:13,"
                "themeVariables:{fontSize:'13px',fontFamily:bf},"
                # Sequence boxes and gaps are sized for 16px text; scale them with it.
                "sequence:{width:120,height:46,actorMargin:40,messageMargin:32,boxMargin:8}});"
                "await mermaid.run({querySelector:'pre.mermaid'});}"
            )

    # Chart.js (charts) - JSON config -> canvas
    if re.search(r'class="[^"]*\bchart\b', fragment):
        src = _library("CARVE_CHART", "charts", "chart.js", "file")
        if src:
            lib_scripts.append(inline_script(src))
            init_steps.append(
                "document.querySelectorAll('div.chart').forEach(function(el){"
                "var cfg;try{cfg=JSON.parse(el.textContent);}catch(e){console.error(e);return;}"
                "cfg.options=Object.assign({},cfg.options||{});"
                "cfg.options.responsive=false;cfg.options.animation=false;"
                "var cv=document.createElement('canvas');cv.width=680;cv.height=360;"
                "cv.style.cssText='display:block;margin:0 auto 14px;max-width:100%';"
                "el.replaceChildren(cv);if(window.Chart)new Chart(cv.getContext('2d'),cfg);});"
                "await new Promise(function(r){requestAnimationFrame(function(){requestAnimationFrame(r);});});"
            )
        else:
            fragment = json_as_code(fragment, "chart")

    if re.search(r'class="[^"]*\bgraphviz\b', fragment):
        src = _library("CARVE_GRAPHVIZ", "graphviz diagrams", "@hpcc-js/wasm-graphviz", "file")
        if src:
            init_steps.append(
                "try{"
                f"const m=await {module_import(src)};const g=await m.Graphviz.load();"
                "for(const el of document.querySelectorAll('pre.graphviz')){try{"
                "const xml=new DOMParser().parseFromString(g.layout(el.textContent,'svg','dot'),'image/svg+xml');"
                "if(xml.querySelector('parsererror'))throw Error('invalid Graphviz SVG');"
                "const gradients=new Map();xml.querySelectorAll('linearGradient,radialGradient').forEach(grad=>{"
                "const stop=grad.querySelector('stop');if(!stop)return;"
                "const style=stop.getAttribute('style')||'';"
                "const color=stop.getAttribute('stop-color')||(style.match(/(?:^|;)\\s*stop-color\\s*:\\s*([^;]+)/i)||[])[1];"
                "if(color&&/^(?:#[0-9a-f]{3,8}|[a-z]+)$/i.test(color.trim()))gradients.set(grad.id,color.trim());});"
                "xml.querySelectorAll('[fill]').forEach(n=>{const fill=n.getAttribute('fill');"
                "const m=fill&&fill.match(/^url\\(\\s*#([^\\s)]+)\\s*\\)$/);"
                "if(m)n.setAttribute('fill',gradients.get(m[1])||'none');});"
                "xml.querySelectorAll('script,style,foreignObject,image,use,animate,animateMotion,animateTransform,set').forEach(n=>n.remove());"
                "xml.querySelectorAll('*').forEach(n=>Array.from(n.attributes).forEach(a=>{"
                "const k=a.name.toLowerCase(),v=a.value.trim();"
                "if(k.startsWith('on')||k==='src'||k==='srcset'||k==='style'||/url\\s*\\(/i.test(v)||/(?:javascript|file|data):/i.test(v)||"
                "((k==='href'||k==='xlink:href')&&!/^(?:https?:\\/\\/|#)/i.test(v)))n.removeAttribute(a.name);"
                "}));"
                "el.outerHTML='<div class=\"graphviz\" role=\"img\">'+new XMLSerializer().serializeToString(xml.documentElement)+'</div>';"
                "}catch(e){console.error(e);}}"
                "}catch(e){console.error(e);}"
            )

    if re.search(r'class="[^"]*\bwavedrom\b', fragment):
        src = _library("CARVE_WAVEDROM", "wavedrom diagrams", "wavedrom", "wavedrom")
        if src:
            skin = src.parent / "skins" / "default.js"
            json5 = src.parent.parent / "json5/dist/index.min.js"
            lib_scripts.extend((inline_script(skin), inline_script(src), inline_script(json5)))
            init_steps.append(
                "const waveStyle=(WaveSkin.default.find(n=>Array.isArray(n)&&n[0]==='style')||[])[2]||'';"
                "function waveTag(t){return /^(?:svg|g|defs|rect|line|path|polygon|polyline|circle|ellipse|text|tspan|title|desc|clipPath|linearGradient|radialGradient|stop|marker|pattern|symbol|use|style|div|span)$/i.test(t);}"
                "function waveStyleAttr(v){return String(v).split(';').filter(Boolean).every(part=>{"
                "const m=part.match(/^\\s*([a-z-]+)\\s*:\\s*([#a-z0-9.,%\\s-]+)\\s*$/i);"
                "return m&&/^(?:fill|fill-opacity|stroke|stroke-width|stroke-opacity|stroke-dasharray|stroke-linecap|stroke-linejoin|stroke-miterlimit|opacity|font-size|font-family|font-style|font-weight|text-anchor|dominant-baseline|overflow|display|visibility)$/i.test(m[1]);});}"
                "function waveAttr(k,val){const name=k.toLowerCase(),value=String(val);"
                "if(name==='xmlns')return value==='http://www.w3.org/2000/svg';"
                "if(name==='xmlns:xlink')return value==='http://www.w3.org/1999/xlink';"
                "return /^[a-z_][a-z0-9_.:-]*$/i.test(k)&&!/[<>\"'\\\\]/.test(value)&&!name.startsWith('on')&&name!=='src'&&name!=='srcset'&&"
                "(name!=='style'||waveStyleAttr(value))&&"
                "((name!=='href'&&name!=='xlink:href')||/^#[a-z0-9_.:-]+$/i.test(value))&&"
                "!/(?:https?|file|data|javascript|vbscript):/i.test(value)&&"
                "!/url\\s*\\(\\s*['\"]?(?!#)/i.test(value);}"
                "function safeWave(n,parent){if(!Array.isArray(n))return n;"
                "let tag=n[0];if(tag==='a')tag='g';"
                "if(!waveTag(tag))return null;"
                "if(tag==='style'&&(parent!=='svg'||n.length!==3||n[2]!==waveStyle))return null;"
                "const out=[tag];for(let j=1;j<n.length;j++){const v=n[j];"
                "if(j===1&&v&&typeof v==='object'&&!Array.isArray(v)){const attrs={};"
                "for(const [k,val] of Object.entries(v))if(waveAttr(k,val))attrs[k]=val;out.push(attrs);"
                "}else if(Array.isArray(v)){const child=safeWave(v,tag);if(child)out.push(child);"
                "}else if(typeof v==='string'||typeof v==='number'||typeof v==='boolean'){"
                "out.push(v);}}return out;}"
                "let i=0;for(const el of document.querySelectorAll('pre.wavedrom')){try{"
                "const source=JSON5.parse(el.textContent);const tree=safeWave(wavedrom.renderAny(i++,source,WaveSkin,false,false),'');"
                "if(!tree)throw Error('unsafe WaveDrom tree');"
                "const xml=new DOMParser().parseFromString(wavedrom.onml.stringify(tree),'image/svg+xml');"
                "if(xml.querySelector('parsererror'))throw Error('invalid WaveDrom SVG');"
                "for(const n of Array.from(xml.querySelectorAll('*'))){"
                "if(!waveTag(n.localName)||(n.localName==='style'&&"
                "(n.parentElement!==xml.documentElement||n.textContent!==waveStyle))){n.remove();continue;}"
                "for(const a of Array.from(n.attributes))if(!waveAttr(a.name,a.value))n.removeAttributeNode(a);}"
                "if(!xml.documentElement||xml.documentElement.localName!=='svg')throw Error('unsafe WaveDrom SVG');"
                # As an image, the skin's global text rules cannot reach other diagrams.
                "const box=document.createElement('div');box.className='wavedrom';"
                "const img=new Image();img.alt=el.getAttribute('aria-label')||'wavedrom';"
                "img.src='data:image/svg+xml,'+encodeURIComponent(new XMLSerializer().serializeToString(xml.documentElement));"
                "await img.decode();box.appendChild(img);el.replaceWith(box);"
                "}catch(e){console.error(e);}}"
            )

    if re.search(r'class="[^"]*\babc\b', fragment):
        src = _library("CARVE_ABC", "abc diagrams", "abcjs", "file")
        if src:
            lib_scripts.append(inline_script(src))
            init_steps.append(
                "document.querySelectorAll('pre.abc').forEach(function(el){try{"
                "var source=el.textContent;var box=document.createElement('div');"
                "box.className='abc';ABCJS.renderAbc(box,source,{responsive:'resize'});"
                "el.replaceWith(box);}catch(e){console.error(e);}});"
            )

    if re.search(r'class="[^"]*\bvega-lite\b', fragment):
        root = _library("CARVE_VEGA", "vega-lite diagrams", "vega", "vega")
        if root:
            for path in (root / "vega.min.js", root.parent.parent / "vega-lite/build/vega-lite.min.js", root.parent.parent / "vega-embed/build/vega-embed.min.js"):
                lib_scripts.append(inline_script(path))
            init_steps.append(
                "for(const el of document.querySelectorAll('div.vega-lite')){"
                "const raw=el.querySelector('script[type=\"application/json\"]');"
                "const source=raw?raw.textContent:'';try{const spec=JSON.parse(source);"
                "function check(v){if(Array.isArray(v)){v.forEach(check);return;}"
                "if(v&&typeof v==='object'){if(v.usermeta&&typeof v.usermeta==='object')delete v.usermeta.embedOptions;"
                "if(v.data&&typeof v.data==='object'&&'url' in v.data)throw Error('external Vega data blocked');"
                "if(v.mark&&(v.mark==='image'||v.mark.type==='image'))throw Error('Vega image marks blocked');"
                "Object.values(v).forEach(check);}}check(spec);"
                "const loader=vega.loader();loader.load=async()=>{throw Error('external Vega resource blocked');};"
                "loader.sanitize=async()=>{throw Error('external Vega resource blocked');};"
                "await vegaEmbed(el,spec,{actions:false,renderer:'svg',loader});"
                "}catch(e){console.error(e);"
                "const pre=document.createElement('pre'),code=document.createElement('code');"
                "code.className='language-vega-lite';code.textContent=source;"
                "pre.appendChild(code);el.replaceWith(pre);}}"
            )
        else:
            fragment = json_as_code(fragment, "vega-lite")

    if 'language-d2' in fragment:
        sys.stderr.write("wrap.py: d2 left unrendered: @terrastruct/d2 cannot run offline from a file: page under Chrome; $CARVE_D2 is unsupported\n")

    if not (head_parts or lib_scripts or init_steps):
        return "", ""
    body = "".join(lib_scripts)
    if init_steps:
        body += (
            "<script>window.__carveReady=(async()=>{"
            + "".join(init_steps)
            + "})().catch(function(e){console.error(e);});</script>"
        )
    return "".join(head_parts), body


client_head, client_body = client_assets()


heading = next((match for match in re.finditer(r"<h[1-6]\b(?P<attrs>[^>]*)>(?P<body>.*?)</h[1-6]>", fragment, re.DOTALL | re.IGNORECASE)
                if not re.search(r'class="[^"]*\b(?:tabs-label|code-group-label)\b', match.group("attrs"))), None)
heading_body = re.sub(r'<a\b[^>]*role="doc-noteref"[^>]*>.*?</a>', "", heading.group("body"), flags=re.DOTALL) if heading else ""
heading_text = html.unescape(re.sub(r"<[^>]*>", "", heading_body)).strip()
title = meta.get("title") or heading_text or SOURCE_NAME or "Carve document"

# kicker: explicit key, else uppercased tags, else nothing
kicker = meta.get("kicker")
if not kicker:
    tags = meta.get("tags")
    if tags:
        kicker = tags.upper()

header = ""
if kicker:
    header = f'<header class="doc-header"><p class="kicker">{esc(kicker)}</p></header>'

# byline footer from author / date
byline_bits = []
if meta.get("author"):
    byline_bits.append(locale_labels.labels(meta.get("lang"))[0] + " " + esc(meta["author"]))
if meta.get("date"):
    byline_bits.append(esc(locale_labels.local_date(meta["date"], meta.get("lang"))))
byline = ""
if byline_bits:
    byline = f'<p class="doc-byline">{" · ".join(byline_bits)}</p>'

description = f'\n<meta name="description" content="{esc(meta["description"])}">' if meta.get("description") else ""

doc = f"""<!doctype html>
<html lang="{esc(meta.get('lang') or 'en')}"><head><meta charset="utf-8">
<title>{esc(title)}</title>{description}
{styles}
{client_head}
</head><body class="carve">
{header}
{fragment}
{byline}
{client_body}
</body></html>
"""

out_path.write_text(doc, encoding="utf-8")
print(f"wrote {out_path}")
