# hqplugin CLI

Build, test, and publish HelloHQ plugins.

A `cli/vX.Y.Z` tag builds Linux, macOS, and Windows binaries and attaches them
to a GitHub release. Until that tag exists, run it from this repo. It stays off
pub.dev: `cli/pubspec.yaml` depends on the in-repo mock host (`publish_to: none`).

```bash
dart pub get
dart run bin/hqplugin.dart --help

# Build: compile a Rust crate to the Tier-2 Wasm the host loads.
dart run bin/hqplugin.dart build --lang rust --entry path/to/crate --out plugin.wasm

# Test: run it locally through a real Wasm runtime + the mock host.
dart run bin/hqplugin.dart test --wasm plugin.wasm --grant read:portfolio_names

# Publish: pin the released files in the plugin registry (plan only).
dart run bin/hqplugin.dart publish --dry-run

# Author keys: create the hybrid key pair, enroll it, then sign what you publish.
dart run bin/hqplugin.dart keys generate --out ~/.hqplugin/keys
dart run bin/hqplugin.dart keys enroll --keys ~/.hqplugin/keys --slug acme-labs \
  --prefix com.acme. --github-user octocat
dart run bin/hqplugin.dart publish --sign-key ~/.hqplugin/keys --submit
```

## `test`

`test --wasm <file> --grant <perm> [--grant <perm> ...]` runs the plugin through
a real, vendored Wasm runtime (Wasmtime, the same engine the app uses), wiring
the [`mock-host`](../mock-host) as the `env.hq_read` backend, and pretty-prints
the declarative tree the plugin returned (plus any emitted events).

- `--fixture <json>` seeds portfolios/currencies (defaults to a small demo set).
- `--input <json>` sets the run input (default `{"function":"main","args":{}}`).
- Execution is fuel-bounded, so a runaway plugin traps rather than hanging.

The runtime needs `libwasmtime`, provisioned by
`scripts/fetch-wasmtime-libs.sh` (or point `$HQPLUGIN_WASMTIME_LIB` at a copy).
Because the mock serves the exact `hq_read` protocol the real host does, a plugin
that renders correctly here renders correctly in the app.

### Tier 1 sidecars (`--sidecar`) and proposing

`test --sidecar <plugin.py|dir> --grant <perm> ...` spawns a Python sidecar and
answers its host calls with the mock host (`ai_complete`, `storage_*`,
`http_request`, `propose`). `--input <json>` is sent as the run's `input`.

A plugin that proposes holdings or values needs the propose permission **with
its asset kinds**, as the manifest's `scope.kinds` has them:

```bash
dart run bin/hqplugin.dart test --sidecar examples/wallet-tracker \
  --grant network:fetch --grant propose:holdings=crypto_ticker \
  --input '{"function":"scan","args":{"btc_addresses":["..."]}}'
```

The mock host validates the batch with the host's closed set of reason codes,
queues it in memory and prints what it queued; nothing is saved. A bare
`propose:holdings` (no kinds) is not a grant, as in the real host. See
[`mock-host`](../mock-host) for what the mock does and does not model.

## `build`

`build --lang rust --entry <crate-dir> --out <file>` runs
`cargo build --target wasm32-unknown-unknown --release`, copies the resulting
`.wasm` to `--out`, and componentizes it. It reports clear errors for a missing
`Cargo.toml`, a missing toolchain (`cargo`), or a missing target (`rustup target
add wasm32-unknown-unknown`). (Pass the **leaf** crate directory as `--entry`;
Cargo workspaces share a target dir.)

`--lang go` compiles the package with `GOOS=wasip1 GOARCH=wasm go build`.
`--lang typescript|python` are recognised but not yet wired.

### Streaming inference (`--inference`)

`--inference` builds the streaming-inference variant (async `run` draining
`inference.complete`'s `stream<string>`). For **Rust** the world is selected in
the crate's `wit_bindgen::generate!`, so the build command is unchanged. For
**Go** it uses the currently-unreleased toolchain (see
`examples/component-quickstart-go/inference`):

```bash
dart run bin/hqplugin.dart build --lang go --inference \
  --entry path/to/go-plugin \
  --wit ../sdks/go/wit \                     # or $HQ_PLUGIN_WIT — defines hellohq-plugin-inference
  --go /path/to/go-wasi-on-idle/bin/go \     # or $HQ_GO_WASI_ON_IDLE (dicej/go fork)
  --adapter /path/to/wasi_snapshot_preview1.reactor.wasm  # or $HQ_WASI_ADAPTER
```

It compiles the `wasip1` core with the fork (`-buildmode=c-shared`), embeds the
WIT against the `hellohq-plugin-inference` world, and adapts it into a Component.
Each required input has a clear error if missing. Plain `go` compiles but the
component traps at runtime in the stream wait, so the fork is required.

## `publish`

`publish` pins a released plugin in the
[plugin registry](https://github.com/HelloHQ/plugin-registry) and opens (or
updates) the registry pull request. Run it from the plugin directory (the one
with `manifest.json`).

The registry pins the SHA-256 of what `wasm_url`, `ui_bundle_url` and an https
`sidebar_icon` **serve**, so publish never hashes a local file. It downloads each URL (https only,
redirects followed, at most 64 MiB, the registry's limit), checks that a Wasm
plugin starts with the `\0asm` magic number (a sidecar ships its `.py`), and
pins the hash of those bytes. The all-zero placeholder hash is never pinned.

```bash
# The manifest's wasm_url (and ui_bundle_url) already point at released files:
hqplugin publish                        # plan: download, hash, diff, PR preview
hqplugin publish --submit               # open the registry PR

# Create the GitHub Release from the local files first:
hqplugin publish --release --bump patch --submit
```

### Where the URLs come from

- **Default**: the manifest's `wasm_url` / `ui_bundle_url` / `sidebar_icon`,
  as released.
- **`--release`**: creates a GitHub Release on the plugin repo with
  `gh release create <tag> <files> --target <HEAD>` and points the URLs at
  `https://github.com/<repo>/releases/download/<tag>/<file>`, then downloads
  them again and pins what GitHub serves.
  - `--repo owner/name` (default: from `git remote get-url origin`),
    `--tag` (default `v<version>`), `--wasm` (default `./plugin.wasm`, or
    `./plugin.py` for a sidecar), `--ui-bundle` (default `./ui.zip` when
    `ui_type` is `webview`), `--icon` (see the sidebar icon below).
  - Releases are immutable. If the tag already exists, nothing is uploaded:
    its assets are downloaded and reused when byte-identical to the local
    files, and publish fails otherwise (bump the version).
  - The plugin repo's git tree must be clean (`--allow-dirty` to override).

### Sidebar icon

The app draws a local copy of the icon that it downloaded once at install
and checked against `sidebar_icon_hash_sha256`; it never loads an unpinned
icon. So:

- An **https** `sidebar_icon` is downloaded (at most 64 KiB) and must be a
  plain SVG: no `<script>`, `<foreignObject>`, event-handler attribute,
  DOCTYPE/entity, `@import`, `javascript:` URL, external `href` / `url()`, or
  element that loads content (`image`, `use` of another file, `style`, ...).
  Publish pins `sidebar_icon_hash_sha256` from the served bytes. The rules live
  in `lib/src/publish_icon.dart`, mirroring the registry's
  `scripts/verify-artifacts.mjs` (the source of truth).
- A **relative** `sidebar_icon` is a path inside a WebView plugin's UI bundle:
  the bundle's hash covers it, so it gets no icon hash (a stale one is
  dropped).
- Any other scheme (`http:`, `data:`, `file:` ...) is refused.

With `--release`, an https `sidebar_icon` is re-released with the plugin: the
local icon (`--icon <path>`, default `./icon.svg`) is uploaded and
`sidebar_icon` is pointed at the new release, then round-trip hashed. If there
is no local icon, the existing URL is pinned as served, with a warning when it
points at another release. A manifest without `sidebar_icon` gets one only from
an explicit `--icon`; a stray `./icon.svg` is never added on its own.

### Version

`--version X.Y.Z` or `--bump patch|minor|major` (from the manifest's
`version`; not both). Without either, the manifest's `version` is used. The
release tag and the registry manifest use the same version. A version must be
higher than the registry's; re-running a publish whose result the registry
already has is a no-op.

### The registry copy of the manifest

- `signatures` are always removed; the registry's signing pipeline signs after
  merge. (An author who holds a key adds `author-signatures.json` beside the
  manifest instead: see [Author signatures](#author-signatures).)
- `trust_tier` and `publisher_signing_key_id` are set by the registry team: on
  an update they are copied from the registry's current manifest, for a new
  plugin they are removed.
- `provenance: enterprise` and commercial licensing are refused.
  `provenance: core` is refused unless `--first-party`.
- `--first-party` (HelloHQ maintainers; checked with
  `gh api orgs/HelloHQ/members/<login>`) allows `core` and keeps the
  manifest's `trust_tier`. Registry CI and review remain the real gate.
  First-party plugins are signed by the HelloHQ signer, so `--first-party`
  cannot be combined with `--sign-key` (exit 64).

### `--submit`

Needs `gh` (logged in) and `node`. Publish first asks GitHub whether you can
push to `HelloHQ/plugin-registry` (`gh api repos/HelloHQ/plugin-registry --jq
.permissions.push`) and says which path it takes:

- **Push access** (registry maintainers): it clones the registry itself and
  pushes the branch there; the PR's head is `publish/<id>/<version>` in the
  registry. No personal fork is created.
- **No push access**, or the check fails: it uses your fork
  `<login>/plugin-registry` (created on first use); the PR's head is
  `<login>:publish/<id>/<version>`.

In the clone, on branch `publish/<id>/<version>` (from upstream `main`), it
writes `plugins/<id>/manifest.json` (2-space JSON). It then runs the registry's
own scripts from the clone:

- `node scripts/build-index.mjs` (the regenerated `index.json` is committed);
- `node scripts/check-pr-signatures.mjs`;
- `node scripts/verify-artifacts.mjs` (a missing `wasm-tools` is only a
  warning, since CI runs it; any other failure stops before the push).

The branch is force-pushed, so re-running the same version updates the open
PR (found by its head, in either path) instead of opening another. Publish only
ever pushes a branch named exactly `publish/<id>/<version>`, with an explicit
`refs/heads/` refspec; anything else (such as `main`) is refused with exit 70. The PR is titled `Add plugin: <id> <version>`
or `Update plugin: <id> <old> → <new>`; its body lists the pinned hashes and
their URLs, the permission changes on an update, and a note when the plugin
declares Verified-only capabilities (the registry team assigns the tier).

### Plan only

Without `--submit`, or with `--dry-run`, nothing is changed: no release, fork,
push or PR. Publish still downloads and hashes the artifacts, diffs the
registry manifest against the registry's `main`, and prints the PR it would
open. For a release that does not exist yet, the plan shows the local file's
hash; the real pin comes from the download after the release is created.

Exit codes: 64 usage, 65 invalid data (including a signing key the registry has
not enrolled), 66 missing input (including a missing key directory), 69 tool or
service unavailable (including OpenSSL older than 3.5 and a registry without
author signatures), 70 internal refusal (a push of a non-`publish/` branch, or
signatures that do not verify before the push), 77 not permitted
(`--first-party` for a non-member).

### Author signatures

An author who holds a hybrid key (Ed25519 + ML-DSA-65) signs the artifact
itself, so the registry can show the plugin as Verified under the author's
enrolled key. Three steps; the first two are once per author:

1. **Create the keys.**

   ```bash
   hqplugin keys generate --out ~/.hqplugin/keys
   ```

   This writes `ed25519.pem` and `ml-dsa-65.pem` (private and always encrypted,
   readable by your user only), `key-protection.json` (how they open, see
   [Key protection](#key-protection)) and `public-keys.json`, the two raw public
   keys. It never overwrites an existing key, and prints only the public keys
   and the file paths.
2. **Build the enrollment.** The registry enrolls an author through a reviewed
   PR that adds `authors/<slug>.json`: your identity, your two public keys, the
   plugin id prefixes you may sign and a proof that you hold each of the keys.
   `keys enroll` writes that file from the keys of step 1:

   ```bash
   hqplugin keys enroll --keys ~/.hqplugin/keys --slug acme-labs \
     --prefix com.acme. --github-user octocat \
     --registry-dir ~/src/plugin-registry
   ```

   - `--slug` is 3-40 characters of `a-z`, `0-9` and `-`; it names the file.
   - `--prefix` (repeat it, up to 8) is a plugin id namespace you may sign:
     dotted, ending in `.`, with at least two labels (`com.acme.` covers
     `com.acme.widget`). `com.hellohq.` and anything under it is reserved. The
     prefixes are sorted for you, as the registry requires, and the proofs
     cover the sorted list.
   - Identity is `--github-user <login>`, which looks up the **numeric**
     account id with `gh api users/<login>` (the id survives a rename, the
     login does not) and warns when `gh` is logged in as a different account;
     or `--oidc-subject <id>` with `--oidc-issuer <https url>` (default
     `https://github.com`; a GitHub subject must be the numeric id).
   - `--keys` defaults to `$HQPLUGIN_AUTHOR_KEY_DIR`, `--openssl` to
     `$HQPLUGIN_OPENSSL` or `openssl` on PATH (ML-DSA-65 needs 3.5+ to read
     your key, see OpenSSL below).
   - `--out` is where the file goes, default `./<slug>.json`. It never
     overwrites an existing file (exit 65).
   - `--registry-dir` is a checkout of the plugin registry. The registry's own
     `scripts/check-authors.mjs` then runs on a scratch copy of its enrolled
     authors plus your file, so a key you reuse or a prefix that overlaps an
     enrolled author is refused now (exit 65, the registry's text, no file
     written) instead of in your PR. It needs Node 24.7 or later (the check
     verifies ML-DSA-65); without node, or with an older one, it warns and
     skips. Without `--registry-dir` those cross-author checks run only in the
     registry's CI.

   Everything is validated before anything is signed. The proofs are an Ed25519
   and an ML-DSA-65 signature (`openssl pkeyutl -sign -rawin`, the same as for
   artifacts) over the registry's enrollment statement; the registry refuses an
   enrollment without both. The command verifies each against the public key
   in the file it is about to write and exits 70 without writing if either
   does not verify. It prints the file path, the PR steps and the custody
   reminder, and never prints private material. Exit codes: 64 usage, 65 bad
   data (invalid slug, prefix or identity, unknown GitHub user, would
   overwrite, the registry's check refused), 66 a key file or the registry
   checkout is missing, 69 OpenSSL or `gh` unavailable, 70 internal
   inconsistency.
3. **Send it to the registry.** Enrollment is a reviewed PR, one author per PR:
   fork and clone [`HelloHQ/plugin-registry`](https://github.com/HelloHQ/plugin-registry),
   put the file at `authors/<slug>.json`, commit it on its own and open the PR
   against `main`. The registry's CI re-checks the file; a maintainer reviews
   it. After the merge the registry's signer issues your certificate. Its
   schedule is best effort, so ask a maintainer to dispatch the signer to have
   it issued straight away. The format is in the registry's
   [`authors/README.md`](https://github.com/HelloHQ/plugin-registry/blob/main/authors/README.md).

Then publish with the key directory (`--sign-key <dir>` or
`$HQPLUGIN_AUTHOR_KEY_DIR`):

```bash
hqplugin publish --sign-key ~/.hqplugin/keys            # plan, shows the statement
hqplugin publish --sign-key ~/.hqplugin/keys --submit   # opens the PR
```

The PR then also contains `plugins/<id>/author-signatures.json` (an earlier one
is replaced, not merged). Publish signs the *artifact statement*
(`hellohq-plugin-artifact/v1`: id, version, trust tier, execution mode and the
two hashes), not the plugin file, and before pushing it:

- verifies both signatures with the public half of your keys;
- runs the registry's own `scripts/author-signatures.mjs check` on a scratch
  copy of the registry clone, and stops (exit 65) if your key is not an enrolled
  author key whose `id_prefixes` cover the plugin id.

**The trust tier.** The statement includes `trust_tier`, and the registry team
sets `trust_tier: verified` when it merges, not the submitter. So publish signs
the statement of the manifest *as it will be*: the registry manifest with
`trust_tier` forced to `verified`. The manifest in the PR itself keeps
`trust_tier` unset (as for every non-first-party publish, and the PR body says
so), which means the registry's check accepts the signatures only once the tier
is `verified`; the registry's own check on the PR as opened reports that, and
this is expected. If a registry maintainer sets any other tier, the signatures
no longer match and you publish again.

**OpenSSL.** Both algorithms run through the `openssl` command line, so the CLI
adds no crypto library. ML-DSA-65 needs **OpenSSL 3.5 or newer**; Ed25519 only
needs 3.0. `keys generate` and `--sign-key` check with a throwaway ML-DSA key
and exit 69, naming the version they found, when it is missing or too old. Use
`--openssl <path>` or `$HQPLUGIN_OPENSSL` for a specific binary; otherwise
`openssl` on PATH is used. On macOS, Homebrew's `openssl@3` is keg-only, so
`--openssl "$(brew --prefix openssl@3)/bin/openssl"`. The system `openssl` on
macOS is LibreSSL and cannot do ML-DSA. The `openssl` that ships with Git for
Windows may be older than 3.5: check `openssl version`. The keys are the
ordinary encrypted PEM files openssl writes, so `node
scripts/author-signatures.mjs sign --ed25519-key ed25519.pem --mldsa-key
ml-dsa-65.pem` in the registry and this CLI sign interchangeably; the script's
openssl asks for the passphrase, so give it a passphrase copy from `keys
export`.

**Custody.** The private keys never leave your machine: they are only paths
handed to `openssl`. The CLI looks only at a file's PEM header line, to see
whether it is encrypted, and never reads, prints, logs or uploads the keys (the
PR carries signatures and public keys only). Make a backup with `keys export`
and keep it offline. Lost keys cannot be recovered; losing them means enrolling
new ones. If a key leaks, ask the registry to revoke your enrollment
(`"revoked": true` in `authors/<slug>.json`); apps then stop trusting your
certificate on their next catalog refresh.

#### Key protection

The key files are PKCS#8 PEM encrypted with AES-256 and a scrypt-derived key.
What opens them is one of:

| `--protection` | What opens the files |
|---|---|
| `keychain` (default) | A random 256-bit secret in the macOS Keychain, Windows Credential Manager or the Linux Secret Service (needs `secret-tool`, package `libsecret-tools` or `libsecret`). |
| `passphrase` | A passphrase you type: at least 12 ASCII characters. Also the default when there is no keychain. |

Without a keychain or a terminal to ask on, `keys generate` stops (exit 69): it
never writes unencrypted keys. For a script, `--new-passphrase-file <file>` sets
the passphrase of new keys, and `--passphrase-file <file>` or
`$HQPLUGIN_AUTHOR_KEY_PASSPHRASE_FILE` opens existing ones. The passphrase is the
first line of the file. There is no variable for the passphrase itself, because
every program the CLI starts would inherit it.

```bash
# Keys made by hqplugin 0.1 are not encrypted. Encrypt them in place; they stay
# the same keys, so your enrollment still holds.
hqplugin keys protect --keys ~/.hqplugin/keys

# A backup: a copy under a passphrase. The files of a keychain-protected
# directory open only with this computer's keychain, so copying them is not one.
hqplugin keys export --keys ~/.hqplugin/keys --out /Volumes/backup/hqplugin-keys

# Restore it on a new computer.
hqplugin keys export --keys /Volumes/backup/hqplugin-keys \
  --out ~/.hqplugin/keys --protection keychain
```

`publish` and `keys enroll` still sign with unencrypted keys, and warn. After
`keys protect`, unencrypted copies can remain in backups, snapshots and synced
folders; delete them.

What this does and does not cover: a copied key directory, backup or disk is
useless without the keychain or the passphrase. A program running as you while
the keychain is unlocked can still ask for the secret. macOS then asks you first
when the program is not the one that saved it, so it also asks again after an
`hqplugin` update; with `dart run`, that program is `dart` itself. Windows and
most Linux keyrings do not ask.

The tests for this are `test/author_signing_test.dart` (statement vectors from
the registry, the signer against a fake and a real openssl) and
`test/author_signing_interop_test.dart`, which checks the CLI's signatures with
the registry's scripts and, when `$HQPLUGIN_MLDSA_VERIFY_LIB` points at a built
[mldsa-verify](https://github.com/HelloHQ/mldsa-verify), with the app's
ML-DSA-65 verifier.
`keys enroll` is covered by `test/author_enrollment_test.dart` (the enrollment
statement and record rules pinned to the registry's real `authors/calvin.json`,
and the command against a fake openssl, `gh` and `node`) and
`test/author_enrollment_interop_test.dart`, which enrolls freshly generated
keys and has the registry's own `scripts/check-authors.mjs` accept the file and
refuse a reused key and an overlapping prefix. They use `$HELLOHQ_PLUGIN_REGISTRY_DIR` (a plugin-registry
checkout; `HELLOHQ_REQUIRE_REGISTRY=1` fails instead of skipping) and
`$HQPLUGIN_OPENSSL`; the ML-DSA ones skip without OpenSSL 3.5+ unless
`HQPLUGIN_REQUIRE_OPENSSL_PQ=1`.
Key protection is covered by `test/key_protection_test.dart`, and the system
keychains by `test/secret_store_test.dart`: a temporary keychain file on macOS,
Credential Manager on Windows, and on Linux a throwaway keyring session
(`HQPLUGIN_TEST_SECRET_SERVICE=1`).

`test/publish_network_test.dart` dry-runs against the real released
hello-world; it runs only with `HQPLUGIN_NETWORK_TESTS=1`.

> Distributed via pub.dev and Homebrew when complete.
