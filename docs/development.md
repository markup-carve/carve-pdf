# Development

## Tests

`tests/test.sh` renders the fixtures under `tests/fixtures/` with every available
backend and asserts structural invariants (bold -> `<strong>`, `list-table` -> real
`<table>`, `mermaid`/`chart` blocks, page-geometry validation, ...). It runs whichever
of php/js is present and fails if neither is.

```bash
./tests/test.sh
```

CI (`.github/workflows/ci.yml`) runs it against both Carve 0.2 engines,
built from the release tags `engine-pins.json` names. To move a pin, change the version there;
`make deps`, CI and the release checks all read that file.
The corpus job renders 0.2 conformance examples on both backends and fails when
the output drops words their expected HTML carries:

```bash
python3 tests/corpus-content.py _deps/carve-js/data/conformance/examples.json --sample 300
```

The shared setup (engines, `websocket-client`, `poppler-utils`) is the composite
action in `.github/actions/setup`, which `tag.yml` and `release.yml` use as well.

## Cutting a release

The version lives in two places: `CRV2PDF_VERSION` in `crv2pdf.sh`, which is what
`crv2pdf --version` prints, and the newest `## [x.y.z]` heading in `CHANGELOG.md`.
Move both in one pull request and merge it.

Then write the notes as a draft release and start `.github/workflows/release.yml`
with the version. It checks the version, the draft notes, and the suite against the
published engines that `engine-pins.json` names. Its `tag` job waits for approval,
creates the tag, and the draft is published. Do not push the tag by hand:
`.github/workflows/tag.yml` checks such a tag only after it exists.

Rehearse before a release. `tag.yml` takes a tag name as a dispatch input and
checks the branch you point it at:

```bash
gh workflow run tag.yml --ref main -f tag=0.2.0
```

`tests/version-gate.sh <tag>` is the check on its own, and `tests/test.sh` runs it
both ways so a pull request shows it going red as well as green.
