# spectrafit-v2-build

Build-only repository. It holds a single manual workflow that compiles
macOS arm64 and Linux x86_64 development wheels of a private dependency at an exact commit and
uploads them to a private package registry. No source code lives here, and the
workflow keeps compiler output, artifacts and caches off this repository.

Run it from the Actions tab (**Dev wheel**) with the full commit SHA;
the development version is derived from the commit (the next release after
the `pyproject.toml` version, or `base` if set, plus `.dev<UTC commit time>`)
unless given, and shown in the job summary. Optionally run a quick test set
against the new wheel. See the header of `.github/workflows/dev-wheel.yml` for
the secrets it needs.
