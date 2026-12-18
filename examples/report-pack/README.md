# Report Pack

Report Pack uses HelloHQ's selected portfolios to prepare **Standard Financial
Reports** and **Meeting-ready Packs** in English and Simplified Chinese. The
Official package keeps the ID `com.hellohq.report-pack`. This directory builds
the 1.2.0 candidate. Its 0.5.4 minimum is provisional until a compatible
HelloHQ build ships and is verified. The public catalogue continues to
offer the existing signed 1.1.0 release in the meantime.

Use the portfolio's report action to preselect that portfolio, or open
**Family Office → Reports** in an eligible workspace. Family Office can always
generate a fresh Standard PDF through its native report action. The
Meeting-ready Pack uses an Enterprise SFO or Enterprise MFO entitlement.
Shared workspace preview and file save each use the host's current access
decision.

## Figures and review

HelloHQ supplies a frozen workspace snapshot of selected portfolio names,
exact per-currency recorded subtotals, valuation coverage and dates. Both PDF
paths use this snapshot. The report shows its generation time separately.
Incomplete figures retain their recorded subtotal when available. The
affected net worth stays unavailable. The report identifies currency
equivalents with missing exchange rates.

Family Office can confirm ownership evidence against the recorded holdings.
The combined report counts a verified shared interest once. Confirmed
same-group loan balances can appear in a separate adjusted subtotal when both
recorded sides still agree with the currency, date and outstanding balance.

Standard can save A4 PDF, HTML, Markdown and text. Meeting-ready adds editable
brief and discussion points based on recorded gaps. A saved draft freezes
the figures. Confirming its PDF creates a checked revision the office can
reopen and save byte for byte. A refreshed draft needs confirmation again.

**Family Office → Reports → Meeting records** retains the exact PDF used at
the meeting and dated corrections. The archive belongs to the selected
workspace and is encrypted on the device. An authorized preparer can compare
an externally edited copy with the checked PDF and record any discrepancy.
Use the office's approved process to give authorized family readers a copy.

## Package

- `report_pack.py` prepares the report model and renders text output. Its
  Tier-1 sidecar is bundled with the Python SDK into `plugin.py`.
- `ui/` builds the TypeScript WebView, PDF-lib renderer and PDF.js preview.
  The PDF displayed in preview is the file offered to the host for saving.
- The host permissions are `read:portfolio_names`, `read:aggregated_values`,
  and `write:external_output`. The calculation and archive APIs are bound to
  the active workspace and the authorized scope.

See the [Report Pack protocol PR](https://github.com/HelloHQ/plugin-protocol/pull/8)
for the host context, report arguments, and snapshot.

## Build and test

Use Python 3.11 or later and Node.js 22.13 or later. CI and the Report Pack
release workflow use Node.js 22.

```sh
./build.sh
REPORT_PACK_REQUIRE_BUILD=1 uv run --no-project --with pytest pytest
(cd ../../sdks/js && npm test)
```

`build.sh` writes `plugin.py` and `ui.zip`. The unit and bundle tests run
with synthetic portfolio data. A developer-mode install can serve the
candidate manifest and built artifacts on loopback.

```sh
python3 stage_local.py /tmp/hellohq-report-pack --port 8765
python3 -m http.server 8765 --bind 127.0.0.1 --directory /tmp/hellohq-report-pack
```

Open `http://127.0.0.1:8765/manifest.json` from the app's developer plugin
hub. Use a verification-enabled macOS build with its WebView and Tier-1
runtimes for the signed
[1.1.0 comparison](https://github.com/HelloHQ/plugin-sdk/releases/tag/report-pack-v1.1.0)
and signed upgrade checks. The existing Official release and its original
text exports serve as the pilot comparator.
