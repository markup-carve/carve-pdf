# Vendored carve-css

`tokens.css`, `core.css`, `extensions.css` and `recipes.css` are copied
byte-for-byte from `@markup-carve/carve-css`.

Vendored from markup-carve/carve-css version 0.2.0, release tag 0.2.0,
synced 2026-12-04. The pin is a published release tag. The org dependency map
reads this line, so keep its shape when re-syncing.

There is no local delta. Verify against the published npm package:

```bash
npm pack @markup-carve/carve-css@0.2.0
# Compare package/src/{tokens,core,extensions,recipes}.css with these files.
```

## Why this is vendored

`carve-pdf` is a standalone shell CLI. `wrap.py` inlines these four files into
the self-contained HTML document it prints from, so it needs them as paths on
disk at build time and cannot resolve an npm package. Print-specific rules live
in `themes/base.css` and `themes/print.css`, above these unmodified copies.

## Not vendored

The package also ships `carve.css`, `contrast.css` and `print.css`.

- `carve.css` imports the other layers; `wrap.py` inlines the four parts.
- `contrast.css` handles screen reader preferences that a fixed-palette PDF does not use.
- `print.css` provides general browser print adjustments. This repository's
  `themes/print.css` owns its page geometry and print layout.

## Refreshing

Copy all four files from one published package version, then update the pin,
version and date above. Run `./tests/panels.sh` to check tab sets and code
groups in both the browser and the printed PDF. A previous CSS version hid
panels despite structurally correct HTML, so the browser gate matters.
