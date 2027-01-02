#!/usr/bin/env python3
"""Turn a Carve document's frontmatter into a JSON object of keys.

Usage: meta.py <input.crv> [block.json]

<block.json> is the frontmatter block as the engine parsed it,
`{"format": ..., "content": ...}` or `null`, written by `render.php --meta` /
`render.mjs --meta`. The engine decides what counts as frontmatter, so the
opener rules live in one place. Without it (or when it cannot be read) the
block is found here with the same opener rules: `---`, then one space and a
format, a format right after the dashes, or only trailing whitespace. A format
is letters and digits; with no closing `---` the block runs to the end.

`json` content is parsed as JSON. Anything else is read loosely as `key: value`
lines (`key = value` for toml): quotes are removed and their escapes decoded,
`[a, b]` and `- item` lists become arrays, and a ` # comment` after a value is
dropped.
"""
import json
import re
import sys
from pathlib import Path

if len(sys.argv) not in (2, 3):
    sys.exit("usage: meta.py <input.crv> [block.json]")

OPENER = re.compile(r"\A---(?: ?(?P<fmt>[A-Za-z0-9]+))?[ \t]*(?:\r?\n|\Z)")
CLOSER = re.compile(r"^---[ \t]*$", re.MULTILINE)
# A quote opens a quoted item only at its start, so an apostrophe inside a name does not.
QUOTED = r"""(?:"(?:[^"\\]|\\.)*"|'(?:[^']|'')*')"""
LIST_ITEM = re.compile(rf"\s*{QUOTED}\s*(?=,|$)|[^,]+")
QUOTED_VALUE = re.compile(rf"({QUOTED})(?:\s+#.*)?$")
ESCAPE = re.compile(r"(?:\\u[dD][89abAB][0-9a-fA-F]{2}\\u[dD][c-fC-F][0-9a-fA-F]{2})"
                    r"|\\(?:x[0-9a-fA-F]{2}|u[0-9a-fA-F]{4}|U[0-9a-fA-F]{8}|.)")
ESCAPES = {'"': '"', "\\": "\\", "/": "/", " ": " ", "t": "\t", "n": "\n", "r": "\r", "a": "\a", "b": "\b",
           "e": "\x1b", "f": "\f", "v": "\v", "N": "\x85", "_": "\xa0", "L": "\u2028", "P": "\u2029"}


def find_block(src: str):
    m = OPENER.match(src)
    if not m:
        return None
    end = CLOSER.search(src, m.end())
    stop = end.start() if end else len(src)
    return {"format": m.group("fmt") or "yaml", "content": src[m.end():stop].rstrip("\r\n")}


def engine_block(path: str):
    try:
        raw = Path(path).read_text(encoding="utf-8").strip()
        return json.loads(raw) if raw else False
    except (OSError, ValueError):
        return False


def unescape(match) -> str:
    """Decode one escape of a double-quoted value; an unknown one stays as written."""
    text = match.group()
    if len(text) == 2:
        return ESCAPES.get(text[1], text)
    if len(text) == 12:
        return json.loads(f'"{text}"')
    code = int(text[2:], 16)
    if code == 0 or code > 0x10FFFF:
        return text
    # A lone surrogate has no UTF-8 form.
    return "\ufffd" if 0xD800 <= code <= 0xDFFF else chr(code)


def scalar(val: str):
    """Unquote and drop a trailing comment from one value."""
    val = val.strip()
    quoted = QUOTED_VALUE.match(val)
    if quoted:
        inner = quoted.group(1)[1:-1]
        return ESCAPE.sub(unescape, inner) if val[0] == '"' else inner.replace("''", "'")
    val = re.sub(r"(^|\s+)#.*$", "", val).strip()
    if val.startswith("[") and val.endswith("]"):
        return [scalar(s) for s in LIST_ITEM.findall(val[1:-1]) if s.strip()]
    return val


def parse_lines(content: str, sep: str) -> dict:
    out = {}
    key_line = re.compile(r"^([A-Za-z0-9_-]+)\s*" + re.escape(sep) + r"\s*(.*)$")
    last = None
    nested = None
    for line in content.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if nested and line[:1].isspace():
            child = key_line.match(line.strip())
            if child:
                out[nested][child.group(1)] = scalar(child.group(2))
                continue
        nested = None
        item = re.match(r"^\s+-\s+(.*)$", line)
        if item and last is not None:
            if not isinstance(out[last], list):
                out[last] = []
            out[last].append(scalar(item.group(1)))
            continue
        kv = key_line.match(line)
        if not kv:
            last = None
            continue
        last = kv.group(1)
        if last in ("pdf", "headingNumbers") and not kv.group(2).strip():
            out[last] = {}
            nested = last
        else:
            out[last] = scalar(kv.group(2))
    return out


def parse(block) -> dict:
    if not isinstance(block, dict) or not isinstance(block.get("content"), str):
        return {}
    fmt = str(block.get("format") or "yaml").lower()
    if fmt == "json":
        try:
            data = json.loads(block["content"])
        except ValueError:
            return {}
        return data if isinstance(data, dict) else {}
    return parse_lines(block["content"], "=" if fmt == "toml" else ":")


src = Path(sys.argv[1]).read_text(encoding="utf-8")
block = engine_block(sys.argv[2]) if len(sys.argv) == 3 else False
if block is False:
    block = find_block(src)
print(json.dumps(parse(block), ensure_ascii=False))
