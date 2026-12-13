# carve-pdf

[![CI](https://github.com/markup-carve/carve-pdf/actions/workflows/ci.yml/badge.svg)](https://github.com/markup-carve/carve-pdf/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/markup-carve/carve-pdf)](https://github.com/markup-carve/carve-pdf/releases/latest)
[![License](https://img.shields.io/github/license/markup-carve/carve-pdf)](LICENSE)

Render Carve documents to paginated PDF through HTML and Chromium. The renderer uses the Carve 0.2 engines (carve-js and carve-php, pinned by release in `engine-pins.json`). See the [Carve documentation](https://markup-carve.github.io/carve/).

Features include citations and bibliographies, glossary links, indexes,
sanitized SVG image fences, math, Mermaid, charts, Graphviz, WaveDrom, ABC,
and Vega-Lite. Frontmatter can enable heading numbers and wiki links.
PlantUML requires an explicit jar or server. See [rendering](docs/rendering.md)
for dependencies and the D2 limitation.

Use `--css FILE` for a stylesheet, `carve-pdf.css` beside an input for project
defaults, or `--theme NAME|DIR` for a named visual theme. The
[styling guide](docs/guide.md#custom-styling) covers order, safe frontmatter
tokens, print classes, and page headers and footers.

## Install

```sh
make deps
make install
```

`make deps` installs the carve-php and carve-js versions that `engine-pins.json`
names into `_deps/`. `make check` warns when an engine in use differs from that
pin. Run `make deps` again after pulling a pin change.

## Usage

```sh
crv2pdf examples/demo.crv
```

Use `--html --static` (or `--static=vector`) for browsers, email, and e-books.
It renders diagrams and math in Chrome, converts chart canvases to PNG images,
and removes scripts. Use `--html --static=images` for PHP PDF engines: Chrome
also turns formulas and diagrams into PNG images. This avoids SVG and KaTeX
compatibility problems, but formulas and diagrams are no longer selectable and
the HTML file is larger. PHP engines can still lay out the same page differently.
Both modes need Chrome and Python `websocket-client` at build time.

In a container where Chromium cannot use its sandbox, run as a non-root user
with `CARVE_CHROME_NO_SANDBOX=1`. For example:

```sh
CARVE_CHROME_NO_SANDBOX=1 crv2pdf examples/demo.crv
```

## Language and print layout

Set frontmatter `lang` to `de`, `fr`, `es`, `nl`, or `it` to localize the byline and default page footer. English and unknown languages use "By" and "Page {page} of {pages}". Plain ISO dates in the byline use the document language's date format; other dates stay as written. `CARVE_PDF_FOOTER` overrides the selected theme and frontmatter `footer:`; an empty value disables the footer.

Code listings longer than 15 lines may split across pages. Short listings stay together.

## Documentation

- [Carve documentation](https://markup-carve.github.io/carve/)
- [Guide](docs/guide.md)
- [Documentation index](docs/README.md)
- [Contributing and development](docs/development.md)
