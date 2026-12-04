#!/usr/bin/env python3
"""Replace rendered PlantUML code blocks with engine-sanitized SVG images."""
import argparse
import html
import math
import os
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zlib
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import urlopen

SVG_NS = "http://www.w3.org/2000/svg"
ET.register_namespace("", SVG_NS)
ELEMENTS = {"svg", "g", "rect", "circle", "ellipse", "line", "polyline", "polygon", "path", "text", "tspan", "title", "desc"}
ATTRS = {"width", "height", "viewBox", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "d", "points", "fill", "stroke", "stroke-width", "stroke-dasharray", "opacity", "transform"}

parser = argparse.ArgumentParser()
parser.add_argument("--jar")
parser.add_argument("--server")
parser.add_argument("--renderer", choices=("php", "js"), required=True)
parser.add_argument("input")
parser.add_argument("output")
args = parser.parse_args()
source = sys.stdin.read() if args.input == "-" else Path(args.input).read_text(encoding="utf-8")


def write_output(text):
    if args.output == "-":
        sys.stdout.write(text)
    else:
        Path(args.output).write_text(text, encoding="utf-8")


BLOCK = re.compile(r'<pre\b[^>]*>\s*<code\b(?P<attrs>[^>]*)>(?P<body>.*?)</code>\s*</pre>', re.S | re.I)
CLASS = re.compile(r'(?<![\w:-])class\s*=\s*(["\'])(.*?)\1', re.S | re.I)


def plant_blocks(fragment):
    for match in BLOCK.finditer(fragment):
        classes = CLASS.search(match['attrs'])
        if classes and any(name in ('language-plantuml', 'language-puml') for name in html.unescape(classes[2]).split()):
            yield match


def dashed_path(path, pattern):
    """Turn common SVG line and Bézier strokes into inert dashed subpaths."""
    if not re.fullmatch(r"[0-9.,\s]+", pattern):
        return None
    lengths = [float(value) for value in re.findall(r"\d+(?:\.\d+)?", pattern)]
    if not lengths or any(not math.isfinite(value) or value < 0.2 for value in lengths):
        return None
    if len(lengths) % 2:
        lengths *= 2
    tokens = re.findall(r"[A-Za-z]|[-+]?(?:\d*\.\d+|\d+\.?\d*)(?:[eE][-+]?\d+)?", path)
    points = []
    position = (0.0, 0.0)
    start = None
    command = None
    at = 0

    def values(count):
        nonlocal at
        chunk = tokens[at:at + count]
        if len(chunk) != count or any(re.fullmatch(r"[A-Za-z]", value) for value in chunk):
            raise ValueError("unsupported SVG path")
        at += count
        numbers = [float(value) for value in chunk]
        if any(not math.isfinite(value) for value in numbers):
            raise ValueError("non-finite SVG path")
        return numbers

    try:
        while at < len(tokens):
            if re.fullmatch(r"[A-Za-z]", tokens[at]):
                command = tokens[at]
                at += 1
            if command is None:
                return None
            relative = command.islower()
            op = command.upper()
            x, y = position
            if op == "M":
                if start is not None:
                    return None
                nx, ny = values(2)
                position = (x + nx, y + ny) if relative else (nx, ny)
                start = position
                points.append(position)
                command = "l" if relative else "L"
            elif op == "L":
                nx, ny = values(2)
                position = (x + nx, y + ny) if relative else (nx, ny)
                points.append(position)
            elif op in ("H", "V"):
                value = values(1)[0]
                position = ((x + value if relative else value), y) if op == "H" else (x, (y + value if relative else value))
                points.append(position)
            elif op in ("C", "Q"):
                raw = values(6 if op == "C" else 4)
                controls = [(raw[i], raw[i + 1]) for i in range(0, len(raw), 2)]
                if relative:
                    controls = [(x + px, y + py) for px, py in controls]
                end = controls[-1]
                span = sum(((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2) ** 0.5
                           for a, b in zip([position] + controls[:-1], controls))
                steps = min(512, max(8, int(span / 2)))
                for step in range(1, steps + 1):
                    t = step / steps
                    if op == "C":
                        p1, p2, p3 = controls
                        px = (1-t)**3*x + 3*(1-t)**2*t*p1[0] + 3*(1-t)*t*t*p2[0] + t**3*p3[0]
                        py = (1-t)**3*y + 3*(1-t)**2*t*p1[1] + 3*(1-t)*t*t*p2[1] + t**3*p3[1]
                    else:
                        p1, p2 = controls
                        px = (1-t)**2*x + 2*(1-t)*t*p1[0] + t*t*p2[0]
                        py = (1-t)**2*y + 2*(1-t)*t*p1[1] + t*t*p2[1]
                    points.append((px, py))
                position = end
            else:
                return None
            if len(points) > 4000:
                return None
    except (ValueError, OverflowError):
        return None
    if len(points) < 2:
        return None

    parts = []
    phase = 0
    left = lengths[0]
    loops = 0
    for (x1, y1), (x2, y2) in zip(points, points[1:]):
        distance = ((x2 - x1) ** 2 + (y2 - y1) ** 2) ** 0.5
        if not math.isfinite(distance):
            return None
        used = 0.0
        while distance - used > 1e-8:
            loops += 1
            if loops > 20000:
                return None
            size = min(distance - used, left)
            if phase % 2 == 0:
                a, b = used / distance, (used + size) / distance
                parts.append(f"M{x1 + (x2-x1)*a:.3f},{y1 + (y2-y1)*a:.3f} L{x1 + (x2-x1)*b:.3f},{y1 + (y2-y1)*b:.3f}")
            used += size
            left -= size
            if left < 1e-8:
                phase = (phase + 1) % len(lengths)
                left = lengths[phase]
    return " ".join(parts) if parts else None


found = list(plant_blocks(source))
# Code text is escaped, so a tag here is a code callout that belongs to the list below.
with_callouts = [block for block in found if "<" in block['body']]
if with_callouts:
    print("plantuml: fence has code callouts; left unrendered", file=sys.stderr)
    found = [block for block in found if block not in with_callouts]
if not found:
    write_output(source)
    sys.exit(0)
if found and not (args.jar or args.server):
    write_output(source)
    sys.exit(0)
if args.jar and (not Path(args.jar).is_file() or not os.access(args.jar, os.R_OK)):
    sys.exit(f"plantuml: jar not readable: {args.jar}")
if args.server:
    parts = urlsplit(args.server)
    if parts.scheme not in ("http", "https") or not parts.netloc or parts.username or parts.password:
        sys.exit("plantuml: server must be an absolute http(s) URL without credentials")
    if found:
        note_file = os.environ.get("CARVE_PLANTUML_NOTE_FILE")
        if not note_file or not Path(note_file).exists():
            print(f"plantuml: diagram source sent to {args.server}", file=sys.stderr)
            if note_file:
                Path(note_file).touch()


def svg_for(diagram):
    if args.jar:
        try:
            result = subprocess.run(["java", "-Dfile.encoding=UTF-8", "-DPLANTUML_SECURITY_PROFILE=SANDBOX", "-jar", args.jar, "-tsvg", "-pipe"], input=diagram.encode(),
                                    capture_output=True, timeout=20, check=True)
        except (OSError, subprocess.TimeoutExpired, subprocess.CalledProcessError) as exc:
            raise RuntimeError(f"jar rendering failed: {exc}") from exc
        data = result.stdout.decode("utf-8")
    else:
        compressor = zlib.compressobj(wbits=-15)
        packed = compressor.compress(diagram.encode()) + compressor.flush()
        alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
        encoded = []
        for at in range(0, len(packed), 3):
            chunk = packed[at:at + 3].ljust(3, b"\0")
            number = (chunk[0] << 16) | (chunk[1] << 8) | chunk[2]
            encoded.extend(alphabet[(number >> shift) & 63] for shift in (18, 12, 6, 0))
        endpoint = args.server.rstrip("/") + "/svg/" + "".join(encoded)
        try:
            with urlopen(endpoint, timeout=20) as response:
                data = response.read(8 * 1024 * 1024 + 1).decode("utf-8")
        except Exception as exc:
            raise RuntimeError(f"server rendering failed: {exc}") from exc
    match = re.search(r"<svg\b[\s\S]*?</svg>", data)
    if not match or len(data) > 8 * 1024 * 1024:
        raise RuntimeError("renderer did not return a bounded SVG image")
    # PlantUML emits CSS, defs, and font metadata that the PHP and JS SVG
    # sanitizers reduce differently. Feed both the same inert subset; each
    # engine still performs its own final SVG sanitization.
    try:
        root = ET.fromstring(match.group(0))
    except ET.ParseError as exc:
        raise RuntimeError(f"invalid SVG: {exc}") from exc

    gradients = {}
    for node in root.iter():
        if node.tag.rsplit("}", 1)[-1] not in ("linearGradient", "radialGradient"):
            continue
        first = next((child for child in node if child.tag.rsplit("}", 1)[-1] == "stop"), None)
        if first is None or not node.get("id"):
            continue
        style = first.get("style", "")
        color = first.get("stop-color") or next(
            (value.strip() for name, value in (part.split(":", 1) for part in style.split(";") if ":" in part)
             if name.strip().lower() == "stop-color"), ""
        )
        if re.fullmatch(r"(?:#[0-9a-fA-F]{3,8}|[a-zA-Z]+)", color):
            gradients[node.get("id")] = color

    def clean(node):
        styles = {}
        for item in node.attrib.pop("style", "").split(";"):
            if ":" in item:
                name, value = item.split(":", 1)
                styles[name.strip().lower()] = value.strip()
        if node.attrib.get("fill-opacity", styles.get("fill-opacity")) in ("0", "0.0", "0.00000"):
            node.attrib["fill"] = "none"
        for key in ("stroke", "stroke-width", "stroke-dasharray", "fill", "opacity"):
            if key not in node.attrib and key in styles:
                node.attrib[key] = styles[key]
        fill = node.attrib.get("fill", "")
        gradient = re.fullmatch(r"url\(\s*#([^\s)]+)\s*\)", fill)
        if gradient:
            node.attrib["fill"] = gradients.get(gradient.group(1), "none")
        dash = node.attrib.pop("stroke-dasharray", None)
        tag = node.tag.rsplit("}", 1)[-1]
        if dash and tag in ("path", "line"):
            path = node.attrib.get("d", "") if tag == "path" else (
                f"M{node.attrib.get('x1', '0')},{node.attrib.get('y1', '0')} "
                f"L{node.attrib.get('x2', '0')},{node.attrib.get('y2', '0')}"
            )
            segments = dashed_path(path, dash)
            if segments:
                if tag == "line":
                    node.tag = f"{{{SVG_NS}}}path"
                    for attr in ("x1", "y1", "x2", "y2"):
                        node.attrib.pop(attr, None)
                node.attrib["d"] = segments
        size = node.attrib.get("font-size", styles.get("font-size"))
        if node.tag.rsplit("}", 1)[-1] == "text" and size and re.fullmatch(r"\d+(?:\.\d+)?(?:px)?", size):
            factor = float(size[:-2] if size.endswith("px") else size) / 16
            x, y = node.attrib.get("x", "0"), node.attrib.get("y", "0")
            if math.isfinite(factor) and re.fullmatch(r"-?\d+(?:\.\d+)?", x) and re.fullmatch(r"-?\d+(?:\.\d+)?", y):
                px, py = float(x), float(y)
                if math.isfinite(px) and math.isfinite(py):
                    scaling = f"translate({px:g} {py:g}) scale({factor:g}) translate({-px:g} {-py:g})"
                    node.attrib["transform"] = (node.attrib.get("transform", "") + " " + scaling).strip()
        for key in list(node.attrib):
            value = node.attrib[key]
            if key not in ATTRS or re.search(r"url\s*\(|(?:https?|data|javascript):", value, re.I):
                del node.attrib[key]
        for child in list(node):
            tag = child.tag.rsplit("}", 1)[-1]
            if tag == "a":
                child.tag = f"{{{SVG_NS}}}g"
                clean(child)
            elif tag not in ELEMENTS:
                node.remove(child)
            else:
                clean(child)

    clean(root)
    return ET.tostring(root, encoding="unicode").replace("\r", " ").replace("\n", " ")


def sanitized_image(svg):
    fence = "`" * max(3, max((len(run.group()) for run in re.finditer(r"`+", svg)), default=0) + 1)
    document = f"{fence}img\n{svg}\n{fence}\n"
    renderer = Path(__file__).with_name("render.php" if args.renderer == "php" else "render.mjs")
    command = ["php" if args.renderer == "php" else "node", str(renderer), "--no-includes"]
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "image.crv"
        path.write_text(document, encoding="utf-8")
        result = subprocess.run(command + [str(path)], capture_output=True, timeout=20)
        output = result.stdout
        if result.returncode or b'<img src="data:image/svg+xml,' not in output:
            raise RuntimeError(f"SVG sanitizer failed: {result.stderr.decode('utf-8', errors='replace').strip()}")
    return output.decode("utf-8").strip()


for block in reversed(found):
    try:
        svg = svg_for(html.unescape(block['body']).strip() + "\n")
        replacement = sanitized_image(svg)
    except (RuntimeError, OSError, UnicodeError, ValueError, subprocess.TimeoutExpired) as exc:
        print(f"plantuml: {exc}; fence left unrendered", file=sys.stderr)
        continue
    source = source[:block.start()] + replacement + source[block.end():]
write_output(source)
