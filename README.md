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

Builds also start on their own: every 30 minutes the workflow reads the head
of the dependency's development branch and builds the wheels that are missing,
skipping versions already in the registry. A downstream CI starts no build
here; it only waits for the wheel to appear in the registry. GitHub pauses
scheduled workflows in a public repository after 60 days without activity;
re-enable it in the Actions tab if that happens.
