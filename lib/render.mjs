#!/usr/bin/env node
/**
 * Faithful Carve -> HTML renderer for carve-pdf, JS backend (carve-js).
 *
 * Carve 0.2 (carve-js): static mode, raw HTML off (the 0.2 default) and
 * the default URL policy, with the provisional standard extensions of
 * `@markup-carve/carve/extensions`. Produces the class vocabulary base.css
 * targets.
 *
 * Usage:  node render.mjs [--format html|md|txt] [include options] <input.crv>
 *         node render.mjs --meta <input.crv>   # the frontmatter block as JSON, or null
 *
 * Include options match render.php: --include-root DIR (relative to the cwd),
 * --no-includes, --deps FILE.
 *
 * The carve-js package is resolved from $CARVE_JS (a checkout dir or its
 * dist/index.js), falling back to locations relative to this script: the
 * node_modules beside it, the repo's _deps/js install, a sibling checkout.
 *
 * --probe exits 0 if the package resolves and 1 if it does not, so crv2pdf can
 * pick a backend that actually works. On success it prints the engine version,
 * which `make check` compares with engine-pins.json.
 */
import { readFileSync, existsSync, statSync, realpathSync, writeFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { resolve, dirname, relative, isAbsolute } from "node:path";

function fail(msg) {
  process.stderr.write(`render.mjs: ${msg}\n`);
  process.exit(1);
}

// --- args -------------------------------------------------------------------
// A root typed as a flag means the current directory. The engine resolver
// refuses a relative root, which stays right for one read from configuration.
function typedRoot(value) {
  if (!value) fail("--include-root requires a directory");
  return resolve(value);
}

let format = "html";
let includeRoot;
let noIncludes = false;
let depsOut;
let metaOnly = false;
let frontmatterJson;
const rest = [];
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a === "--format") format = argv[++i] ?? "html";
  else if (a === "--meta") metaOnly = true;
  else if (a === "--include-root") includeRoot = typedRoot(argv[++i]);
  else if (a === "--no-includes") noIncludes = true;
  else if (a === "--deps") depsOut = argv[++i] ?? fail("--deps requires a file");
  else if (a === "--frontmatter-json") frontmatterJson = argv[++i] ?? fail("--frontmatter-json requires a file");
  else if (a === "--html" || a === "--md" || a === "--txt") format = a.slice(2);
  else rest.push(a);
}
format = format === "md" ? "md" : format === "txt" ? "txt" : "html";

// --probe answers "can this backend run?" so crv2pdf's `auto` can prefer a
// backend it can actually resolve over one whose interpreter merely exists. It
// needs no input file, so it is settled before the input is demanded.
const probeOnly = argv.includes("--probe");

const input = rest[0];
if (!probeOnly && (!input || !existsSync(input))) fail(`input .crv file not found: ${input ?? "(none)"}`);

// --- resolve carve-js entry -------------------------------------------------
// CARVE_JS may be the dist/index.js file OR a checkout directory; try the
// dist path first so a directory value resolves to the file (importing a
// directory throws ERR_UNSUPPORTED_DIR_IMPORT).
const here = new URL(".", import.meta.url).pathname;
// CI builds carve-js from its pinned commit into _deps/carve-js.
const candidates = [
  process.env.CARVE_JS && resolve(process.env.CARVE_JS, "dist/index.js"),
  process.env.CARVE_JS,
  // Beside the script: what `npm install @markup-carve/carve` at the repo root
  // lays down, and where the Homebrew formula puts the package (libexec).
  resolve(here, "../node_modules/@markup-carve/carve/dist/index.js"),
  // The repo's own dependency install, which CI builds and uses.
  resolve(here, "../_deps/carve-js/dist/index.js"),
  resolve(here, "../_deps/js/node_modules/@markup-carve/carve/dist/index.js"),
  // A sibling carve-js checkout, for working on the engine and carve-pdf together.
  resolve(here, "../../carve-js/dist/index.js"),
].filter(Boolean);

let entry = null;
for (const c of candidates) {
  if (existsSync(c) && statSync(c).isFile()) { entry = c; break; }
}

// Falling through from an unusable $CARVE_JS would otherwise load a different
// engine than the one asked for, without saying so.
if (process.env.CARVE_JS && entry && !entry.startsWith(resolve(process.env.CARVE_JS)) && !probeOnly) {
  process.stderr.write(
    `render.mjs: ignoring $CARVE_JS=${process.env.CARVE_JS}: no dist/index.js there, using ${entry}\n`,
  );
}

if (!entry) {
  if (probeOnly) process.exit(1);
  fail("could not locate carve-js (dist/index.js); set $CARVE_JS");
}

const carve = await import(pathToFileURL(entry).href);
// Carve 0.2 only: the package version identifies the engine, independently of
// its evolving tree schema version.
const version = String(carve.VERSION ?? "").match(/^0\.2\.(\d+)$/u);
if (typeof carve.render !== "function" || !version || Number(version[1]) < 1) {
  if (probeOnly) process.exit(1);
  fail(`${entry} needs Carve 0.2.1 or later`);
}
const sibling = (name) => resolve(dirname(entry), name);
const ext = existsSync(sibling("extensions.js")) ? await import(pathToFileURL(sibling("extensions.js")).href) : undefined;
if (!ext || typeof ext.tabs !== "function") {
  if (probeOnly) process.exit(1);
  fail(`${entry} needs Carve 0.2.1 extensions (tabs bundle)`);
}
if (probeOnly) {
  console.log(carve.VERSION);
  process.exit(0);
}

let source;
try {
  source = readFileSync(input, "utf8");
} catch (e) {
  fail(`cannot read input: ${input} (${e.code ?? e.message})`);
}
const originalSource = source;
const fmMatch = originalSource.match(/^---(?: ?(yaml|json|toml))?[ \t]*\r?\n([\s\S]*?)^---[ \t]*$/m);
let front = {};
if (fmMatch && fmMatch.index === 0) {
  if (fmMatch[1] === "json") {
    try { front = JSON.parse(fmMatch[2]) ?? {}; } catch { /* malformed metadata */ }
  } else {
    for (const line of fmMatch[2].split(/\r?\n/)) {
      const key = line.match(/^(headingNumbers|wikiBase)\s*[:=]\s*(.*?)\s*$/u);
      if (key) front[key[1]] = key[2].replace(/\s+#.*$/u, "").replace(/^["']|["']$/gu, "");
      const level = line.match(/^\s+minLevel:\s*(\d+)\s*$/);
      if (level && front.headingNumbers === "") front.headingNumbers = { minLevel: Number(level[1]) };
    }
  }
}
if (frontmatterJson) {
  try { front = JSON.parse(readFileSync(frontmatterJson, "utf8")) ?? {}; }
  catch { fail(`cannot read frontmatter JSON: ${frontmatterJson}`); }
}
let headingOptions;
if (typeof front.headingNumbers === "string") {
  const inlineLevel = front.headingNumbers.match(/^\{\s*minLevel\s*[:=]\s*([1-6])\s*\}$/u);
  if (inlineLevel) front.headingNumbers = { minLevel: Number(inlineLevel[1]) };
}
if (front.headingNumbers === true || front.headingNumbers === "true") headingOptions = {};
else if (front.headingNumbers && typeof front.headingNumbers === "object" && Number.isInteger(Number(front.headingNumbers.minLevel)) && Number(front.headingNumbers.minLevel) >= 1 && Number(front.headingNumbers.minLevel) <= 6) headingOptions = { minLevel: Number(front.headingNumbers.minLevel) };
else if (front.headingNumbers !== undefined && front.headingNumbers !== false && front.headingNumbers !== "false") process.stderr.write("warning: ignoring headingNumbers: expected true or { minLevel: 1..6 }\n");
let wikiBase = front.wikiBase;
if (wikiBase !== undefined && (typeof wikiBase !== "string" || !/^https?:\/\/[^/\s?#]+[^\s?#]*$/iu.test(wikiBase))) {
  process.stderr.write("warning: ignoring wikiBase: expected absolute http(s) URL without query or fragment\n");
  wikiBase = undefined;
}

// The frontmatter block exactly as the engine parsed it, or null; meta.py turns it into keys.
if (metaOnly) {
  const first = carve.parse(source).children[0];
  const fm = first?.type === "frontmatter" ? first : null;
  process.stdout.write(JSON.stringify(fm ? { format: fm.format, content: fm.value } : null));
  process.exit(0);
}

// Extensions mirroring the shopware-carve plugin set. Admonitions and smart
// typography are core. 0.1's autolink, externalLinks and tocPlacement have no
// 0.2 extension: external links are rebuilt below as a document transform.
// Math, diagrams and charts are drawn in Chrome before printing (wrap.py loads KaTeX, Mermaid and Chart.js), so static mode
// writes the same client element as interactive mode instead of the fallback code block (C2-X-052).
const clientSide = (b) => ({
  ...b,
  renderers: Object.fromEntries(Object.entries(b.renderers).map(([name, r]) => [name, { ...r, buildTime: r.render }])),
});
const bundle = ext.withExtensions(
  ext.details(), ext.spoiler(), ext.tabs(),
  ext.codeGroup(), ext.listTable(), ext.citations(), ext.glossary(), ext.index(), ext.imgFence(),
  clientSide(ext.mathBlock()), clientSide(ext.mermaid()), clientSide(ext.chart()),
  clientSide(ext.graphviz()), clientSide(ext.wavedrom()), clientSide(ext.abc()), clientSide(ext.vegaLite()), ext.codeCallouts(),
  ext.smartQuotes({ locale: process.env.CARVE_SMART_LOCALE || "en" }),
  ...(headingOptions ? [ext.headingNumbers(headingOptions)] : []),
  ...(wikiBase ? [ext.wikilinks({ urlGenerator: (page) => `${wikiBase.replace(/\/+$/u, "")}/${encodeURIComponent(page).replace(/[!'()*]/gu, (char) => `%${char.charCodeAt(0).toString(16).toUpperCase()}`)}` })] : []),
);

// 0.1 externalLinks: an absolute http(s) link opens in a new tab without referrer or opener.
const externalLinks = {
  name: "carve-pdf.externalLinks",
  transform(view) {
    const visit = (node) => {
      if (!node || typeof node !== "object") return;
      if (Array.isArray(node)) { node.forEach(visit); return; }
      if ((node.type === "link" || node.type === "autolink") && /^https?:\/\//iu.test(node.href ?? "")) {
        const keyValues = (node.attrs?.keyValues ?? []).filter(([key]) => key !== "rel" && key !== "target");
        node.attrs = { ...node.attrs, keyValues: [...keyValues, ["rel", "nofollow noopener"], ["target", "_blank"]] };
      }
      for (const [key, value] of Object.entries(node)) if (key !== "attrs" && typeof value === "object") visit(value);
    };
    visit(view);
    return view;
  },
};

// --- includes (C2-N) ----------------------------------------------------------
// The parsed tree with includes expanded, or the parsed source when includes are off.
async function parseDocument(extensions) {
  const explicit = includeRoot !== undefined;
  const deps = [];
  let tree;
  const resolverEntry = sibling("node.js");
  if (!noIncludes && (explicit || source.includes("{{")) && !existsSync(resolverEntry)) {
    if (explicit) fail("this carve-js has no file resolver (@markup-carve/carve/node); drop --include-root");
    process.stderr.write("warning: include directives left literal: this carve-js has no file resolver\n");
  }
  if (!noIncludes && (explicit || source.includes("{{")) && existsSync(resolverEntry)) {
    const node = await import(pathToFileURL(resolverEntry).href);
    const inputReal = realpathSync(input);
    const root = includeRoot ?? dirname(inputReal);
    let resolver;
    try {
      resolver = node.fileSystemResolver(root);
    } catch (e) {
      fail(e.message);
    }
    const rootReal = realpathSync(root);
    const result = carve.parseWithDiagnostics(source, { extensions, includes: { resolver, file: relative(rootReal, inputReal) } });
    // Resolver ids are root-relative already; an absolute one (allowAbsolute) is kept out of the output.
    const shown = (file) => (file === undefined || isAbsolute(file) ? undefined : file);
    for (const d of result.diagnostics.filter((d) => d.code.startsWith("include"))) {
      const file = shown(d.file);
      process.stderr.write(`warning: ${d.message} [${d.code}]${file === undefined ? "" : ` in ${file}`}\n`);
    }
    if (result.suppressedDiagnostics > 0) {
      process.stderr.write(`warning: ${result.suppressedDiagnostics} further diagnostic(s) suppressed\n`);
    }
    for (const d of carve.includeDependencies(result.tree)) {
      const rel = d.read ? shown(d.file) : undefined;
      if (rel !== undefined && !deps.includes(rel)) deps.push(rel);
    }
    tree = result.tree;
  } else {
    tree = carve.parse(source, { extensions });
  }
  if (depsOut !== undefined) writeFileSync(depsOut, deps.map((d) => `${d}\n`).join(""));
  return tree;
}

// md / txt: the exports of @markup-carve/carve/export.
if (format === "md" || format === "txt") {
  const exportEntry = sibling("export.js");
  if (!existsSync(exportEntry)) fail(`writer not available yet: ${format === "md" ? "markdown" : "plain"} (no ${exportEntry})`);
  const { toMarkdown, toPlainText } = await import(pathToFileURL(exportEntry).href);
  const tree = await parseDocument(bundle.extensions);
  const result = format === "md" ? toMarkdown(tree) : toPlainText(tree);
  process.stdout.write(result.output);
  process.exit(0);
}

// 0.1 tocPlacement: an authored `::: toc` (a toc directive, rendered as an empty div.toc) becomes the
// document's headings as nested links. 0.2 has no such extension, so the host fills it after rendering.
const escapeHtml = (text) => text.replace(/&/gu, "&amp;").replace(/</gu, "&lt;").replace(/>/gu, "&gt;").replace(/"/gu, "&quot;");
const plain = (nodes) => nodes.map((n) => n.type === "text" || n.type === "code" || n.type === "verbatim" ? (n.value ?? "")
  : n.type === "smart_punctuation" ? n.glyph : n.type === "soft_break" ? " " : plain(n.children ?? [])).join("");
function tocHtml(document) {
  const headings = [];
  const visit = (node) => {
    if (node.type === "heading") {
      const id = node.attrs?.id ?? node.generatedId;
      if (id) headings.push({ level: node.level, id, text: plain(node.children) });
    }
    if (node.type !== "heading") for (const child of node.children ?? []) visit(child);
  };
  visit(document);
  if (headings.length === 0) return undefined;
  let html = "";
  const open = [];
  for (const h of headings) {
    while (open.length && open.at(-1) > h.level) { html += "</li></ul>"; open.pop(); }
    if (open.length && open.at(-1) === h.level) html += "</li>";
    else { html += "<ul>"; open.push(h.level); }
    html += `<li><a href="#${escapeHtml(h.id)}">${escapeHtml(h.text)}</a>`;
  }
  while (open.pop() !== undefined) html += "</li></ul>";
  return `<div class="toc">${html}</div>`;
}

const tree = await parseDocument(bundle.extensions);
const options = { mode: "static", smartTypography: true, extensions: bundle.extensions, renderers: bundle.renderers };
const output = carve.renderWithDocumentTransforms(tree, [...(bundle.transforms ?? []), externalLinks], options);
for (const d of output.diagnostics) {
  if (d.severity === "error") process.stderr.write(`warning: ${d.message} [${d.code}]\n`);
}
const toc = output.html.includes('<div class="toc">') ? tocHtml(tree) : undefined;
const html = toc === undefined ? output.html : output.html.replace(/<div class="toc">\s*<\/div>/gu, toc);
// JS encodeURIComponent leaves five RFC 3986 punctuation characters literal
// in SVG data URLs. PHP rawurlencode escapes them. Both engines have already
// sanitized the SVG at this point; normalize only the URL encoding.
process.stdout.write(html.replace(/^[ \t]+(?=<div\b)/gmu, "").replace(/(<img\b[^>]*?\bsrc=")(data:image\/svg\+xml,[^"]+)(")/gu,
  (_, before, url, after) => before + url.replace(/[!'()*]/gu,
    (char) => `%${char.charCodeAt(0).toString(16).toUpperCase()}`) + after));
