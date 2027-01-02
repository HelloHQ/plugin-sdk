# Releasing the SDKs and hqplugin

A tag is the release. Each package has its own version and tag:

| Tag | Publishes | Version comes from |
|---|---|---|
| `sdks/rust/vX.Y.Z` | crates.io `hellohq-plugin-sdk` | `sdks/rust/Cargo.toml` |
| `sdks/js/vX.Y.Z` | npm `@hellohq/plugin-sdk` | `sdks/js/package.json` |
| `sdks/python/vX.Y.Z` | PyPI `hellohq-plugin-sdk` | `sdks/python/pyproject.toml` |
| `sdks/go/vX.Y.Z` | Go module `github.com/HelloHQ/plugin-sdk/sdks/go` | the tag |
| `cli/vX.Y.Z` | GitHub release with hqplugin archives | `cli/pubspec.yaml` |

crates.io, PyPI and npm never accept the same version twice, and the Go module
proxy keeps a tag's content for good. Never move a tag; release a new version.

## Every release

1. Bump the version in the package's file (and `hqpluginVersion` in
   `cli/bin/hqplugin.dart` for the CLI), and merge it to `main`.
2. Try the package. This builds it, checks its contents, installs it into a
   clean folder and uses it. It publishes nothing:

   ```bash
   python3 scripts/package_smoke.py rust     # or js, python, go, cli
   ```
3. Tag that commit of `main` and push the tag:

   ```bash
   git tag sdks/python/v0.2.0 <commit> && git push origin sdks/python/v0.2.0
   ```
4. Approve the `sdk-release` environment when the workflow asks (crates.io, npm
   and PyPI).

The workflow refuses a tag that differs from the package's version or that is
not on `main`.

## One-time setup

The workflow stores no registry token. Each registry is told to trust
`release-sdks.yml` in this repository, running in the `sdk-release` environment.

1. **GitHub:** create the environment `sdk-release` with required reviewers, and
   limit it to tags matching `sdks/*/v*`.
2. **PyPI:** add a *pending* trusted publisher for `hellohq-plugin-sdk`: owner
   `HelloHQ`, repository `plugin-sdk`, workflow `release-sdks.yml`, environment
   `sdk-release`. The first tag then creates the project. A pending publisher
   does not reserve the name.
3. **crates.io and npm:** trusted publishing is set on an existing package, so
   an owner publishes the first version by hand, from a clean checkout of the
   commit to be tagged, signed in to that registry:

   ```bash
   (cd sdks/rust && cargo publish)
   (cd sdks/js && npm ci && npm publish --access public)
   ```

   Then add the trusted publisher in the package's settings with the same four
   values as PyPI, turn off token publishing there, and sign out. Later
   versions go through the tag. (Don't push the tag for a version published by
   hand: the registry would refuse it.)
4. **Go and hqplugin** need no account.
