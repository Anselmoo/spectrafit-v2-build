# spectrafit-v2-build

Build-only repository. It holds a single manual workflow that compiles a
macOS arm64 development wheel of a private dependency at an exact commit and
uploads it to a private package registry. No source code lives here, and the
workflow keeps compiler output, artifacts and caches off this repository.

Run it from the Actions tab (**macOS dev wheel**) with the full commit SHA and
the matching development version. See the header of
`.github/workflows/macos-dev-wheel.yml` for the secrets it needs.
