# @hellohq/plugin-sdk (TypeScript / JavaScript)

Build Tier-2 HelloHQ plugins in TS/JS, two ways:

- **Component Model** (`@hellohq/plugin-sdk/component`) — a headless plugin
  compiled to a WebAssembly **component** against the canonical
  `hellohq:plugin@0.1.0` WIT with [`jco`](https://github.com/bytecodealliance/jco)
  + `componentize-js`. This is the JS analogue of the Rust SDK.
- **WebView UI** (`@hellohq/plugin-sdk`) — a typed `HQHost` wrapper over the
  host-injected `HQBridge` for plugin UIs.

Both share `PROTOCOL_VERSION = "0.1.0"`.

```bash
npm install @hellohq/plugin-sdk
```

---

## Component Model plugins (`@hellohq/plugin-sdk/component`)

```ts
import { hq, definePlugin } from "@hellohq/plugin-sdk/component";

const enc = new TextEncoder();

export const guest = definePlugin({
  init() {
    hq.log.info("my-plugin starting");
  },
  run(_input) {
    const names = hq.workspace.readPortfolioNames();         // throws ApiError on denial
    hq.storage.set("count", new Uint8Array([names.length]));
    hq.events.emit("scanned", enc.encode("ok"));
    return enc.encode(`${names.length} portfolios`);
  },
  metadata() {
    return { id: "my-plugin", version: "0.1.0" };
  },
});
```

The export **must** be named `guest` (it matches `export guest;` in the WIT
world). A complete, component-verified example is in
[`examples/component-quickstart-js`](https://github.com/HelloHQ/plugin-sdk/tree/main/examples/component-quickstart-js).

### API surface

All under the `hq` namespace — each function maps 1:1 onto a `hellohq:plugin/*`
import. Gated calls **return the value or throw an `ApiError`** (jco maps the WIT
`result<T, api-error>` to "return `T` / throw `api-error`"); this mirrors the
Rust SDK's `Result<…, ApiError>` in JS-idiomatic form.

| Namespace | Functions |
|---|---|
| `hq.workspace` | `readPortfolioNames`, `readSheetStructure`, `readAssetCount`, `readCurrencyRates`, `readAggregatedValues` |
| `hq.storage` | `get`, `set`, `delete`, `clear`, `listKeys` |
| `hq.events` | `emit(kind, payload)`, `emitEvent(event)` |
| `hq.log` | `trace`, `debug`, `info`, `warn`, `error`, `write(level, msg)` |
| `hq.inference` | `complete(messages, opts)` → `Promise<ReadableStream<string>>` (streaming), `collect(stream)`, message builders `user`/`system`/`assistant` — **see the inference caveat below** |

Plus:

- **`definePlugin({ init?, run, metadata })`** — defines the `guest` exports
  (`init` defaults to a no-op). The JS analogue of the Rust `Plugin` trait +
  `export_plugin!`.
- Clean re-exports of the generated records/errors: `ApiError`,
  `PortfolioName`, `CurrencyRate`, `SheetSummary`, `SheetInfo`, `AssetCount`,
  `CategoryCount`, `AggregatedSummary`, `CategoryTotal`, `PluginEvent`,
  `ChatMessage`, `InferenceOpts`, `PluginMetadata`, `LogLevel` — plus
  `isApiError(e)` to narrow a caught value.

The generated raw bindings live in `src/generated/` (escape hatch); regenerate
with `npm run gen:types`.

### Build workflow

jco's StarlingMonkey loader resolves only the single entry module plus the
`hellohq:*` / `wasi:*` virtual imports, so you **bundle to one ESM file first**
(esbuild/rollup), then componentize:

```sh
# 1. bundle, keeping the host virtuals external
npx esbuild src/plugin.ts --bundle --format=esm --platform=neutral \
  --external:'hellohq:*' --external:'wasi:*' --outfile=dist/plugin.bundle.js

# 2. componentize against the vendored WIT (build world omits `inference` — see below)
npx jco componentize dist/plugin.bundle.js \
  --wit wit --world-name hellohq-plugin-component \
  -o my_plugin.component.wasm

# 3. inspect imports/exports
wasm-tools component wit my_plugin.component.wasm   # or: npx jco wit ...
```

See the example's [`build.sh`](https://github.com/HelloHQ/plugin-sdk/blob/main/examples/component-quickstart-js/build.sh).

### ⚠️ JS plugins require host WASI

jco embeds the **StarlingMonkey JS engine** into every component. The built
component therefore imports a `wasi:*` surface
(`wasi:io/cli/clocks/filesystem/random/http`) **in addition** to the
`hellohq:plugin/*` capabilities — the engine needs it to run. **The host must
provide a WASI environment (e.g. `wasmtime-wasi`) to instantiate a JS plugin.**
This is the key difference from the no-std Rust guests, which import *only*
`hellohq:plugin/*` and need no WASI. JS components are also large (~12 MB, the
engine) vs a few KB for Rust.

The host still gates every capability: an import the host does not wire is
structurally unreachable. `wasi:sockets`/`wasi:filesystem` write access is never
granted app-side.

### ⚠️ Inference / streaming: verified working, but only on an unreleased toolchain

`hq.inference.complete` is declared against the canonical WIT
(`-> stream<string>`). On the **released** toolchain it is not buildable:
**componentize-js 0.21.0 cannot componentize a world that imports a WIT `stream`
type** (it panics in the StarlingMonkey embedding splicer). So the default build
world (`hellohq-plugin-component`) omits `inference`, and `hq.inference.*` is
loaded lazily — plugins that don't use it build cleanly; a plugin that *does*
call it cannot be componentized on the pinned toolchain.

**It does work on the unreleased stack, verified end-to-end.**
[`dicej/componentize-js`](https://github.com/dicej/componentize-js) (a Rust +
mozjs + wit-dylib reboot with stream/future support) built a JS plugin against
the `hellohq-plugin-inference` world that drains `inference.complete`'s
`stream<string>`; it ran on a component-model-async host and returned the
streamed completion. It needs a **Linux** build (WASI-SDK 30 + `libclang` ≥ 19)
and one upstream `pop_record` field-order fix. The JS `stream<T>` runtime side
also ships separately in
[`@bytecodealliance/preview3-shim`](https://github.com/bytecodealliance/jco/tree/main/packages/preview3-shim).
So JS is where Go was before its spike — real and working, just not yet in a
published release. (Rust + Go build streaming inference today; Rust on released
tools, Go on an unreleased toolchain.) See [`wit/README.md`](https://github.com/HelloHQ/plugin-sdk/blob/main/sdks/js/wit/README.md).

### Vendored WIT

[`wit/hellohq-plugin.wit`](https://github.com/HelloHQ/plugin-sdk/tree/main/sdks/js/wit) is vendored from the SSOT,
`HelloHQ/plugin-protocol`. Re-sync with `./scripts/sync-wit.sh` (or
`npm run sync:wit`). `wit/component.wit` is the SDK-local build world. See
[`wit/README.md`](https://github.com/HelloHQ/plugin-sdk/blob/main/sdks/js/wit/README.md).

### Toolchain versions

Pinned / verified on this machine:

| Tool | Version |
|---|---|
| `@bytecodealliance/jco` | 1.24.1 |
| `@bytecodealliance/componentize-js` | 0.21.0 |
| `wasm-tools` | 1.252.0 |
| Node | 22.x |

---

## WebView UI (`@hellohq/plugin-sdk`)

```ts
import { HQHost } from "@hellohq/plugin-sdk";

const host = new HQHost();
const portfolios = await host.readPortfolioNames();
const summary = await host.readAggregatedValues(portfolios[0].id);
const rows = await host.compute("compute_shares", { rows: [...] });
const { saved } = await host.writeExternal("report.md", markdown); // OS save dialog; write:external_output

host.on("computation-complete", (payload) => updateChart(payload));
```

The WebView talks only to the host via the injected, validated `HQBridge` — it
cannot reach the network (CSP `connect-src 'none'`) or the Wasm binary directly.

**Transport.** The HelloHQ app injects `window.HQBridge` with typed methods
(`read`, `compute`, `writeExternal`, `log`; see
`plugin_webview_init_script.dart` in the app). `HQHost` calls them whenever
they are present and maps a rejection to `HQPermissionError`
(`permission_denied`) or `HQHostError` (`code` = `bad_request`,
`compute_error`, `internal`). A bridge exposing only `postMessage` (dev
harnesses) still works through the legacy message transport.

**`writeExternal(name, content)`** (`write:external_output`, Verified, WebView
only) sends `{ action: "write_external", payload: { suggested_filename,
content_base64 } }`. A string is encoded as UTF-8 without a BOM; a `Uint8Array`
is sent unchanged. It resolves `{ saved: true }`, or `{ saved: false }` when the
person cancels the save dialog. The host's rules are checked first and reject
with `bad_request`: the filename must be non-empty, at most 255 characters and
contain no `/`, `\`, `..` or NUL (`writeExternalFilenameProblem`), and the
content at most 50 MB (`MAX_WRITE_EXTERNAL_BYTES`).

**`compute(fn, args)`**: the host accepts only strings, numbers, booleans and
flat arrays of them as `args` values — no nested objects and no `null`.

> **Known gap:** the `read*` methods' return types (`AggregatedSummary`,
> `AssetCount`, `SheetSummary`) do not match the shapes the app returns
> (`{ "portfolios": [...] }`, see `PluginDataAccessObject`).

`npm test` builds the SDK and runs `test/hqhost.test.mjs`: `HQHost` against a
verbatim copy of the app's shim (`test/fixtures/host-shim.js`) and a fake host
that validates like the app's `PluginWebViewBridge`. Re-copy the fixture when
the app's shim changes.

Protocol: https://github.com/HelloHQ/plugin-protocol
