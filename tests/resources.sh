#!/usr/bin/env bash
#
# Resource containment gate.
#
# A document may load images from its own directory and nothing else: not a
# sibling directory, not an absolute path, not a symlink that leads out, and no
# remote URL unless --allow-remote is given. Relative links and the --html output
# must not carry the build machine's paths either.
#
# Counts embedded images with pdfimages, so each case is its own one-image
# document. Skips (and says so) without Chrome, websocket-client or poppler.
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
SERVER_PID=""
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

pass=0; fail=0; skip=0
ok()   { echo "  ok   - $1"; pass=$((pass+1)); }
bad()  { echo "  FAIL - $1"; fail=$((fail+1)); }
skipd(){ echo "  skip - $1"; skip=$((skip+1)); }
has()  { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }
hasnt(){ if grep -qF -- "$3" "$2"; then bad "$1 (unexpected: $3)"; else ok "$1"; fi; }

have_chrome() {
  [ -n "${CHROME_BIN:-}" ] && command -v "$CHROME_BIN" >/dev/null 2>&1 && return 0
  command -v google-chrome >/dev/null 2>&1 || command -v chromium >/dev/null 2>&1 \
    || command -v chromium-browser >/dev/null 2>&1
}

png() {  # png <path>: a valid 2x2 PNG
  python3 - "$1" <<'PY'
import struct, sys, zlib
def chunk(t, d):
    return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
raw = b"".join(b"\x00" + b"\xff\x00\x00" * 2 for _ in range(2))
data = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
open(sys.argv[1], "wb").write(data)
PY
}

DOC="$WORK/doc"
mkdir -p "$DOC/img" "$WORK/secret"
png "$DOC/img/ok.png"
png "$WORK/secret/secret.png"
ln -s ../../secret/secret.png "$DOC/img/link.png"

printf '# OK\n\n![ok](img/ok.png)\n' > "$DOC/ok.crv"
printf '# Traversal\n\n![trav](../secret/secret.png)\n' > "$DOC/trav.crv"
printf '# Absolute\n\n![abs](%s)\n' "$WORK/secret/secret.png" > "$DOC/abs.crv"
printf '# Symlink\n\n![link](img/link.png)\n' > "$DOC/symlink.crv"
printf '# Links\n\nSee [chapter two](chapter2.crv), [root](/etc/passwd) and [top](#links).\n' > "$DOC/links.crv"
printf '# Odd links\n\n[unsafe](javascript:alert(1)) and [host](//example.com/x)\n' > "$DOC/oddlinks.crv"
printf '# Srcset\n\n![set](missing.png){srcset="img/ok.png 1x"}\n' > "$DOC/srcset.crv"

images() {  # images <pdf>: embedded 2x2 test images (Chrome's broken-image icon is not one)
  pdfimages -list "$1" 2>/dev/null | awk 'NR > 2 && $3 == "image" && $4 == 2 && $5 == 2' | grep -c . || true
}

if python3 - "$HERE/lib/print_cdp.py" <<'PYREMOTE'
import ast, ipaddress, pathlib, sys, threading, time, urllib.parse, urllib.request
source = pathlib.Path(sys.argv[1]).read_text()
module = ast.parse(source)
selected = [node for node in module.body if isinstance(node, (ast.FunctionDef, ast.ClassDef))
            and node.name in ("RemoteFetchTimeout", "_public_ip", "_public_host", "_PublicRedirect", "_fetch_remote", "fetch_remote")]
class FakeSocket:
    SOCK_STREAM = 1
    _GLOBAL_DEFAULT_TIMEOUT = object()
    @staticmethod
    def getaddrinfo(host, port, **kwargs):
        if host == "slow.example":
            time.sleep(2)
        if host == "bad.example":
            raise UnicodeError("invalid host")
        return [(None, None, None, None, (host, port))]
    @staticmethod
    def create_connection(*args, **kwargs):
        raise AssertionError("the slow opener should not connect")
namespace = {"socket": FakeSocket, "ipaddress": ipaddress, "urllib": urllib, "PINNED_REMOTE": {},
             "time": time, "REMOTE_DEADLINE": None, "REMOTE_BUDGET": 0,
             "REMOTE_TIMEOUT": 1, "REMOTE_MAX_BYTES": 1024, "signal": __import__("signal"),
             "threading": threading}
exec(compile(ast.Module(body=selected, type_ignores=[]), sys.argv[1], "exec"), namespace)
check = namespace["_public_host"]
for host in ("127.0.0.1", "10.0.0.1", "169.254.1.1", "0.0.0.0", "224.0.0.1", "::1", "64:ff9b::a00:1", "fec0::1"):
    try:
        check(f"http://[{host}]/" if ":" in host else f"http://{host}/")
    except ValueError:
        pass
    else:
        raise AssertionError(f"accepted non-public {host}")
check("https://93.184.215.14/")
try:
    check("https://bad.example/")
except ValueError:
    pass
else:
    raise AssertionError("invalid DNS name did not fail cleanly")
namespace["REMOTE_DEADLINE"] = time.monotonic() + 0.1
started = time.monotonic()
try:
    check("https://slow.example/")
except namespace["RemoteFetchTimeout"]:
    pass
else:
    raise AssertionError("a stalled DNS lookup ignored its budget")
assert time.monotonic() - started < 1, "a stalled DNS lookup took too long"
namespace["REMOTE_DEADLINE"] = None
handler = namespace["_PublicRedirect"]()
request = urllib.request.Request("https://93.184.215.14/")
try:
    handler.redirect_request(request, None, 302, "Found", {}, "http://127.0.0.1/private.png")
except ValueError:
    pass
else:
    raise AssertionError("accepted redirect to loopback")
try:
    namespace["fetch_remote"]("https://93.184.215.14/unused.png")
except TimeoutError:
    pass
else:
    raise AssertionError("ignored exhausted remote budget")
class SlowOpener:
    def open(self, request, timeout):
        time.sleep(2)
namespace["_opener"] = SlowOpener()
namespace["REMOTE_DEADLINE"] = None
namespace["REMOTE_BUDGET"] = 0.2
started = time.monotonic()
try:
    namespace["fetch_remote"]("http://93.184.215.14/unused.png")
except namespace["RemoteFetchTimeout"]:
    pass
else:
    raise AssertionError("a stalled remote fetch ignored its budget")
assert time.monotonic() - started < 1, "a stalled remote fetch took too long"
PYREMOTE
then ok "remote hosts and redirects require public addresses"
else bad "remote hosts and redirects require public addresses"; fi

echo "== resources: --html output carries no host paths =="
"$HERE/crv2pdf.sh" --html "$DOC/links.crv" "$WORK/links.html" >/dev/null 2>&1
hasnt "--html has no <base>"                 "$WORK/links.html" "<base"
hasnt "--html names no build directory"      "$WORK/links.html" "$WORK"
has   "a relative link stays relative"       "$WORK/links.html" 'href="chapter2.crv"'
"$HERE/crv2pdf.sh" --html --link-base https://example.org/docs/ "$DOC/links.crv" "$WORK/links-base.html" >/dev/null 2>&1
has   "--link-base resolves a relative link" "$WORK/links-base.html" 'href="https://example.org/docs/chapter2.crv"'
has   "--link-base leaves a fragment alone"  "$WORK/links-base.html" 'href="#links"'
"$HERE/crv2pdf.sh" --html "$DOC/ok.crv" "$WORK/ok.html" >/dev/null 2>&1
has   "an image src stays relative in --html" "$WORK/ok.html" 'src="img/ok.png"'

# srcset candidates are rewritten one by one; a data: URL's comma is not a separator.
printf '<p><img src="a.png" srcset="data:image/png;base64,AA,BB= 1x, img/b.png 2x"></p>' > "$WORK/set.frag"
echo '{}' > "$WORK/set.json"
python3 "$HERE/lib/wrap.py" --print "$WORK/set.frag" "$WORK/set.json" "$DOC" "$WORK/set.html" >/dev/null 2>&1
has   "a data: srcset candidate survives intact"  "$WORK/set.html" 'srcset="data:image/png;base64,AA,BB= 1x, file://'
has   "a relative srcset candidate is rewritten" "$WORK/set.html" '/doc/img/b.png 2x"'
printf '<p><img src="a%%20b.svg?rev=2&amp;x=1#svgView(viewBox(0,0,9,9))" srcset="a.svg#left 1x, a.svg#right 2x"></p>' > "$WORK/view.frag"
python3 "$HERE/lib/wrap.py" --print "$WORK/view.frag" "$WORK/set.json" "$DOC" "$WORK/view.html" >/dev/null 2>&1
has   "an image src keeps its query and fragment" "$WORK/view.html" '/doc/a%20b.svg?rev=2&amp;x=1#svgView(viewBox(0,0,9,9))"'
has   "a srcset candidate keeps its fragment" "$WORK/view.html" '/doc/a.svg#left 1x, file://'
has   "a later srcset candidate keeps its fragment" "$WORK/view.html" '/doc/a.svg#right 2x"'

echo "== resources: printed PDF =="
if ! have_chrome; then
  skipd "no Chrome binary - resource containment is UNMEASURED"
elif ! python3 -c 'import websocket' 2>/dev/null; then
  skipd "no websocket-client - resource containment is UNMEASURED"
elif ! command -v pdfimages >/dev/null 2>&1; then
  skipd "no pdfimages (poppler-utils) - resource containment is UNMEASURED"
else
  "$HERE/crv2pdf.sh" "$DOC/ok.crv" "$WORK/ok.pdf" > "$WORK/ok.out" 2>&1
  if [ "$(images "$WORK/ok.pdf")" = "1" ]; then ok "an image beside the document is embedded"
  else bad "an image beside the document is embedded (saw $(images "$WORK/ok.pdf"); $(tr '\n' ' ' < "$WORK/ok.out"))"; fi

  for case in trav abs symlink; do
    "$HERE/crv2pdf.sh" "$DOC/$case.crv" "$WORK/$case.pdf" > "$WORK/$case.out" 2>&1
    if [ ! -s "$WORK/$case.pdf" ]; then bad "$case: the document still prints"
    elif [ "$(images "$WORK/$case.pdf")" = "0" ]; then ok "$case: an image outside the document directory is refused"
    else bad "$case: an image outside the document directory is refused"; fi
    has "$case: the refusal is reported" "$WORK/$case.out" "blocked"
  done

  "$HERE/crv2pdf.sh" "$DOC/links.crv" "$WORK/links.pdf" >/dev/null 2>&1
  if grep -aq "file:" "$WORK/links.pdf"; then bad "the PDF carries no file: link"
  else ok "the PDF carries no file: link"; fi

  # A sanitized (emptied) href and a protocol-relative one both resolved against
  # the temporary page, i.e. into file: URLs naming the build directory.
  "$HERE/crv2pdf.sh" "$DOC/oddlinks.crv" "$WORK/oddlinks.pdf" >/dev/null 2>&1
  if grep -aq "file:" "$WORK/oddlinks.pdf"; then bad "an emptied or protocol-relative link is no file: link"
  else ok "an emptied or protocol-relative link is no file: link"; fi
  if grep -aq "https://example.com/x" "$WORK/oddlinks.pdf"; then ok "a protocol-relative link prints as https"
  else bad "a protocol-relative link prints as https"; fi

  "$HERE/crv2pdf.sh" --link-base https://example.org/docs/ "$DOC/oddlinks.crv" "$WORK/oddlinks-base.pdf" >/dev/null 2>&1
  if grep -aq "file:" "$WORK/oddlinks-base.pdf"; then bad "with --link-base, a protocol-relative link is no file: link"
  else ok "with --link-base, a protocol-relative link is no file: link"; fi

  "$HERE/crv2pdf.sh" "$DOC/srcset.crv" "$WORK/srcset.pdf" > "$WORK/srcset.out" 2>&1
  if [ "$(images "$WORK/srcset.pdf")" = "1" ]; then ok "a relative srcset candidate loads from the document directory"
  else bad "a relative srcset candidate loads from the document directory ($(tr '\n' ' ' < "$WORK/srcset.out"))"; fi

  mkdir -p "$WORK/style-assets"
  png "$WORK/style-assets/used.png"
  png "$WORK/style-assets/unused.png"
  printf '<img src="%s"><img src="%s">\n' \
    "$(python3 - "$WORK/style-assets/used.png" <<'PYURL'
import pathlib, sys
print(pathlib.Path(sys.argv[1]).as_uri())
PYURL
)" "$(python3 - "$WORK/style-assets/unused.png" <<'PYURL'
import pathlib, sys
print(pathlib.Path(sys.argv[1]).as_uri())
PYURL
)" > "$WORK/exact.html"
  python3 "$HERE/lib/print_cdp.py" "$WORK/exact.html" "$WORK/exact.pdf" --allow-file "$WORK/style-assets/used.png" > "$WORK/exact.out" 2>&1
  if [ "$(images "$WORK/exact.pdf")" = "1" ]; then ok "only the named CSS asset loads"
  else bad "only the named CSS asset loads"; fi
  has "unnamed CSS sibling is blocked" "$WORK/exact.out" "blocked file outside"

  printf '<script>console.error();console.error("audit console signal");setTimeout(()=>{throw new Error("audit exception signal")},0)</script>' > "$WORK/console.html"
  python3 "$HERE/lib/print_cdp.py" "$WORK/console.html" "$WORK/console.pdf" > "$WORK/console.out" 2>&1
  [ -s "$WORK/console.pdf" ] && ok "browser error still writes PDF" || bad "browser error still writes PDF"
  has "browser console error is reported" "$WORK/console.out" "crv2pdf: warning: audit console signal"
  has "browser exception is reported" "$WORK/console.out" "audit exception signal"
  printf '<script>window.__carveReady=new Promise(()=>{})</script>' > "$WORK/timeout.html"
  CARVE_PDF_READY_TIMEOUT=1 python3 "$HERE/lib/print_cdp.py" "$WORK/timeout.html" "$WORK/timeout.pdf" > "$WORK/timeout.out" 2>&1
  [ -s "$WORK/timeout.pdf" ] && ok "render timeout still writes PDF" || bad "render timeout still writes PDF"
  has "render timeout is reported" "$WORK/timeout.out" "rendering timed out after 1s"

  printf '<img src="http://93.184.215.14/unused.png">' > "$WORK/budget.html"
  CARVE_PDF_REMOTE_BUDGET=0 python3 "$HERE/lib/print_cdp.py" "$WORK/budget.html" "$WORK/budget.pdf" --allow-remote > "$WORK/budget.out" 2>&1
  [ -s "$WORK/budget.pdf" ] && ok "remote budget exhaustion still writes PDF" || bad "remote budget exhaustion still writes PDF"
  has "remote budget exhaustion is reported" "$WORK/budget.out" "remote fetch budget of 0s exhausted"

  # A local server stands in for a remote host and records what it was asked for.
  python3 - "$WORK/srv" "$DOC/img/ok.png" > "$WORK/server.log" 2>&1 <<'PY' &
import http.server, socketserver, sys
root, image = sys.argv[1], sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        sys.stdout.write(self.path + "\n"); sys.stdout.flush()
        body = open(image, "rb").read()
        self.send_response(200)
        self.send_header("Content-Type", "image/png")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a):
        pass
class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
s = S(("127.0.0.1", 0), H)
open(root + ".port", "w").write(str(s.server_address[1]))
s.serve_forever()
PY
  SERVER_PID=$!
  for _ in $(seq 1 50); do [ -s "$WORK/srv.port" ] && break; sleep 0.1; done
  PORT="$(cat "$WORK/srv.port" 2>/dev/null)"
  if [ -z "$PORT" ]; then
    bad "local test server started"
  else
    printf '# Remote\n\n![remote](http://127.0.0.1:%s/pixel.png)\n\n[x]{style="background-image:url(http://127.0.0.1:%s/style.png)"}\n' "$PORT" "$PORT" > "$DOC/remote.crv"
    "$HERE/crv2pdf.sh" "$DOC/remote.crv" "$WORK/remote.pdf" > "$WORK/remote.out" 2>&1
    if [ -s "$WORK/server.log" ]; then bad "a remote image is not fetched by default (server saw: $(tr '\n' ' ' < "$WORK/server.log"))"
    else ok "a remote image is not fetched by default"; fi
    if [ "$(images "$WORK/remote.pdf")" = "0" ]; then ok "a remote image is not embedded by default"
    else bad "a remote image is not embedded by default"; fi

    "$HERE/crv2pdf.sh" --allow-remote "$DOC/remote.crv" "$WORK/remote-on.pdf" > "$WORK/remote-on.out" 2>&1
    if [ "$(images "$WORK/remote-on.pdf")" = "0" ]; then ok "--allow-remote refuses loopback images"
    else bad "--allow-remote refuses loopback images"; fi
    has "the loopback refusal is reported" "$WORK/remote-on.out" "non-public address"
    if [ ! -s "$WORK/server.log" ]; then ok "the private server receives no request"
    else bad "the private server receives a request"; fi
  fi
fi

echo "resources: passed $pass, failed $fail, skipped $skip"
[ "$fail" -eq 0 ]
