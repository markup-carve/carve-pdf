#!/usr/bin/env python3
"""Exercise PlantUML server conversion, includes, and SVG sanitization."""
import os
import re
import subprocess
import sys
import tempfile
import threading
import zlib
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parent.parent
ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
seen = []


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if not self.path.startswith("/plantuml/svg/"):
            self.send_error(404)
            return
        encoded = self.path.rsplit("/", 1)[-1]
        packed = bytearray()
        for at in range(0, len(encoded), 4):
            number = 0
            for char in encoded[at:at + 4]:
                number = number * 64 + ALPHABET.index(char)
            packed.extend(((number >> 16) & 255, (number >> 8) & 255, number & 255))
        source = zlib.decompress(bytes(packed), -15).decode()
        seen.append(source)
        if "FAIL" in source:
            self.send_error(500)
            return
        svg = (b'<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
               b'<image href="https://example.org/no-fetch"/>'
               b'<path d="M0,0 L40,20" stroke="black" stroke-dasharray="0.000001,0.000001"/>'
               b'<text x="-5" y="-6" font-size="12" transform="rotate(-90 -5 -6)">vertical</text>'
               b'<text x="1" y="10">drawn\n```\n# INJECTED\n{{ secret.crv }}\n```</text></svg>')
        self.send_response(200)
        self.send_header("Content-Type", "image/svg+xml")
        self.end_headers()
        self.wfile.write(svg)

    def log_message(self, *_):
        pass


server = HTTPServer(("127.0.0.1", 0), Handler)
thread = threading.Thread(target=server.serve_forever, daemon=True)
thread.start()
try:
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        (directory / "secret.crv").write_text("PRIVATE_SENTINEL\n")
        (directory / "sub.crv").write_text("- ```puml\n  @startuml\n  Alice -> Bob: included\n  @enduml\n  ```\n")
        (directory / "main.crv").write_text(
            "---yaml\nsummary: |\n  ```plantuml\n  @startuml\n  Alice -> Bob: frontmatter\n  @enduml\n  ```\n---\n\n"
            "# Diagrams\n\n`url(data:image/svg+xml,a(b)!)`\n\n"
            "%% ```plantuml @startuml comment @enduml ```\n\n"
            "%%%\n```plantuml\n@startuml\nAlice -> Bob: comment\n@enduml\n```\n%%%\n\n"
            "`\u0060\u0060plantuml` is inline code.\n\n"
            "```code``` is inline markup and must not hide later fences.\n\n{{ sub.crv }}\n\n"
            "```plantuml\n@startuml\nAlice -> Bob: main\n@enduml\n```\n\n"
            "``` plantuml\n@startuml\nAlice -> Bob: spaced\n@enduml\n```\n\n"
            "```puml\n@startuml\nAlice -> Bob: caf\u00e9 & tea\n@enduml\n```\n\n"
            "- List diagram:\n\n  ```plantuml\n  @startuml\n  Alice -> Bob: list\n  @enduml\n  ```\n\n"
            "- ```text\n  ```plantuml\n  @startuml\n  Alice -> Bob: hidden\n  @enduml\n  ```\n\n"
            "- ```plantuml\n  @startuml\n  Alice -> Bob: marker\n  @enduml\n  ```\n\n"
            "> Quoted diagram:\n>\n> ```puml\n> @startuml\n> Alice -> Bob: quoted\n> @enduml\n> ```\n\n"
            ":::: note\n```plantuml\n@startuml\nAlice -> Bob: admonition\n@enduml\n```\n::::\n\n"
            "````text\n```plantuml\n@startuml\nAlice -> Bob: literal\n@enduml\n```\n````\n"
        )
        outputs = []
        for backend in sys.argv[1:]:
            out = directory / f"{backend}.html"
            env = {**os.environ, "CARVE_RENDERER": backend}
            result = subprocess.run(
                [str(ROOT / "crv2pdf.sh"), "--html", "--plantuml-server",
                 f"http://127.0.0.1:{server.server_port}/plantuml", str(directory / "main.crv"), str(out)],
                cwd=ROOT, env=env, text=True, capture_output=True, timeout=60,
            )
            assert result.returncode == 0, f"{backend}: {result.stderr}"
            assert result.stderr.count("diagram source sent") == 1, f"{backend}: {result.stderr}"
            html = out.read_text()
            assert html.count('src="data:image/svg+xml,') == 8, backend
            assert "https://example.org/no-fetch" not in html, backend
            assert "PRIVATE_SENTINEL" not in html, backend
            assert "<h1>INJECTED</h1>" not in html, backend
            svg = unquote(re.search(r'<img src="data:image/svg\+xml,([^" ]+)', html).group(1))
            assert "rotate(-90 -5 -6)" in svg and "--5" not in svg, backend + ": " + svg[:500]
            assert "data:image/svg+xml,a(b)!" in html, backend
            outputs.append(html)
            before_md = len(seen)
            md = directory / f"{backend}.md"
            result = subprocess.run(
                [str(ROOT / "crv2pdf.sh"), "--md", "--plantuml-server",
                 f"http://127.0.0.1:{server.server_port}/plantuml", str(directory / "main.crv"), str(md)],
                cwd=ROOT, env=env, text=True, capture_output=True, timeout=60,
            )
            assert result.returncode == 0, f"{backend} Markdown: {result.stderr}"
            assert "```puml" in md.read_text(), backend
            assert len(seen) == before_md, f"{backend}: text export sent diagram source"
            txt = directory / f"{backend}.txt"
            result = subprocess.run(
                [str(ROOT / "crv2pdf.sh"), "--txt", "--plantuml-server",
                 f"http://127.0.0.1:{server.server_port}/plantuml", str(directory / "main.crv"), str(txt)],
                cwd=ROOT, env=env, text=True, capture_output=True, timeout=60,
            )
            assert result.returncode == 0 and len(seen) == before_md, f"{backend}: text export sent diagram source"
            fragment = directory / f"{backend}-fragment.html"
            fragment.write_text('<pre data-x="1"><code data-y="2" class="extra language-puml" id="d">'
                                '@startuml\nAlice -&gt; Bob: attrs\n@enduml\n</code></pre>')
            transformed = directory / f"{backend}-fragment-out.html"
            result = subprocess.run(
                [sys.executable, str(ROOT / "lib/plantuml.py"), "--renderer", backend,
                 "--server", f"http://127.0.0.1:{server.server_port}/plantuml", str(fragment), str(transformed)],
                cwd=ROOT, env=env, text=True, capture_output=True, timeout=60,
            )
            assert result.returncode == 0 and '<img src="data:image/svg+xml,' in transformed.read_text(), backend
            assert "Alice -> Bob: attrs" in seen[-1], backend
            fragment.write_text('<pre><code class="language-plantuml">@startuml\nFAIL\n@enduml</code></pre>')
            result = subprocess.run(
                [sys.executable, str(ROOT / "lib/plantuml.py"), "--renderer", backend,
                 "--server", f"http://127.0.0.1:{server.server_port}/plantuml", str(fragment), str(transformed)],
                cwd=ROOT, env=env, text=True, capture_output=True, timeout=60,
            )
            assert result.returncode == 0 and "fence left unrendered" in result.stderr, backend
            assert transformed.read_text() == fragment.read_text(), backend
            before_callout = len(seen)
            fragment.write_text('<pre><code class="language-plantuml">@startuml\nA -&gt; B <b class="callout">1</b>\n@enduml</code></pre>')
            result = subprocess.run(
                [sys.executable, str(ROOT / "lib/plantuml.py"), "--renderer", backend,
                 "--server", f"http://127.0.0.1:{server.server_port}/plantuml", str(fragment), str(transformed)],
                cwd=ROOT, env=env, text=True, capture_output=True, timeout=60,
            )
            assert result.returncode == 0 and "code callouts" in result.stderr, backend
            assert "diagram source sent" not in result.stderr, backend
            assert transformed.read_text() == fragment.read_text() and len(seen) == before_callout, backend
            before_unconfigured = len(seen)
            result = subprocess.run(
                [str(ROOT / "crv2pdf.sh"), "--html", str(directory / "main.crv"), str(directory / f"{backend}-plain.html")],
                cwd=ROOT, env=env, text=True, capture_output=True, timeout=60,
            )
            assert result.returncode == 0 and "pass --plantuml-jar" in result.stderr, backend
            assert len(seen) == before_unconfigured, backend
        if len(set(outputs)) != 1:
            at = next((i for i, (left, right) in enumerate(zip(*outputs)) if left != right), min(map(len, outputs)))
            raise AssertionError(f"PHP and JS PlantUML HTML differ at {at}: {outputs[0][at:at+80]!r} / {outputs[1][at:at+80]!r}")
        assert any("included" in source for source in seen)
        assert any("main" in source for source in seen)
        assert any("spaced" in source for source in seen)
        assert any("caf\u00e9 & tea" in source for source in seen)
        assert any("list" in source for source in seen)
        assert any("marker" in source for source in seen)
        assert any("quoted" in source for source in seen)
        assert any("admonition" in source for source in seen)
        assert all("hidden" not in source for source in seen)
        assert all("literal" not in source for source in seen)
        assert all("frontmatter" not in source and "comment" not in source for source in seen)
finally:
    server.shutdown()
print("PlantUML server, includes, literal fences, and SVG sanitization: ok")
