# What renders

carve-pdf renders Carve 0.2 core syntax and the provisional 0.2 standard extensions,
in static mode, with raw HTML off and the default URL policy. Code blocks are covered on
their own page: [code-blocks.md](code-blocks.md).

## Extensions

| Extension | What it adds | JS | PHP |
|---|---|---|---|
| Admonitions | note, tip, warning and similar callout containers (core) | yes | yes |
| Tabs | tabbed panels, printed one after another | yes | yes |
| Details | collapsible blocks, printed open | yes | yes |
| Spoiler | spoiler text; a block prints open, inline text prints revealed | yes | yes |
| Code group | tabbed code blocks with their own labels | yes | yes |
| List table | a table written as nested lists | yes | yes |
| External links | HTTP(S) links, including `<https://...>` autolinks, get `rel="nofollow noopener"` and `target="_blank"` | yes, as a document transform | yes |
| Math | `` $`x` `` inline and `` $$`x` `` display math (core) and ` ```math ` fences | yes | yes |
| Code callouts | `<1>` markers in a fence become numbered badges, bound to a `<1> text` list below it | yes | yes |
| Mermaid | ` ```mermaid ` diagrams | yes | yes |
| Chart | ` ```chart ` blocks | yes | yes |
| Citations | `:cite[key]` and `::: bibliography` or `::: references` | yes | yes |
| Glossary | `:term[word]` and `::: glossary` | yes | yes |
| Index | `:index[term]` and `::: index` | yes | yes |
| SVG image fence | ` ```img ` or ` ```image ` | yes | yes |
| Graphviz | ` ```dot ` or ` ```graphviz ` | yes | yes |
| WaveDrom | ` ```wavedrom ` | yes | yes |
| ABC | ` ```abc ` | yes | yes |
| Vega-Lite | ` ```vega-lite ` | yes | yes |
| Heading numbers | `headingNumbers: true` or `{ minLevel: N }` in frontmatter | yes | yes |
| Wiki links | `:wiki[Page]` with `wikiBase` in frontmatter | yes | yes |
| PlantUML | ` ```plantuml ` or ` ```puml ` with an explicit jar or server | yes | yes |
| Smart quotes | typographic quotes; `CARVE_SMART_LOCALE` picks the locale | yes | yes |
| Table of contents | a `::: toc` marker prints the top-level headings as links in `div.toc`; `{depth=N}` or `{from=X to=Y}` above it limits the levels | yes | yes |

Without its extension a construct renders as the core node it parses as: a
` ```mermaid ` fence is a code block and `::: details` a `div`.

Always-on extensions are citations, glossary, index, SVG image fences, tabs,
details, spoilers, code groups, list tables, code callouts, smart quotes,
external links, and the table of contents. The citation, glossary, and index
extensions only change documents that use their syntax. SVG image fences run
through the engine sanitizer, which removes active SVG content and resource links.
Citations resolve against references in the document; external CSL-JSON files
are not loaded.

Heading numbers require `headingNumbers: true` or a mapping with `minLevel: N`
(1 through 6). Wiki links require `wikiBase` set to an absolute HTTP(S) URL without a query
or fragment; invalid values warn and leave the text fallback. Neither is enabled by default.

The engine's autolink extension is not enabled: a bare URL stays text, and
`<https://...>` makes it a link.
Heading permalinks add no value to print and are disabled. Inline `[...]{.fn}`
footnotes as endnotes are unavailable.

## Math, diagrams and charts

These features need a client library at render time. None of them ships with
carve-pdf, neither in the repository nor in the Homebrew formula; install them
beside `crv2pdf.sh`:

```bash
npm install katex mermaid chart.js @hpcc-js/wasm-graphviz wavedrom abcjs vega vega-lite vega-embed
```

| Feature | Library | Variable | Without it |
|---|---|---|---|
| Math | KaTeX | `CARVE_KATEX` (its `dist/` dir) | raw TeX in `\(..\)` / `\[..\]` |
| Diagrams | Mermaid | `CARVE_MERMAID` (`mermaid.min.js`) | the diagram source in a code block |
| Charts | Chart.js | `CARVE_CHART` (`chart.umd.js`) | the JSON config in a code block |
| Graphviz | `@hpcc-js/wasm-graphviz` | `CARVE_GRAPHVIZ` (`dist/index.js`) | DOT code block |
| WaveDrom | `wavedrom`, its default skin, and `json5` | `CARVE_WAVEDROM` (`wavedrom.unpkg.min.js` beside `skins/`, with `json5` beside the package) | WaveJSON code block |
| ABC | `abcjs` | `CARVE_ABC` (`abcjs-basic-min.js`) | ABC code block |
| Vega-Lite | `vega`, `vega-lite`, `vega-embed` | `CARVE_VEGA` (`vega/build` beside the other two packages) | Vega-Lite JSON code block |

Each library resolves from its variable first, then `node_modules` beside
`crv2pdf.sh`, then `_deps/js`, then a sibling checkout. A found library is inlined
into the output, so the HTML and PDF need no network. When a document uses a feature
and its library is missing, the renderer says so on stderr and names the variable.
`make check` lists which libraries are present.

A ` ```chart ` block holds a Chart.js config as JSON. All client diagrams render
in Chrome before the PDF is captured. Only libraries used by a document are
inlined. `make check` lists their availability.

WaveDrom output is reduced to safe SVG elements before it enters the page.
Vega-Lite accepts inline data values; external data URLs and image marks are
blocked. A rejected or invalid Vega-Lite spec remains visible as code.

PlantUML never runs automatically. Pass `--plantuml-jar PATH` or set
`CARVE_PLANTUML_JAR` to run a local jar in PlantUML's sandbox mode with a
20-second limit per diagram. To use
a server, pass `--plantuml-server URL` or set `CARVE_PLANTUML_SERVER`; the source
is sent to that URL and stderr notes this once per run. Both paths convert the
result to an `img` fence so the engine sanitizes its SVG. Only rendered
`plantuml` and `puml` code blocks are processed, including blocks in includes,
blockquotes, lists, and admonitions. Frontmatter, comments, inline code,
literal fences, and Markdown or text exports are never sent to the server.
Failed diagrams stay as source with a warning. Without a flag or variable,
the fence stays source code and a warning names both flags.

D2 is unsupported. The current `@terrastruct/d2` browser bundle starts a worker
that Chrome rejects from the offline `file://` print page. Its fence remains a
code block and warns. `CARVE_D2` has no supported value.

## Metadata and output names

A leading frontmatter block supplies the title, byline, kicker, description and
footer. The description becomes the page's `<meta name="description">`.
A frontmatter block later in the document does not set PDF metadata.
Without a frontmatter title, the first heading becomes the document title. If
there is no heading, the input filename is used. Scalar lists in those fields
are joined with commas; objects and nested values are ignored with a warning.

An extensionless input such as `./notes` produces `./notes.pdf` by default.
Batch output with `--out-dir` rejects two inputs that would write the same file.

## Print resources and errors

Local images can load from the input directory or the include root. A stylesheet
adds access only to files it references, including imported CSS resources. With
`--allow-remote`, each remote URL and redirect must resolve to public addresses.
The total remote fetch budget is 30 seconds by default; skipped resources are
reported on stderr.

Browser errors from KaTeX, Mermaid and Chart.js are warnings on stderr. A render
wait that reaches its 20-second limit also warns, and the PDF is still written.
KaTeX typesets only Carve math elements, so literal `\(...\)` in prose stays
literal. Lead-in paragraphs stay with charts, tables and diagrams; long tables
may split between whole rows.
