# Changelog

All notable changes to carve-pdf are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.2.4] - 2026-12-31

carve-pdf no longer overwrites your source files by mistake, prints charts, image views and tables of contents correctly, and has a `--help` option.

### Breaking

- The JavaScript renderer needs Node.js 20.19 or later, and the PHP renderer needs the `ctype` and `mbstring` extensions. Update them, then run `make deps` (#107).
- One document expands at most 1,000 includes. Any further directive prints as written, with a warning. Split larger documents (#107).

### Fixes

- Print the closing quote of `"Note:"` as a closing quote, not an opening one (#107).
- Number `::: steps` from the start number of their list instead of from 1 (#107).
- Keep the title of a list table in `--txt` output, and write `--md` footnote labels without spaces so that other Markdown tools resolve them (#107).
- Update `parse5` in the JavaScript engine for GHSA-wp8c-jm64-5g84 (#107).
- Stop before rendering when the output file is the input, as in `crv2pdf --md README.md`. The source used to be replaced with the rendered text (#99).
- Refuse an output that is a `.crv` or `.carve` file, or a link to one, as in `crv2pdf README.md b.crv` or a second file with `--watch`. That file used to be overwritten (#105, #108).
- Remove the temporary browser profile when Chrome is missing or does not start (#99).
- Read empty frontmatter values, such as a bare `footer:` or an `author:` key with a list below it, instead of stopping with an error. A comma inside a quoted list item no longer splits the item (#100).
- Write the frontmatter `description` as the page's description metadata (#100).
- Use the engine's table of contents in the JavaScript renderer. Entries keep links, formulas and dollar signs, headings inside quotations are left out, and `{depth=N}` and `{from=X to=Y}` work. Many markers in one document no longer make the output grow without a limit (#101).
- Accept a carve-js `dist` directory in `CARVE_JS`, and read frontmatter with Windows line endings in the PHP Markdown and text exports (#101).
- Print the JSON of a chart or Vega-Lite block as code when its library is missing, instead of a blank space (#103).
- Keep the query and fragment of a relative image, so `![Left](views.svg#left)` prints that view and not the whole file (#103).
- Apply `pdf.font` from the frontmatter to the body text (#103).

### Improvements

- `crv2pdf --help` and `-h` print the usage, every option, the tools each output format needs and the main environment variables (#104, #105).
- The docs show the right syntax for math, and say how bare URLs and `csv` fences print (#102).
- The pinned engines are carve-js and carve-php 0.2.4, and the bundled theme matches carve-css 0.2.3 (#107).

**Full Changelog**: https://github.com/markup-carve/carve-pdf/compare/0.2.3...0.2.4

## [0.2.3] - 2026-12-19

Built on carve 0.2.3, carve-pdf now renders attributes written on code fence and div openers (#97).

### Improvements

- Pin carve-js and carve-php 0.2.3 for `make deps`, `make check` and CI. Attributes after a fence language or div name, such as `` ``` js {.x} `` or `::: note {.x}`, now reach the HTML and PDF output (#97).

**Full Changelog**: https://github.com/markup-carve/carve-pdf/compare/0.2.2...0.2.3

## [0.2.2] - 2026-12-15

Built on carve 0.2.2, carve-pdf now exports script-free HTML and lets you set reproducible PDF dates (#93).

### Fixes

- Keep compound comparisons such as `!==` as plain text in highlighted Carve snippets, including inside headings and emphasis (#93).

### Improvements

- The bundled theme matches carve-css 0.2.2 (#95).
- Export script-free HTML with `--html --static`, or use `--html --static=images` to embed formulas and diagrams as PNGs for PHP PDF engines (#92).
- Install the pinned JavaScript and PHP engines with `make deps`. Use `make check` to spot version mismatches (#91).
- Set `SOURCE_DATE_EPOCH` to give repeated PDF builds the same creation and modification dates (#90).

**Full Changelog**: https://github.com/markup-carve/carve-pdf/compare/0.2.1...0.2.2

## [0.2.1] - 2026-12-12

Built on carve 0.2.1.

### Fixes

- Render the six new long-arrow forms and keep `<=>` as text, following the Carve 0.2.1 engines.
- Keep PHP frontmatter metadata and JS and PHP extension output working with the 0.2.1 APIs.

**Full Changelog**: https://github.com/markup-carve/carve-pdf/compare/0.2.0...0.2.1

## [0.2.0] - 2026-12-04

Follows the Carve 0.2 engines (carve-js and carve-php 0.2).

### Breaking

- Ported to Carve 0.2. Both backends need a Carve 0.2 engine; a 0.1 engine no longer resolves. Run 0.1 sources through the 0.2 upgrade tool first (#66).
- `auto` prefers the JS backend when both engines resolve (#66).
- A top-level heading no longer starts a new page, and the `pageBreaks` frontmatter key is gone. Use an explicit `{.page-break}` thematic break where a page should end (#81).
- Autolink and inline footnotes as endnotes are gone with the 0.1 extensions (#66).
- Include warnings carry the 0.2 cause codes (`include-not-found`, `include-outside-root`, `include-cycle`) (#66).

### Fixes

- Process PlantUML after rendering so only rendered code blocks reach the jar or server, including blocks in includes and containers. Restore bibliography numbers, use one glossary border, scope WaveDrom styles, and keep diagrams that fit on their page (#83).
- Restore PHP tab panels and include warnings in Markdown and text exports. Align the TOC element and external autolink behavior across both engines (#82).
- Use only leading frontmatter for metadata, normalize scalar lists, and derive missing titles from the first heading or filename (#82).
- Reject batch output collisions and keep extensionless input filenames in default output paths (#82).
- Limit stylesheet image access to referenced files. Refuse non-public remote addresses and bound all remote fetches to one time budget (#82).
- Report browser rendering errors and timeouts while still writing the PDF. Typeset only Carve math elements (#82).
- Keep code callout numbers visible, definition terms with definitions, and lead-ins with charts, tables and diagrams. Allow long tables to split between rows and prefer word boundaries in headers (#82).

- An export that produces no PDF now fails instead of exiting 0, an output path that is a directory is refused, and a failed `--watch` build stops the watch (#68, #70).
- A `{.page-break}` thematic break breaks the page without drawing a rule; `::: pagebreak` and `::: page-break` stay as aliases (#75).

### Improvements

- Print code line numbers and highlighted lines, including captioned diffs and long listings, and round the note badges below code blocks (#84).
- Enable citations, glossary links, indexes, and sanitized SVG image fences in both backends (#83).
- Render Graphviz, WaveDrom, ABC, and Vega-Lite diagrams offline when their client libraries are installed (#83).
- Add frontmatter opt-ins for heading numbers and wiki links, plus explicit PlantUML jar and server options (#83).

- Run browser rendering checks against each available backend and require both engines in CI. Pin the engines, CSS, and lexer to their published Carve 0.2.0 releases.
- Update the guide, examples and fixtures for Carve 0.2 syntax and current print behavior.

- `--css FILE` (repeatable), a `carve-pdf.css` beside the input and `--theme NAME|DIR` add trusted styling to PDF and `--html` output (#63, #64).
- Carve code fences are highlighted with the Carve 0.2 Pygments lexer, named snippets and leaf extension lines included (#72, #79).
- The PHP backend registers the same standard extensions as the JS backend and writes Markdown and plain text (#69, #71).

**Full Changelog**: https://github.com/markup-carve/carve-pdf/compare/0.1.6...0.2.0

## [0.1.6] - 2026-11-12

Follows the Carve 0.1.14 engines (carve-php 0.1.17, carve-js 0.1.16).

### Breaking

- A first-line `---` without a closing `---` is frontmatter that runs to the end of the file, as in the 0.1.14 engines; the metadata fallback reads it the same way (markup-carve/carve#5016, #60).

### Fixes

- Use the document's body font in print instead of the browser serif default (#53).
- Use one monospace stack for inline code and code blocks (#53).
- Indent wrapped code lines relative to their source indentation (#53).
- A captioned `{.diff}` listing gets diff presentation, and diff markers stay inside the code box (#57).
- Task states `[/]` (in progress) and `[!]` (blocked) print with their own glyphs; `[_]` prints as open (#59).

### Improvements

- Localize bylines and default page footers from frontmatter `lang` (#53).
- Allow code listings longer than 15 lines to split across pages (#53).
- Carve table markers and captions in code fences use the shared carve-grammars syntax palette (#52, #56).
- Carve code fences are highlighted with the pygments-carve 0.1.14 lexer, which reads braced table alignment such as `|={>}` (#60).

**Full Changelog**: https://github.com/markup-carve/carve-pdf/compare/0.1.5...0.1.6

## [0.1.5] - 2026-10-24

PDF output now highlights CSV and TSV fence bodies with the current Carve lexer.

### Improvements

- CSV and TSV fence fields and separators receive distinct highlighting (#48, #49).

**Full Changelog**: https://github.com/markup-carve/carve-pdf/compare/0.1.4...0.1.5

## [0.1.4] - 2026-10-14

### Security

- A printed PDF loads images only from the document's directory (or the
  `--include-root` directory). Paths through `../`, absolute paths and symlinks
  that lead elsewhere are blocked and reported, and so are remote images unless
  `--allow-remote` is given, which bounds each fetch in time and size (#42).
- Headless Chrome keeps its sandbox on, except when running as root or with
  `CARVE_CHROME_NO_SANDBOX=1` (#42).
- Relative links no longer become `file://` URLs naming the build directory:
  they stay relative in `--html` output, print as plain text in a PDF, and
  `--link-base URL` turns them into absolute links. The `--html` output carries
  no `<base>` and embeds the KaTeX fonts instead of pointing at a local path
  (#42).
- A link whose target safe mode removed, or a protocol-relative `//host` link,
  no longer prints as a `file://` URL naming the build directory; the latter
  prints as `https:` (#45).

### Fixed

- The PHP backend renders admonitions with carve-php's core output again: a
  container label such as `::: tip "Pro Tip" [Build]` is printed, and an
  untitled admonition no longer gets an invented "Note" heading (#43).
- A failing render, frontmatter read, wrap or print in batch or watch mode
  fails the run instead of writing an empty output and exiting 0 (#43).
- Wide tables and long words, URLs or code spans wrap at the page edge instead
  of being cut off (#43).
- `1)`, `a)` and `A)` lists print their `)` delimiter; the vendored carve-css
  moves to 0.1.7 (#43).
- Frontmatter is read as the engine parses it: `--- yaml`, a tab after `---`
  and `---json` blocks are recognized, and a trailing `# comment` is no longer
  part of the value (#43).
- An unknown option or `--format` value is refused instead of becoming the
  output path or a PDF with the wrong extension, and an unreadable input is
  reported without a stack trace (#43).
- A relative `srcset` candidate loads from the document's directory like `src`
  does, instead of being blocked (#45).
- A missing output directory is reported instead of ending in a Python
  traceback, and an extra positional argument is refused instead of being
  ignored (#45).

### Added

- PDFs carry a heading outline (bookmarks), and frontmatter `author` becomes
  the PDF's Author (#43).

## [0.1.3] - 2026-10-14

### Fixed

- A `::: toc` marker prints a table of contents at that spot instead of an
  empty box (#38).
- A ` ```math ` fence is typeset with KaTeX under the PHP backend instead of
  printing its TeX source (#38).
- Canceled, skipped, deferred and question tasks (`[-]`, `[_]`, `[>]`, `[?]`)
  each print their own marker instead of the open-task circle (#38).
- `tsx`, `json5`, `jsonl` and `vb` fences are highlighted, including TSX on
  older Pygments installations (#35, #40).
- A PHP fence without a `<?php` opening tag is highlighted as PHP instead of
  printing as plain text (#34).
- Mermaid diagrams use the body text size and font instead of Mermaid's 16px
  default, and sequence diagrams scale their boxes and gaps to match (#30).
- Thematic breaks inside a section and the rule above the footnotes print
  again; only a break directly before a section that starts a new page is
  dropped (#29).
- Inserted text is underlined without the edge slivers an inset shadow left in
  print, plain strikethrough keeps the body color, and an abbreviation's
  printed expansion is no longer underlined with it (#29).
- Math typeset by KaTeX drops the code-style chip and box meant for raw TeX
  (#29).
- Tables close their last row, nested lists add no gap inside their item, a
  figure's image is centered over its caption, and a figure group's caption
  spans the group (#29).
- Code inside a quote is not italic, and a fence's `"Header"` prints in the top
  left corner of the listing (#29).
- Tab and code-group panels print with even spacing and full-width labels, the
  byline stays with the content above it, and a chart keeps its margin (#29).
- Printing on a slow machine no longer fails after a fixed 15 seconds waiting
  for Chrome, and the error says whether Chrome exited or never listed a page
  (#33).

### Added

- Code callouts: `<1>` markers in a fence print as numbered badges that match
  the explanation list below the fence (#38).

## [0.1.2] - 2026-10-09

### Fixed

- A quote renders at document text contrast with a visible border, keeps the
  gap between its paragraphs and aligns its attribution with the quote body.
  The vendored carve-css layers move from a loose commit between 0.1.1 and
  0.1.2 to the published 0.1.4 (#22, markup-carve/carve-css#32).
- A captioned code listing is left-aligned instead of centered, long code
  lines wrap instead of being cut off at the page margin, and a paragraph
  introducing a listing stays on the same page as it (#23).
- A `{.diff}` fence is highlighted per line with its marker stripped, instead
  of as plain code reading `-` and `+` as operators, and its added and removed
  rows print tinted across the full block (#26).

### Added

- Every named code fence prints its language as a label in the top-right
  corner; `text`, `plain` and `none` fences and drawn mermaid and chart blocks
  stay unlabeled. Blade templates are highlighted, and fence names such as
  `yml`, `tsx`, `vue` and `patch` fall back to the nearest available lexer
  (#26).

## [0.1.1] - 2026-10-02

### Fixed

- `--pdf` without `websocket-client`, and `--html`/`--pdf` without `python3`,
  exit before rendering with the missing piece named instead of a Python
  traceback or `command not found` (#19).
- `--html` and `--pdf` no longer print a path inside the temporary work
  directory, and `--pdf` reports its output once (#19).

## [0.1.0] - 2026-10-02

First release. Everything below is new, so the list describes the capability
set rather than a delta.

### Added

- `crv2pdf` renders a `.crv` document to a paginated PDF through Chrome
  DevTools, with a page-number footer and `printBackground` enabled.
- Alternate output formats: `--html` (self-contained, CSS inlined), `--md` and
  `--txt` via the renderer's native flattening converters.
- `--version` prints the version the installed script was cut from.
- Batch rendering (several inputs, or `--out-dir DIR`) and `--watch`, which
  rebuilds on every save using `inotifywait` when present and a 1s mtime poll
  otherwise.
- Pluggable Carve to HTML backend selected by `CARVE_RENDERER`: `php`
  (`render.php`), `js` (`render.mjs`), or `auto`. Both register the extension
  set in static render mode.
- Themes under `themes/` and frontmatter support: title, author, date, kicker,
  page geometry (`paper`, `margin`) and a per-document `footer` template.
- `{{ path }}` include directives expand against the input's directory, with
  `--include-root DIR` to widen containment and `--no-includes` to leave them
  literal. A directive that escapes the root, names a missing file or forms a
  cycle reports itself and stays literal rather than failing the render.
- KaTeX math typesetting, Mermaid diagrams and Chart.js charts, each rendered
  to static output so the printed page carries them.
- Abbreviation expansions print inline, since a PDF has no hover.
- Static, print-safe syntax highlighting for named code fences, including a
  bundled first-party Carve lexer for `carve` and `crv` fences.
- The vendored `@markup-carve/carve-css` token, core, extension and recipe
  layers are inlined ahead of the PDF theme, so standalone output covers the
  current rendered vocabulary without needing npm at runtime. The vendored
  copy sits between carve-css 0.1.1 and 0.1.2; `themes/carve-css/UPSTREAM.md`
  names the exact commit.
- Both current engine spellings of keyboard input are styled (`<kbd>` and the
  compatibility `<span kbd>` form), so PHP- and JavaScript-backed PDFs agree.
- `make check` is a dependency preflight, `make install` symlinks `crv2pdf`
  onto PATH under an overridable `PREFIX`, and `make uninstall` removes it.
- An example set under `examples/`, covering structure, inline decorations,
  math and charts.
