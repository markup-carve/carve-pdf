<?php

declare(strict_types=1);

/**
 * Carve -> HTML renderer for carve-pdf, Carve 0.2 (carve-php).
 *
 * Renders in STATIC mode with raw HTML off (the 0.2 default) and the default
 * URL policy. Registers the same extensions as render.mjs: tabs, details,
 * spoiler, code groups, list tables, math blocks, Mermaid and Chart.js fences,
 * code callouts, smart quotes, external links and the `::: toc` fill.
 *
 * Usage:  php render.php [--format html|md|txt] [include options] <input.crv>
 *         php render.php --meta <input.crv>   # the frontmatter block as JSON, or null
 *
 * Include options:
 *   --include-root DIR  containment root, relative to the cwd (default: the input's directory)
 *   --no-includes       leave {{ path }} directives literal
 *   --deps FILE         write the files the render read, root-relative, one per line
 *
 * md/txt use the 0.2 `markdown` and `plain` exports of carve-php.
 *
 * The composer autoloader that provides MarkupCarve\Carve is resolved from
 * $CARVE_PHP_AUTOLOAD, falling back to locations relative to this script: the
 * vendor/ beside it, the repo's _deps/carve-php or _deps/php install, a sibling checkout.
 *
 * --probe exits 0 if the autoloader resolves and 1 if it does not, so crv2pdf
 * can pick a backend that actually works. On success it prints the engine
 * version, which `make check` compares with engine-pins.json.
 */

use MarkupCarve\Carve\Carve;
use MarkupCarve\Carve\Ast\Node\Frontmatter;
use MarkupCarve\Carve\Extension\Bundle;
use MarkupCarve\Carve\Extension\CodeCallouts;
use MarkupCarve\Carve\Extension\CodeGroup;
use MarkupCarve\Carve\Extension\Citations;
use MarkupCarve\Carve\Extension\Glossary;
use MarkupCarve\Carve\Extension\IndexTerms;
use MarkupCarve\Carve\Extension\ImgFence;
use MarkupCarve\Carve\Extension\Wikilinks;
use MarkupCarve\Carve\Extension\Details;
use MarkupCarve\Carve\Extension\ExtensionDefinition;
use MarkupCarve\Carve\Extension\FencedRender;
use MarkupCarve\Carve\Extension\ListTable;
use MarkupCarve\Carve\Extension\MathBlock;
use MarkupCarve\Carve\Extension\Navigation;
use MarkupCarve\Carve\Extension\SmartQuotes;
use MarkupCarve\Carve\Extension\Spoiler;
use MarkupCarve\Carve\Extension\Tabs;
use MarkupCarve\Carve\Extension\TabsMode;
use MarkupCarve\Carve\Include\FileResolver;
use MarkupCarve\Carve\Node;
use MarkupCarve\Carve\Options;
use MarkupCarve\Carve\Option\Includes;
use MarkupCarve\Carve\Option\RenderMode;

function fail(string $msg): never
{
    fwrite(STDERR, "render.php: {$msg}\n");
    exit(1);
}

// --- resolve autoloader -----------------------------------------------------
// --probe answers "can this backend run?" so crv2pdf's `auto` can prefer a
// backend it can actually resolve over one whose interpreter merely exists. It
// needs no input file, so it is settled before anything else.
$probeOnly = in_array('--probe', $argv, true);

$candidates = array_filter([
    getenv('CARVE_PHP_AUTOLOAD') ?: null,
    // Beside the script: what `composer require markup-carve/carve-php` at the
    // repo root lays down.
    __DIR__ . '/../vendor/autoload.php',
    // The repo's own dependency install, which CI builds and uses.
    __DIR__ . '/../_deps/carve-php/vendor/autoload.php',
    __DIR__ . '/../_deps/php/vendor/autoload.php',
    // A sibling checkout, for working on the plugin and carve-pdf together.
    __DIR__ . '/../../shopware-carve/vendor/autoload.php',
]);
$autoload = null;
foreach ($candidates as $c) {
    if (is_file($c)) {
        $autoload = $c;
        break;
    }
}
// Falling through from an unusable $CARVE_PHP_AUTOLOAD would otherwise load a
// different engine than the one asked for, without saying so.
$envAutoload = getenv('CARVE_PHP_AUTOLOAD') ?: null;
if ($envAutoload !== null && $autoload !== null && $autoload !== $envAutoload && !$probeOnly) {
    fwrite(STDERR, "render.php: ignoring \$CARVE_PHP_AUTOLOAD={$envAutoload}: not a file, using {$autoload}\n");
}
if ($autoload === null) {
    if ($probeOnly) {
        exit(1);
    }
    fail('could not locate a composer autoloader providing MarkupCarve\\Carve; set $CARVE_PHP_AUTOLOAD');
}
require $autoload;

// Carve 0.2 only: its one entry point is the static class Carve.
if (!class_exists(Carve::class) || !method_exists(Carve::class, 'render') || !class_exists(Options::class)
    || !class_exists(TabsMode::class) || !method_exists(Tabs::class, 'bundle')) {
    if ($probeOnly) {
        exit(1);
    }
    fail("autoloader {$autoload} needs carve-php 0.2.1 or later");
}
if ($probeOnly) {
    $iv = \Composer\InstalledVersions::class;
    echo (class_exists($iv) && $iv::isInstalled('markup-carve/carve-php')
        ? ($iv::getPrettyVersion('markup-carve/carve-php') ?? 'unknown') : 'unknown'), "\n";
    exit(0);
}

/**
 * A root typed as a flag means the current directory. The engine resolver
 * refuses a relative root, which stays right for one read from configuration.
 */
function typedRoot(string $value): string
{
    if ($value === '') {
        fail('--include-root requires a directory');
    }
    if (preg_match('~^(?:/|\\\\|[A-Za-z]:[/\\\\])~', $value) === 1) {
        return $value;
    }

    return getcwd() . DIRECTORY_SEPARATOR . $value;
}

// --- args -------------------------------------------------------------------
$args = array_slice($argv, 1);
$metaOnly = false;
$format = 'html';
$includeRoot = null;
$noIncludes = false;
$depsOut = null;
$frontmatterJson = null;
$rest = [];
for ($i = 0; $i < count($args); $i++) {
    $a = $args[$i];
    if ($a === '--meta') {
        $metaOnly = true;
    } elseif ($a === '--format') {
        $format = $args[++$i] ?? 'html';
    } elseif (in_array($a, ['--html', '--md', '--txt'], true)) {
        $format = ltrim($a, '-');
    } elseif ($a === '--include-root') {
        $includeRoot = typedRoot($args[++$i] ?? '');
    } elseif ($a === '--no-includes') {
        $noIncludes = true;
    } elseif ($a === '--deps') {
        $depsOut = $args[++$i] ?? fail('--deps requires a file');
    } elseif ($a === '--frontmatter-json') {
        $frontmatterJson = $args[++$i] ?? fail('--frontmatter-json requires a file');
    } else {
        $rest[] = $a;
    }
}
$format = $format === 'md' ? 'md' : ($format === 'txt' ? 'txt' : 'html');
$input = $rest[0] ?? null;
if ($input === null || !is_file($input)) {
    fail('input .crv file not found: ' . ($input ?? '(none)'));
}
if (!is_readable($input)) {
    fail("cannot read input: {$input}");
}
$source = file_get_contents($input);
if ($source === false) {
    fail("cannot read input: {$input}");
}
$originalSource = $source;

// Only these two frontmatter keys affect engine extensions. Keep the parser
// small and independent of optional YAML libraries.
$front = [];
if (preg_match('/\A---(?: ?(yaml|json|toml))?[ \t]*\R(.*?)^---[ \t]*\r?$/ms', $originalSource, $fm)) {
    if (($fm[1] ?? '') === 'json') {
        $front = json_decode($fm[2], true) ?: [];
    } else {
        foreach (explode("\n", $fm[2]) as $line) {
            if (preg_match('/^(headingNumbers|wikiBase)\s*[:=]\s*(.*?)\s*$/', $line, $kv)) {
                $front[$kv[1]] = trim((string)preg_replace('/\s+#.*$/', '', $kv[2]), " \t\r\n\"'");
            } elseif (preg_match('/^\s+minLevel:\s*(\d+)\s*$/', $line, $kv) && ($front['headingNumbers'] ?? null) === '') {
                $front['headingNumbers'] = ['minLevel' => (int)$kv[1]];
            }
        }
    }
}
if ($frontmatterJson !== null) {
    $front = json_decode((string)file_get_contents($frontmatterJson), true) ?: [];
}
$heading = $front['headingNumbers'] ?? null;
if (is_string($heading) && preg_match('/^\{\s*minLevel\s*[:=]\s*([1-6])\s*\}$/', $heading, $inlineLevel)) {
    $heading = ['minLevel' => (int)$inlineLevel[1]];
}
$headingLevel = null;
if ($heading === true || $heading === 'true') {
    $headingLevel = 1;
} elseif (is_array($heading) && isset($heading['minLevel']) && is_numeric($heading['minLevel']) && (int)$heading['minLevel'] >= 1 && (int)$heading['minLevel'] <= 6) {
    $headingLevel = (int)$heading['minLevel'];
} elseif ($heading !== null && $heading !== false && $heading !== 'false') {
    fwrite(STDERR, "warning: ignoring headingNumbers: expected true or { minLevel: 1..6 }\n");
}
$wikiBase = $front['wikiBase'] ?? null;
if ($wikiBase !== null && (!is_string($wikiBase) || !preg_match('~^https?://[^/\s?#]+[^\s?#]*$~i', $wikiBase))) {
    fwrite(STDERR, "warning: ignoring wikiBase: expected absolute http(s) URL without query or fragment\n");
    $wikiBase = null;
}

// --- frontmatter ------------------------------------------------------------
// The block exactly as the engine parsed it ({format, content} or null), so the
// opener rules are the engine's; meta.py turns it into keys.
if ($metaOnly) {
    $block = null;
    foreach (Carve::parse($source)->children ?? [] as $child) {
        if ($child instanceof Frontmatter) {
            $block = ['format' => $child->format, 'content' => $child->value];
        }
        break;
    }
    echo json_encode($block, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
    exit(0);
}

// --- includes (C2-N) ----------------------------------------------------------
/**
 * The include resolver, or null when includes are off.
 *
 * @param array<string> $deps
 */
function withIncludes(string $source, string $input, ?string $root, bool $off, Options $parseOptions, array &$deps): ?Includes
{
    if ($off || ($root === null && !str_contains($source, '{{'))) {
        return null;
    }
    $inputReal = (string)realpath($input);
    $base = $root ?? dirname($inputReal);
    try {
        $resolver = FileResolver::forRoot((string)realpath($base));
    } catch (Throwable $e) {
        fail($e->getMessage());
    }
    $rootReal = (string)realpath($base);
    $file = str_starts_with($inputReal, rtrim($rootReal, '/') . '/') ? substr($inputReal, strlen(rtrim($rootReal, '/')) + 1) : basename($inputReal);
    $includes = new Includes($resolver, file: $file);
    foreach (Carve::includeDependencies($source, new Options(extensions: $parseOptions->extensions, includes: $includes)) as $dependency) {
        if ($dependency->read && $dependency->file !== null && !str_starts_with($dependency->file, '/') && !in_array($dependency->file, $deps, true)) {
            $deps[] = $dependency->file;
        }
    }

    return $includes;
}

// Math, diagrams and charts are drawn in Chrome before printing (wrap.py), so static mode writes the
// client element of interactive mode instead of the fallback code block (C2-X-052), as render.mjs does.
$clientSide = static fn (Bundle $b): Bundle => new Bundle(array_map(
    static fn (ExtensionDefinition $d): ExtensionDefinition => $d->renderer === null ? $d : $d->withBuildTimeRenderer($d->renderer),
    $b->definitions(),
), $b->transforms());
$bundle = Bundle::merge(
    Details::bundle(),
    Spoiler::bundle(),
    CodeGroup::bundle(),
    ListTable::bundle(),
    Citations::bundle(), Glossary::bundle(), IndexTerms::bundle(), ImgFence::bundle(),
    $clientSide(MathBlock::bundle()),
    $clientSide(FencedRender::mermaid()),
    $clientSide(FencedRender::chart()),
    $clientSide(FencedRender::graphviz()),
    $clientSide(FencedRender::wavedrom()),
    $clientSide(FencedRender::abc()),
    $clientSide(FencedRender::vegaLite()),
    CodeCallouts::bundle(),
    SmartQuotes::bundle((string)(getenv('CARVE_SMART_LOCALE') ?: 'en')),
);
$extensions = [$bundle, Tabs::bundle(TabsMode::Css), Navigation::externalLinks('_blank', 'nofollow noopener'), Navigation::tocPlacement()];
if ($headingLevel !== null) $extensions[] = Navigation::headingNumbers($headingLevel);
if ($wikiBase !== null) $extensions[] = Wikilinks::bundle(static fn (string $page): string => rtrim($wikiBase, '/') . '/' . rawurlencode($page));

$deps = [];
$parseOptions = new Options(extensions: $extensions);
$includes = withIncludes($source, $input, $includeRoot, $noIncludes, $parseOptions, $deps);
$options = new Options(mode: RenderMode::Static, extensions: $extensions, includes: $includes);
if ($depsOut !== null && file_put_contents($depsOut, implode('', array_map(static fn ($d) => $d . "\n", $deps))) === false) {
    fail("could not write {$depsOut}");
}

// --- md / txt -----------------------------------------------------------------
if ($format === 'md' || $format === 'txt') {
    $target = $format === 'md' ? 'markdown' : 'plain';
    $parseOptions = new Options(extensions: $extensions, includes: $includes);
    try {
        $parsed = Carve::parseWithDiagnostics($source, $parseOptions);
        foreach ($parsed->diagnostics as $d) {
            if ($includes !== null && str_starts_with($d->code->value, 'include')) {
                $file = is_string($d->file ?? null) && !str_starts_with($d->file, '/') ? " in {$d->file}" : '';
                fwrite(STDERR, "warning: {$d->message} [{$d->code->value}]{$file}\n");
            }
        }
        echo Carve::writeTo($target, $parsed->tree);
        exit(0);
    } catch (Throwable $e) {
        fail("{$target} export failed: {$e->getMessage()}");
    }
}

// --- html ---------------------------------------------------------------------
$result = Carve::renderWithDocumentTransforms($source, $bundle->transforms(), $options);
foreach ($result->diagnostics as $d) {
    if ($includes !== null && str_starts_with($d->code->value, 'include')) {
        $file = is_string($d->file ?? null) && !str_starts_with($d->file, '/') ? " in {$d->file}" : '';
        fwrite(STDERR, "warning: {$d->message} [{$d->code->value}]{$file}\n");
    }
}

// Renderers may indent extension divs differently. Keep the emitted HTML stable
// across the two engines without changing its element structure.
echo preg_replace('/^[ \t]+(?=<div\b)/m', '', $result->html);
