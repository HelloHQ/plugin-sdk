# Private Fund Capital Notices

This HelloHQ Tier‑1 plugin reads searchable capital-call PDFs through the app's holding Documents tab. Uploading a notice lets the app scan it, extract a bounded page-text selection, and pass that text to the installed sidecar. The plugin returns candidate values with their page and line. HelloHQ shows the original and owns confirmation, revision history, and the analyst's personal reminder.

The initial English layout follows the [ILPA sample description letter](https://ilpa.org/resources-tools/resource-library/sample-cover-letter-description-letter/). Fixtures use fictional funds, dates and amounts. A scanned PDF or an unfamiliar layout can require manual entry. An ambiguous date, absent currency or conflicting value requires review.

The app sends one selected notice per invocation with the same Tier‑1 JSON envelope used by Report Pack. The inner function is **extract**, with **pages** in its args. Each page has a 1-based **page** number and **text**. The result schema identifier is **hellohq.capital-notice.extraction@1**. Each suggested field contains **value**, **raw**, **page** and 1-based **line**. Amounts are decimal strings and dates are ISO calendar dates. The **needs_review** object maps unresolved fields to machine-readable reasons.

When distinct call references or installments appear in the same PDF, the
parser asks for manual review. Confirm one obligation in the host, then use
**Review another obligation in this PDF** to review a separate row from the
same already-authorized source. The schemas and synthetic cases under
`tests/contract/` match the shared Capital Notices extraction contract in
[Plugin Protocol](https://github.com/HelloHQ/plugin-protocol).

## Test in HelloHQ

Run this from the plugin directory. It builds the plugin and serves the local manifest, package, and sample PDFs.

```sh
./serve
```

From the HelloHQ worktree, start the macOS Debug app with a test plan.

```sh
flutter run -d macos --dart-define=HELLOHQ_TEST_PLAN=sfo
```

Unlock an on-device vault. HelloHQ opens **Capital Notices QA** and seeds the **Private Funds** portfolio with **Cedar Examples Growth Fund II, L.P.**. Relaunch with `guest`, `free`, `essentials`, `pro`, `sfo`, `enterprise_sfo`, or `enterprise_mfo` to test the same workspace under another plan.

Open **Plugins**, enable **Developer mode**, and paste the printed manifest URL into **Install from manifest URL**. Approve the permission to read the selected input. In the test holding, open **Documents → Capital notices → Add notice** and choose a PDF from the sample directory printed by `./serve`.

Use SFO to confirm the original and upload the amendment. Switch to Free on the same local vault to check that the confirmed notices stay visible. Adding and confirming notices requires Family Office access and edit rights.

## Build and test the package

Run **uv run pytest** for parser, manifest and sidecar tests. Run **bash build.sh** to produce the self-contained **plugin.py**. The existing release workflow supports the **private-fund-capital-notices-v0.1.0** tag. The source manifest leaves artifact hashes for the first-party publish workflow.
