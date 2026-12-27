#!/usr/bin/env python3
"""Render an HTML file to PDF or static HTML via Chrome DevTools.

CDP gives printBackground and request containment. Direct callers use its
footer template. A wrapper that added CSS page margin boxes passes
--css-margins, so Chrome 131 and newer use those boxes instead; older Chrome
keeps the DevTools template as a fallback.

Usage: print_cdp.py <input.html> <output.pdf> [footer-template]
                    [--header TEXT] [--css-margins] [--allow-dir DIR]... [--allow-file FILE]... [--allow-remote] [--author NAME]
       print_cdp.py --snapshot[=images] <input.html> <output.html> [--allow-dir DIR]... [--allow-file FILE]... [--allow-remote]

The footer template is plain text with two placeholders, {page} and {pages}
(e.g. "Page {page} of {pages}" or "Seite {page} von {pages}"). Precedence:
argv[3], then $CARVE_PDF_FOOTER, then the English default. crv2pdf.sh resolves
host, theme, document, and language values before calling this script. An
empty template disables the footer.

Every request the page makes is intercepted. Allowed: the input file, data:
and blob: URLs, and files whose real path lies under an --allow-dir. Remote
http(s) is refused unless --allow-remote is given; then this script fetches it
itself, bounded by $CARVE_PDF_REMOTE_TIMEOUT seconds and
$CARVE_PDF_REMOTE_MAX_BYTES bytes per resource, with a shared
$CARVE_PDF_REMOTE_BUDGET time limit.

$SOURCE_DATE_EPOCH, a Unix timestamp, replaces the PDF's creation and
modification dates, so two runs over the same input are identical.

The PDF carries a heading outline (bookmarks). --author sets the PDF's Author
entry, which Chrome has no way to take from the page.
"""
import atexit
import base64
import html
import ipaddress
import json
import os
import re
import signal
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from chrome_version import supports_margin_boxes

try:
    import websocket  # websocket-client (synchronous)
except ImportError:
    sys.exit("print_cdp.py: needs the websocket-client package: pip install websocket-client")

USAGE = "usage: print_cdp.py [--snapshot|--snapshot-images|--snapshot=images] <input.html> <output.pdf|output.html> [footer-template] [--header TEXT] [--css-margins] [--allow-dir DIR]... [--allow-file FILE]... [--allow-remote] [--author NAME]"
positional = []
ALLOW_DIRS = []
ALLOW_FILES = []
ALLOW_REMOTE = False
AUTHOR = ""
HEADER_TEXT = ""
CSS_MARGINS = False
SNAPSHOT = False
SNAPSHOT_IMAGES = False
_argv = sys.argv[1:]
while _argv:
    _arg = _argv.pop(0)
    if _arg == "--allow-remote":
        ALLOW_REMOTE = True
    elif _arg == "--snapshot":
        SNAPSHOT = True
    elif _arg in ("--snapshot-images", "--snapshot=images"):
        SNAPSHOT = True
        SNAPSHOT_IMAGES = True
    elif _arg == "--css-margins":
        CSS_MARGINS = True
    elif _arg == "--author":
        if not _argv:
            sys.exit(USAGE)
        AUTHOR = _argv.pop(0)
    elif _arg == "--header":
        if not _argv:
            sys.exit(USAGE)
        HEADER_TEXT = _argv.pop(0)
    elif _arg == "--allow-file":
        if not _argv:
            sys.exit(USAGE)
        ALLOW_FILES.append(Path(_argv.pop(0)).resolve())
    elif _arg == "--allow-dir":
        if not _argv:
            sys.exit(USAGE)
        ALLOW_DIRS.append(Path(_argv.pop(0)).resolve())
    else:
        positional.append(_arg)
if len(positional) < 2:
    sys.exit(USAGE)

HTML = Path(positional[0]).resolve()
PDF = Path(positional[1]).resolve()
if SNAPSHOT and (PDF.suffix.lower() != ".html" or len(positional) != 2):
    sys.exit(USAGE)
if not HTML.is_file():
    sys.exit(f"print_cdp.py: input not found: {HTML}")

# Footer template: argv[3] > $CARVE_PDF_FOOTER > English default. Empty -> no footer.
_default_footer = "Page {page} of {pages}"
if len(positional) >= 3:
    footer_tpl = positional[2]
else:
    footer_tpl = os.environ.get("CARVE_PDF_FOOTER", _default_footer)

REMOTE_TIMEOUT = float(os.environ.get("CARVE_PDF_REMOTE_TIMEOUT") or 10)
REMOTE_BUDGET = float(os.environ.get("CARVE_PDF_REMOTE_BUDGET") or 30)
REMOTE_DEADLINE = None
READY_TIMEOUT = float(os.environ.get("CARVE_PDF_READY_TIMEOUT") or 20)
REMOTE_MAX_BYTES = int(os.environ.get("CARVE_PDF_REMOTE_MAX_BYTES") or 10 * 1024 * 1024)


def source_date():
    """$SOURCE_DATE_EPOCH as a PDF date in the form Chrome writes, or None."""
    value = os.environ.get("SOURCE_DATE_EPOCH", "")
    if not value:
        return None
    try:
        if not re.fullmatch(r"[0-9]{1,11}", value):
            raise ValueError
        return time.strftime("D:%Y%m%d%H%M%S+00'00'", time.gmtime(int(value))).encode("ascii")
    except (ValueError, OverflowError, OSError):
        sys.exit(f"print_cdp.py: SOURCE_DATE_EPOCH must be a whole number of seconds: {value!r}")


SOURCE_DATE = None if SNAPSHOT else source_date()


def build_footer(tpl: str) -> str:
    if tpl.strip() == "":
        return ""
    body = (
        html.escape(tpl)
        .replace("{page}", '<span class="pageNumber"></span>')
        .replace("{pages}", '<span class="totalPages"></span>')
    )
    return (
        '<div style="font-size:9px;width:100%;text-align:center;color:#8a8a8a;'
        'font-family:sans-serif;padding:0 18mm;">' + body + "</div>"
    )


FOOTER = "" if SNAPSHOT else build_footer(footer_tpl)
DISPLAY_FOOTER = FOOTER != ""
HEADER = build_footer(HEADER_TEXT) if HEADER_TEXT and not SNAPSHOT else "<span></span>"


def find_chrome() -> str:
    env = os.environ.get("CHROME_BIN")
    if env and shutil.which(env):
        return env
    for name in (
        "google-chrome", "google-chrome-stable", "chromium",
        "chromium-browser", "chrome",
    ):
        path = shutil.which(name)
        if path:
            return path
    sys.exit("print_cdp.py: no Chrome/Chromium binary found (set $CHROME_BIN)")


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


# Chrome has to start, open the file: URL and register a page target before the
# DevTools list names it. The old budget was 15s, which is roughly a cold start
# on an idle machine and nothing more: run 37864364196 exceeded it on a loaded
# runner and failed a gate that had nothing to say about the artifact. 90s is
# chosen against the job bound rather than against a measurement, so a slow
# runner waits instead of failing: every CI job here sets timeout-minutes, so
# the job still ends on its own schedule, and a wait this long only happens on
# a machine that would have failed the old budget anyway.
TARGET_WAIT_SECONDS = 90

TRACE = bool(os.environ.get("CARVE_CDP_TRACE"))


def _trace(msg: str) -> None:
    if TRACE:
        print(f"cdp: {msg}", file=sys.stderr, flush=True)


class ChromeGone(RuntimeError):
    """Chrome is not running, so waiting longer cannot help."""


def page_ws(port: int, proc: subprocess.Popen, deadline: float) -> str:
    """Poll the DevTools target list for the page target's websocket URL.

    Bounded retry, not a background loop. The two failure modes are reported
    apart: a Chrome that died cannot list a target however long we wait, while
    a Chrome that is merely slow is given the whole deadline. The old code
    raised one message for both, so a failure never said which had happened.
    """
    started = time.time()
    attempts = 0
    last_seen: list = []
    while True:
        attempts += 1
        rc = proc.poll()
        if rc is not None:
            raise ChromeGone(
                f"Chrome exited with status {rc} after "
                f"{time.time() - started:.1f}s, before listing a page target "
                f"(DevTools port {port}, {attempts} attempt(s)). It is not "
                f"running, so this is not a timeout - check the browser "
                f"binary, its flags and the profile directory."
            )
        try:
            with urllib.request.urlopen(
                f"http://127.0.0.1:{port}/json", timeout=2
            ) as resp:
                targets = json.load(resp)
            last_seen = sorted({t.get("type", "?") for t in targets})
            for t in targets:
                if t.get("type") == "page":
                    _trace(
                        f"page target listed after {time.time() - started:.2f}s "
                        f"({attempts} attempt(s))"
                    )
                    return t["webSocketDebuggerUrl"]
            _trace(
                f"attempt {attempts} at {time.time() - started:.2f}s: "
                f"Chrome is up, no page target yet (types: "
                f"{','.join(last_seen) or 'none'})"
            )
        except Exception as exc:
            _trace(
                f"attempt {attempts} at {time.time() - started:.2f}s: "
                f"DevTools port not answering yet ({type(exc).__name__})"
            )
        if time.time() >= deadline:
            break
        time.sleep(0.15)
    waited = time.time() - started
    raise RuntimeError(
        f"Chrome is running (pid {proc.pid}) but listed no page target "
        f"within {waited:.1f}s over {attempts} attempt(s) on DevTools port "
        f"{port}. Target types last seen: "
        f"{','.join(last_seen) or 'none (port never answered)'}. Chrome did "
        f"not exit, so it started slowly or is wedged rather than crashed; raise "
        f"TARGET_WAIT_SECONDS if a runner needs longer."
    )


def wait_for_page_ws(port: int, proc: subprocess.Popen, tool: str) -> str:
    """page_ws with the standard deadline, reporting failures without a traceback."""
    try:
        return page_ws(port, proc, time.time() + TARGET_WAIT_SECONDS)
    except ChromeGone as exc:
        sys.exit(f"{tool}: Chrome did not stay up: {exc}")
    except RuntimeError as exc:
        sys.exit(f"{tool}: Chrome started but no page target appeared: {exc}")


def _note(msg: str) -> None:
    print(f"print_cdp.py: {msg}", file=sys.stderr, flush=True)


def _short(url: str) -> str:
    return url if len(url) <= 200 else url[:200] + "..."


def file_allowed(url: str) -> bool:
    """The input itself, or a file whose real path is under an allowed dir.

    Resolving symlinks first is what refuses `../`, absolute paths and links
    that lead out, the same containment the include pass applies.
    """
    parts = urllib.parse.urlsplit(url)
    if parts.netloc not in ("", "localhost"):
        return False
    try:
        real = Path(urllib.request.url2pathname(parts.path)).resolve(strict=True)
    except (OSError, RuntimeError):
        return False
    if real == HTML:
        return True
    return real.is_file() and (real in ALLOW_FILES or any(real.is_relative_to(d) for d in ALLOW_DIRS))


PINNED_REMOTE = {}


class RemoteFetchTimeout(Exception):
    pass


def _public_ip(raw: str):
    ip = ipaddress.ip_address(raw)
    if not ip.is_global or ip.is_multicast or getattr(ip, "is_site_local", False):
        raise ValueError(f"non-public address {ip}")
    if isinstance(ip, ipaddress.IPv6Address) and ip in ipaddress.IPv6Network("64:ff9b::/96"):
        embedded = ipaddress.IPv4Address(int(ip) & 0xffffffff)
        if not embedded.is_global or embedded.is_multicast:
            raise ValueError(f"non-public address {ip}")
    return ip


def _public_host(url: str) -> None:
    parts = urllib.parse.urlsplit(url)
    if parts.scheme not in ("http", "https") or not parts.hostname:
        raise ValueError("unsupported remote URL")
    port = parts.port or (443 if parts.scheme == "https" else 80)
    try:
        literal = ipaddress.ip_address(parts.hostname)
    except ValueError:
        literal = None
    if literal is not None:
        _public_ip(parts.hostname)
        PINNED_REMOTE[(parts.hostname.lower().rstrip("."), port)] = [str(literal)]
        return
    result = []
    done = threading.Event()

    def resolve():
        try:
            result.append(socket.getaddrinfo(parts.hostname, port, type=socket.SOCK_STREAM))
        except Exception as exc:
            result.append(exc)
        finally:
            done.set()

    threading.Thread(target=resolve, daemon=True).start()
    remaining = min(REMOTE_TIMEOUT, REMOTE_DEADLINE - time.monotonic()) if REMOTE_DEADLINE is not None else REMOTE_TIMEOUT
    if not done.wait(max(0, remaining)):
        raise RemoteFetchTimeout("remote DNS lookup timed out")
    addresses = result[0]
    if isinstance(addresses, Exception):
        raise ValueError(f"cannot resolve host: {addresses}") from addresses
    if not addresses:
        raise ValueError("host has no addresses")
    for address in addresses:
        _public_ip(address[4][0])
    PINNED_REMOTE[(parts.hostname.lower().rstrip("."), port)] = [address[4][0] for address in addresses]


class _PublicRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        _public_host(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _PublicRedirect)


def _fetch_remote(url: str):
    """(status, headers, body) or raise; bounded across all resources."""
    PINNED_REMOTE.clear()
    _public_host(url)
    remaining = REMOTE_DEADLINE - time.monotonic()
    if remaining <= 0:
        raise TimeoutError(f"remote fetch budget of {REMOTE_BUDGET:g}s exhausted")
    req = urllib.request.Request(url, headers={"User-Agent": "carve-pdf"})
    deadline = min(REMOTE_DEADLINE, time.monotonic() + REMOTE_TIMEOUT)
    original_connect = socket.create_connection

    def pinned_connect(address, timeout=socket._GLOBAL_DEFAULT_TIMEOUT, source_address=None, **kwargs):
        host, port = address
        ips = PINNED_REMOTE.get((host.lower().rstrip("."), port))
        if ips is None:
            raise ValueError(f"remote host was not validated: {host}")
        for ip in ips:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RemoteFetchTimeout("remote fetch time budget exhausted")
            try:
                return original_connect((ip, port), min(timeout, remaining) if isinstance(timeout, (int, float)) else remaining, source_address, **kwargs)
            except OSError as exc:
                last_error = exc
        raise last_error

    socket.create_connection = pinned_connect
    try:
        resp = _opener.open(req, timeout=min(REMOTE_TIMEOUT, remaining))
    finally:
        socket.create_connection = original_connect
    with resp:
        length = resp.headers.get("Content-Length")
        if length and length.isdigit() and int(length) > REMOTE_MAX_BYTES:
            raise ValueError(f"{length} bytes is over the {REMOTE_MAX_BYTES}-byte limit")
        body = b""
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("remote fetch time budget exhausted")
            sock = getattr(getattr(resp, "fp", None), "raw", None)
            if sock is not None and hasattr(sock, "_sock"):
                sock._sock.settimeout(remaining)
            chunk = resp.read(65536)
            if not chunk:
                break
            body += chunk
            if len(body) > REMOTE_MAX_BYTES:
                raise ValueError(f"over the {REMOTE_MAX_BYTES}-byte limit")
        headers = [
            {"name": k, "value": v} for k, v in resp.headers.items()
            if k.lower() in ("content-type", "cache-control")
        ]
        return resp.status, headers, body


def fetch_remote(url: str):
    global REMOTE_DEADLINE
    if REMOTE_DEADLINE is None:
        REMOTE_DEADLINE = time.monotonic() + REMOTE_BUDGET
    remaining = REMOTE_DEADLINE - time.monotonic()
    if remaining <= 0:
        raise TimeoutError(f"remote fetch budget of {REMOTE_BUDGET:g}s exhausted")

    def expired(_signum, _frame):
        if remaining <= REMOTE_TIMEOUT:
            raise RemoteFetchTimeout(f"remote fetch budget of {REMOTE_BUDGET:g}s exhausted")
        raise RemoteFetchTimeout(f"remote fetch took longer than {REMOTE_TIMEOUT:g}s")

    previous_handler = signal.signal(signal.SIGALRM, expired)
    previous_timer = signal.setitimer(signal.ITIMER_REAL, min(remaining, REMOTE_TIMEOUT))
    try:
        return _fetch_remote(url)
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, previous_handler)
        if previous_timer[0] > 0:
            signal.setitimer(signal.ITIMER_REAL, previous_timer[0], previous_timer[1])


def pdf_string(text: str) -> bytes:
    """A PDF text string: UTF-16BE with a byte-order mark, hex-encoded."""
    return b"<FEFF" + text.encode("utf-16-be").hex().upper().encode("ascii") + b">"


def with_date(pdf: bytes, date: bytes) -> bytes:
    """Set the Info dates in place. The length must match, or the xref offsets move."""
    info = re.search(rb"/Info\s+(\d+\s+\d+)\s+R", pdf[-2048:])
    found = info and re.search(rb"(?:^|[\r\n])" + info.group(1) + rb"\s+obj\s*<<.*?>>\s*endobj", pdf, re.S)
    if found:
        entry = re.compile(rb"(/(?:CreationDate|ModDate)\s*\()(D:\d{14}\+00'00')(?=\))")
        body, count = entry.subn(lambda m: m.group(1) + date, found.group(0))
        if count == 2 and len(body) == len(found.group(0)):
            return pdf[:found.start()] + body + pdf[found.end():]
    _note("SOURCE_DATE_EPOCH not applied: unexpected PDF date format")
    return pdf


def with_author(pdf: bytes, author: str) -> bytes:
    """Append an incremental update that adds /Author to the Info dictionary.

    Chrome writes a classic xref table and trailer; anything else is left alone.
    """
    tail = pdf[-2048:]
    trailer = re.search(rb"trailer\s*<<(.*?)>>\s*startxref\s*(\d+)\s*%%EOF\s*$", tail, re.S)
    if not trailer:
        return pdf
    dict_text, prev = trailer.group(1), trailer.group(2)
    size = re.search(rb"/Size\s+(\d+)", dict_text)
    root = re.search(rb"/Root\s+(\d+\s+\d+\s+R)", dict_text)
    info = re.search(rb"/Info\s+(\d+)\s+(\d+)\s+R", dict_text)
    if not (size and root and info):
        return pdf
    num, gen = info.group(1), info.group(2)
    old = re.search(rb"(?:^|[\r\n])" + num + rb"\s+" + gen + rb"\s+obj\s*<<(.*?)>>\s*endobj", pdf, re.S)
    entries = re.sub(rb"/Author\s*(\([^)]*\)|<[^>]*>)", b"", old.group(1)) if old else b""
    body = pdf if pdf.endswith(b"\n") else pdf + b"\n"
    offset = len(body)
    obj = num + b" " + gen + b" obj\n<<" + entries + b"/Author " + pdf_string(author) + b">>\nendobj\n"
    xref_at = offset + len(obj)
    xref = (b"xref\n" + num + b" 1\n" + b"%010d %05d n \n" % (offset, int(gen)))
    trailer_out = (b"trailer\n<</Size " + size.group(1) + b" /Root " + root.group(1)
                   + b" /Info " + num + b" " + gen + b" R /Prev " + prev + b">>\n"
                   + b"startxref\n" + str(xref_at).encode() + b"\n%%EOF\n")
    return body + obj + xref + trailer_out


def chrome_flags() -> list:
    flags = [
        "--headless=new", "--disable-gpu", "--no-first-run",
        "--no-default-browser-check", "--disable-background-networking",
        "--disable-component-update",
    ]
    # Chrome refuses to start as root with its sandbox on, so root (a container)
    # is the one case that drops it. CARVE_CHROME_NO_SANDBOX=1 is the escape
    # hatch for a host whose kernel cannot provide one.
    as_root = hasattr(os, "geteuid") and os.geteuid() == 0
    if as_root or os.environ.get("CARVE_CHROME_NO_SANDBOX") == "1":
        flags.append("--no-sandbox")
    return flags


port = free_port()
profile = tempfile.mkdtemp(prefix="carve-pdf-cdp-")
atexit.register(shutil.rmtree, profile, ignore_errors=True)
BROWSER = find_chrome()
USE_CSS_MARGINS = CSS_MARGINS and not SNAPSHOT and supports_margin_boxes(BROWSER)
chrome = subprocess.Popen(
    [
        BROWSER, *chrome_flags(),
        f"--remote-debugging-port={port}", "--remote-allow-origins=*",
        f"--user-data-dir={profile}", "about:blank",
    ],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
)

ws = None
try:
    ws = websocket.create_connection(
        wait_for_page_ws(port, chrome, "print_cdp.py"), max_size=None, timeout=30
    )
    ws.settimeout(30)
    mid = 0
    events = []
    reported_errors = set()

    def on_browser_error(msg):
        method = msg.get("method")
        params = msg.get("params", {})
        if method == "Runtime.consoleAPICalled" and params.get("type") == "error":
            detail = " ".join(str(arg.get("value", arg.get("description", ""))) for arg in params.get("args", []))
        elif method == "Runtime.exceptionThrown":
            detail = params.get("exceptionDetails", {}).get("text", "")
            exception = params.get("exceptionDetails", {}).get("exception", {})
            detail = exception.get("description", detail)
        elif method == "Log.entryAdded" and params.get("entry", {}).get("level") == "error":
            detail = params["entry"].get("text", "")
        else:
            return
        detail = str(detail).strip().splitlines()
        detail = re.sub(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]", "", detail[0][:300]) if detail else ""
        if detail and detail not in reported_errors:
            reported_errors.add(detail)
            print(f"crv2pdf: warning: {detail}", file=sys.stderr)

    def send(method, params=None):
        global mid
        mid += 1
        ws.send(json.dumps({"id": mid, "method": method, "params": params or {}}))
        return mid

    def on_paused(params):
        rid, url = params["requestId"], params["request"]["url"]
        scheme = urllib.parse.urlsplit(url).scheme.lower()
        if scheme in ("data", "blob") or (scheme == "file" and file_allowed(url)):
            send("Fetch.continueRequest", {"requestId": rid})
            return
        if scheme in ("http", "https") and ALLOW_REMOTE:
            try:
                status, headers, body = fetch_remote(url)
            except Exception as exc:
                _note(f"remote resource not loaded ({exc}): {_short(url)}")
                send("Fetch.failRequest", {"requestId": rid, "errorReason": "Failed"})
                return
            send("Fetch.fulfillRequest", {
                "requestId": rid, "responseCode": status, "responseHeaders": headers,
                "body": base64.b64encode(body).decode("ascii"),
            })
            return
        why = "remote resource (pass --allow-remote to load it)" if scheme in ("http", "https") \
            else "file outside the document directory" if scheme == "file" \
            else f"{scheme}: resource"
        _note(f"blocked {why}: {_short(url)}")
        send("Fetch.failRequest", {"requestId": rid, "errorReason": "BlockedByClient"})

    def recv():
        """The next message that is not an intercepted request."""
        while True:
            msg = json.loads(ws.recv())
            if msg.get("method") == "Fetch.requestPaused":
                on_paused(msg["params"])
                continue
            on_browser_error(msg)
            return msg

    def cmd(method, params=None):
        want = send(method, params)
        while True:
            msg = recv()
            if "method" in msg:
                events.append(msg)
                continue
            if msg.get("id") != want:
                continue  # replies to fire-and-forget Fetch calls
            if "error" in msg:
                raise RuntimeError(f"CDP {method} failed: {msg['error']}")
            return msg.get("result", {})

    # Interception is on before the document is requested, so nothing it
    # references loads unchecked.
    cmd("Fetch.enable", {"patterns": [{"urlPattern": "*", "requestStage": "Request"}]})
    cmd("Page.enable")
    cmd("Runtime.enable")
    cmd("Log.enable")
    if SNAPSHOT:
        cmd("Emulation.setDeviceMetricsOverride", {
            "width": 794, "height": 1123, "deviceScaleFactor": 2, "mobile": False,
        })
        cmd("Emulation.setEmulatedMedia", {"media": "print"})
    cmd("Page.navigate", {"url": HTML.as_uri()})

    # Wait for the load event rather than a fixed sleep, so all resources settle.
    got_load = any(e.get("method") == "Page.loadEventFired" for e in events)
    load_deadline = time.time() + 30
    while not got_load and time.time() < load_deadline:
        try:
            evt = recv()
        except Exception:
            break
        if evt.get("method") == "Page.loadEventFired":
            got_load = True
    if not got_load:
        time.sleep(0.5)  # fallback: give layout a moment

    # Await any async client rendering (e.g. Mermaid sets window.__carveReady).
    # Resolves immediately when the promise is absent.
    try:
        ws.settimeout(READY_TIMEOUT + 2)
        ready = cmd("Runtime.evaluate", {
            "expression": f"Promise.race([Promise.resolve(window.__carveReady).then(()=>true).catch(e=>{{console.error(e);return true}}),new Promise(r=>setTimeout(()=>r(false),{int(READY_TIMEOUT * 1000)}))])",
            "awaitPromise": True,
            "returnByValue": True,
            "timeout": int(READY_TIMEOUT * 1000) + 1000,
        })
        if ready.get("result", {}).get("value") is False:
            print(f"crv2pdf: warning: math or diagram rendering timed out after {READY_TIMEOUT:g}s", file=sys.stderr)
    except Exception as exc:
        print(f"crv2pdf: warning: math or diagram wait failed: {exc}", file=sys.stderr)
    finally:
        ws.settimeout(30)

    if SNAPSHOT:
        if SNAPSHOT_IMAGES:
            fonts = cmd("Runtime.evaluate", {
                "expression": f"Promise.race([document.fonts.ready.then(() => true), new Promise(r => setTimeout(() => r(false), {int(READY_TIMEOUT * 1000)}))])",
                "awaitPromise": True, "returnByValue": True,
            })
            if fonts.get("result", {}).get("value") is not True:
                raise RuntimeError("CDP snapshot fonts did not finish loading")
            targets = cmd("Runtime.evaluate", {
                "expression": """(() => {
                    const selectors = 'pre.mermaid, div.graphviz, div.wavedrom, div.abc, div.vega-lite, .katex-display, .katex, .plantuml svg, svg.plantuml, img[src^="data:image/svg+xml,"]';
                    const kinds = {mermaid:'Mermaid diagram', graphviz:'Graphviz diagram',
                        wavedrom:'WaveDrom diagram', abc:'ABC music', 'vega-lite':'Vega-Lite chart',
                        plantuml:'PlantUML diagram'};
                    const result = [];
                    document.querySelectorAll('.katex').forEach(el => {
                        if (!el.closest('.katex-display')) el.style.whiteSpace = 'nowrap';
                    });
                    document.querySelectorAll('.katex-display').forEach(el => {
                        const content = el.querySelector('.katex');
                        if (content && content.scrollWidth > el.clientWidth)
                            el.style.textAlign = 'left';
                    });
                    for (const el of document.querySelectorAll(selectors)) {
                        if (el.closest('[data-carve-shot]')) continue;
                        const math = el.classList.contains('katex') || el.classList.contains('katex-display');
                        if (el.classList.contains('katex') && el.closest('.katex-display')) continue;
                        if (!math && el.classList.contains('mermaid') && !el.querySelector('svg')) continue;
                        if (!math && el.classList.contains('vega-lite') &&
                            !el.matches('.vega-embed') && !el.querySelector('.vega-embed')) continue;
                        let kind = Object.keys(kinds).find(name => el.classList.contains(name));
                        if (!math && !kind) kind = 'plantuml';
                        const box = el.getBoundingClientRect();
                        const contentEl = el.classList.contains('katex-display') ? el.querySelector('.katex') : null;
                        const content = contentEl?.getBoundingClientRect();
                        const contentRight = content ? Math.max(content.right, content.left + contentEl.scrollWidth) : 0;
                        const rect = content ? {
                            left: Math.min(box.left, content.left), top: Math.min(box.top, content.top),
                            right: Math.max(box.right, contentRight), bottom: Math.max(box.bottom, content.bottom),
                            width: Math.max(box.right, contentRight) - Math.min(box.left, content.left),
                            height: Math.max(box.bottom, content.bottom) - Math.min(box.top, content.top),
                        } : box;
                        if (!rect.width || !rect.height) continue;
                        const style = getComputedStyle(el);
                        const caption = el.closest('figure')?.querySelector('figcaption')?.textContent?.trim();
                        const title = el.querySelector('title')?.textContent?.trim();
                        const alt = math
                            ? (el.querySelector('annotation[encoding="application/x-tex"]')?.textContent || el.textContent?.trim() || 'Math formula')
                            : (el.getAttribute('aria-label') || el.getAttribute('alt') || el.getAttribute('title') || caption || title || kinds[kind]);
                        let baseline = null;
                        if (math && !el.classList.contains('katex-display')) {
                            const probe = document.createElement('span');
                            probe.style.cssText = 'display:inline-block;width:0;height:0;padding:0;margin:0;border:0';
                            el.before(probe);
                            baseline = probe.getBoundingClientRect().bottom;
                            probe.remove();
                        }
                        const id = String(result.length);
                        el.dataset.carveShot = id;
                        const x = Math.floor(rect.left + scrollX), y = Math.floor(rect.top + scrollY);
                        result.push({id, x, y, width:Math.ceil(rect.right + scrollX) - x,
                            height:Math.ceil(rect.bottom + scrollY) - y,
                            cssWidth:rect.width, cssHeight:rect.height, className:el.getAttribute('class') || '',
                            alt, display:style.display, margin:style.margin,
                            verticalAlign:baseline === null ? null : -(rect.bottom - baseline)});
                    }
                    return result;
                })()""",
                "returnByValue": True,
            })
            if "exceptionDetails" in targets:
                raise RuntimeError(f"CDP image target discovery failed: {targets['exceptionDetails']}")
            shots = []
            for target in targets.get("result", {}).get("value", []):
                shot = cmd("Page.captureScreenshot", {
                    "format": "png", "captureBeyondViewport": True,
                    "clip": {"x": target["x"], "y": target["y"],
                             "width": target["width"], "height": target["height"], "scale": 1},
                })
                shots.append((target, shot["data"]))
            for target, data in shots:
                payload = json.dumps({"target": target, "data": data})
                replaced = cmd("Runtime.evaluate", {
                    "expression": """((item) => {
                        const el = document.querySelector(`[data-carve-shot="${item.target.id}"]`);
                        if (!el) return false;
                        const img = document.createElement('img');
                        img.src = 'data:image/png;base64,' + item.data;
                        img.className = (item.target.className + ' carve-static-image').trim();
                        img.alt = item.target.alt;
                        img.style.width = item.target.cssWidth + 'px';
                        img.style.height = item.target.cssHeight + 'px';
                        if (item.target.verticalAlign !== null) {
                            img.style.verticalAlign = item.target.verticalAlign + 'px';
                        } else {
                            img.style.display = 'block';
                            img.style.margin = item.target.margin;
                        }
                        el.replaceWith(img);
                        return true;
                    })(""" + payload + ")",
                    "returnByValue": True,
                })
                if replaced.get("result", {}).get("value") is not True:
                    raise RuntimeError(f"CDP image replacement failed for target {target['id']}")
            cmd("Runtime.evaluate", {
                "expression": "document.querySelectorAll('style').forEach(style => { if (style.textContent.includes('.katex .katex-mathml')) style.remove(); })",
            })
        result = cmd("Runtime.evaluate", {
            "expression": """(() => {
                for (const canvas of document.querySelectorAll('canvas')) {
                    const rect = canvas.getBoundingClientRect();
                    const img = document.createElement('img');
                    img.src = canvas.toDataURL('image/png');
                    img.id = canvas.id;
                    img.className = canvas.className;
                    img.style.cssText = canvas.style.cssText;
                    img.style.width = `${rect.width}px`;
                    img.style.height = `${rect.height}px`;
                    const label = canvas.getAttribute('aria-label');
                    const labelledBy = canvas.getAttribute('aria-labelledby');
                    img.alt = label || (labelledBy ? labelledBy.split(/\\s+/).map(id =>
                        document.getElementById(id)?.textContent?.trim() || '').join(' ').trim() : '') ||
                        (canvas.getAttribute('role') === 'img' ? canvas.getAttribute('title') || '' : '');
                    canvas.replaceWith(img);
                }
                document.querySelectorAll('script').forEach(script => script.remove());
                return '<!DOCTYPE html>\\n' + document.documentElement.outerHTML;
            })()""",
            "returnByValue": True,
        })
        if "exceptionDetails" in result or not isinstance(result.get("result", {}).get("value"), str):
            raise RuntimeError(f"CDP snapshot failed: {result.get('exceptionDetails', result)}")
        content = result["result"]["value"]
        tmp = None
        try:
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=PDF.parent,
                                             prefix=f".{PDF.name}.", suffix=".tmp", delete=False) as output:
                tmp = Path(output.name)
                output.write(content)
            os.replace(tmp, PDF)
        finally:
            if tmp is not None:
                tmp.unlink(missing_ok=True)
        print(f"wrote {PDF}")
    else:
        result = cmd("Page.printToPDF", {
            "printBackground": True,
            "preferCSSPageSize": True,
            "displayHeaderFooter": (DISPLAY_FOOTER or bool(HEADER_TEXT)) and not USE_CSS_MARGINS,
            "headerTemplate": HEADER,
            "footerTemplate": FOOTER if DISPLAY_FOOTER else "<span></span>",
            "generateDocumentOutline": True,
        })
        pdf_bytes = base64.b64decode(result["data"])
        if SOURCE_DATE:
            pdf_bytes = with_date(pdf_bytes, SOURCE_DATE)
        if AUTHOR:
            pdf_bytes = with_author(pdf_bytes, AUTHOR)

        # Atomic write: temp then replace, so a failure never leaves a partial PDF.
        tmp = PDF.with_suffix(PDF.suffix + ".tmp")
        tmp.write_bytes(pdf_bytes)
        os.replace(tmp, PDF)
        print(f"wrote {PDF}")
finally:
    if ws is not None:
        try:
            ws.close()
        except Exception:
            pass
    chrome.terminate()
    try:
        chrome.wait(timeout=5)
    except Exception:
        chrome.kill()
