"""The UI bundle ``build.sh`` produces (``ui.zip``) is what the host can load.

Skipped when ``ui.zip`` has not been built (``./build.sh`` needs Node and npm).
CI builds it first and sets ``REPORT_PACK_REQUIRE_BUILD=1`` so a missing
bundle fails instead of skipping.

What the host requires (docs/plugin/07; hellohq ``PluginBundleService``): an
``index.html`` entrypoint (or ``hq-bundle.json`` naming one), at most 20 MB
unzipped, no path traversal, and nothing the injected CSP blocks —
``default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline';
img-src 'self' data:; font-src 'self'; connect-src 'none'``.
"""

from __future__ import annotations

import json
import os
import re
import struct
import subprocess
import zipfile
from html.parser import HTMLParser

import fixtures as fx
import pytest
from conftest import EXAMPLE_DIR

import report_pack as plugin

ZIP = EXAMPLE_DIR / "ui.zip"

if not ZIP.exists():
    if os.environ.get("REPORT_PACK_REQUIRE_BUILD"):
        raise AssertionError("ui.zip is missing: run ./build.sh first")
    pytest.skip("ui.zip not built (run ./build.sh)", allow_module_level=True)


def _read(name: str) -> str:
    with zipfile.ZipFile(ZIP) as z:
        return z.read(name).decode("utf-8")


def test_bundle_has_exactly_the_expected_files() -> None:
    with zipfile.ZipFile(ZIP) as z:
        infos = z.infolist()
    names = sorted(i.filename for i in infos)
    assert names == [
        "PDFJS-LICENSE.txt",
        "THIRD_PARTY_NOTICES.txt",
        "hq-bundle.json",
        "index.html",
        "pdf-renderer.js",
        "pdf-worker.js",
        "pdf.js",
        "pdf_preview.js",
        "styles.css",
        "ui.js",
    ]
    for info in infos:
        assert not info.filename.startswith("/") and ".." not in info.filename
        assert info.date_time == (1980, 1, 1, 0, 0, 0)  # reproducible build
    assert sum(i.file_size for i in infos) < 20 * 1024 * 1024


def test_bundle_metadata_names_the_entrypoint() -> None:
    meta = json.loads(_read("hq-bundle.json"))
    assert meta["entrypoint"] == "index.html"


class _Page(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.scripts: list[dict[str, str | None]] = []
        self.links: list[dict[str, str | None]] = []
        self.inline_script = False
        self._in_script = False
        self.handlers: list[str] = []

    def handle_starttag(self, tag, attrs):
        d = dict(attrs)
        self.handlers += [k for k in d if k.startswith("on")]
        if tag == "script":
            self.scripts.append(d)
            self._in_script = True
        if tag == "link":
            self.links.append(d)

    def handle_endtag(self, tag):
        if tag == "script":
            self._in_script = False

    def handle_data(self, data):
        if self._in_script and data.strip():
            self.inline_script = True


def test_index_html_is_csp_safe_and_loads_only_bundled_files() -> None:
    page = _Page()
    page.feed(_read("index.html"))
    assert not page.inline_script, "inline <script> is blocked by script-src 'self'"
    assert not page.handlers, "inline event handlers are blocked by the CSP"
    assert [s.get("src") for s in page.scripts] == ["./ui.js"]
    assert [lk.get("href") for lk in page.links] == ["./styles.css"]


@pytest.mark.parametrize(
    "name", ["index.html", "styles.css", "ui.js", "pdf.js", "pdf_preview.js"]
)
def test_no_remote_resources_and_nothing_the_csp_blocks(name: str) -> None:
    text = _read(name)
    if name == "pdf.js":
        # A fixed PDF producer string in pdf-lib, never used as a resource URL.
        text = text.replace('"pdf-lib (https://github.com/Hopding/pdf-lib)"', "")
    assert not re.search(r"(?i)\b(?:https?:)?//[a-z0-9.-]+\.[a-z]{2,}", text), name
    assert "@import" not in text
    for blocked in ("eval(", "new Function", "fetch(", "XMLHttpRequest", "WebSocket"):
        assert blocked not in text, (name, blocked)


def test_ui_script_uses_the_host_write_contract() -> None:
    js = _read("ui.js")
    assert "write_external" in js and "suggested_filename" in js
    assert "content_base64" in js


@pytest.mark.parametrize("name", ["ui.js", "pdf.js", "pdf_preview.js"])
def test_bundle_scripts_keep_report_data_out_of_markup_and_storage(name: str) -> None:
    js = _read(name)
    assert "innerHTML" not in js and "insertAdjacentHTML" not in js
    assert "localStorage" not in js and "sessionStorage" not in js


def test_pdf_font_glyph_offsets_survive_short_loca_subsetting() -> None:
    # Fontkit rounds glyph offsets down to even bytes for small font subsets.
    # Keep the source offsets aligned so that every subset glyph still renders.
    font = (EXAMPLE_DIR / "ui/fonts/NotoSansSC-Regular.ttf").read_bytes()
    table_count = struct.unpack_from(">H", font, 4)[0]
    tables = {
        tag: (offset, length)
        for tag, _, offset, length in struct.iter_unpack(
            ">4sIII", font[12 : 12 + table_count * 16]
        )
    }
    head, _ = tables[b"head"]
    start, length = tables[b"loca"]
    if struct.unpack_from(">h", font, head + 50)[0] == 1:
        assert all(
            offset % 2 == 0
            for (offset,) in struct.iter_unpack(">I", font[start : start + length])
        )


@pytest.mark.parametrize("lang", ["en", "zh-Hans"])
def test_bundled_pdf_renders_a_multipage_a4_report(lang: str) -> None:
    portfolios = {f"p{i}": {fx.SGD: (1200000, 300000)} for i in range(48)}
    context = fx.ctx(
        fx.names(
            *((pid, f"Café portfolio {i} (家庭)") for i, pid in enumerate(portfolios))
        ),
        fx.totals(**portfolios),
    )
    report = plugin.generate(
        context,
        lang,
        now=fx.NOW,
        portfolio_ids=list(portfolios),
        utc_offset_minutes=420,
    )
    # Confirmed reporting group names appear in headings in both report types.
    adjusted = "Adjusted group totals" if lang == "en" else "集团调整后合计"
    report["blocks"].insert(1, ["h2", f"{adjusted} · Family 家族集团"])
    subprocess.run(
        [
            "node",
            "--input-type=module",
            "-e",
            r"""
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { PDFDocument, PDFName, PageSizes } from "pdf-lib";
import { createReportPdf } from "./dist/pdf.js";
import "./dist/pdf-worker.js";
import { getDocument } from "./dist/pdf-renderer.js";
const { blocks, generated_at, lang } = JSON.parse(readFileSync(0, "utf-8"));
const bytes = await createReportPdf(blocks, generated_at, lang);
assert.ok(new TextDecoder().decode(bytes.subarray(0, 8)).startsWith("%PDF-"));
const pdf = await PDFDocument.load(bytes);
assert.equal(pdf.getTitle(), lang === "en" ? "Family Meeting Report" : "家庭会议报告");
assert.equal(pdf.catalog.get(PDFName.of("Lang")).decodeText(), lang);
assert.ok(pdf.getPageCount() > 1);
for (const page of pdf.getPages()) {
  assert.deepEqual([page.getWidth(), page.getHeight()], PageSizes.A4);
}
const load = getDocument({ data: bytes.slice(), useWasm: false });
try {
  const preview = await load.promise;
  assert.equal(preview.numPages, pdf.getPageCount());
  const text = await (await preview.getPage(1)).getTextContent();
  const words = text.items.map(item => item.str ?? "").join(" ");
  const packed = (text) => text.replace(/\s+/g, "");
  assert.ok(packed(words).includes(packed(pdf.getTitle())));
  assert.ok(packed(words).includes(packed(blocks[1][1])));
} finally {
  await load.destroy();
}
""",
        ],
        cwd=EXAMPLE_DIR / "ui",
        input=json.dumps(report),
        encoding="utf-8",
        check=True,
        timeout=30,
    )


def test_meeting_draft_keeps_edits_without_reusing_a_changed_selection() -> None:
    subprocess.run(
        [
            "node",
            "--experimental-strip-types",
            "--input-type=module",
            "-e",
            r"""
import assert from "node:assert/strict";
import { draftForSelection, prepareMeetingDraft } from "./src/meeting.ts";

const draft = {
  report: {
    model: { portfolios: [{ id: "trust" }, { id: "family" }] },
    opening_brief: "Review the figures for the trust and family portfolios.",
    discussion_prompts: ["Request the trust statement."],
  },
  brief: "Bring the previous meeting notes.",
  discussion: "Review the existing valuations.",
};
assert.equal(draftForSelection(draft, new Set(["trust", "family"])), draft);
assert.equal(draftForSelection(draft, new Set(["family", "trust"])), draft);
assert.equal(draftForSelection(draft, new Set(["trust", "holdings"])), null);
assert.equal(draftForSelection(draft, new Set(["trust"])), null);
assert.equal(draftForSelection(draft, new Set(["trust", "family", "holdings"])), null);
assert.equal(draftForSelection(null, new Set(["trust"])), null);

const refreshed = prepareMeetingDraft(draft.report, draft);
assert.equal(refreshed.sameSelection, true);
assert.deepEqual(refreshed.draft, draft);

const report = {
  model: { portfolios: [{ id: "trust" }, { id: "holdings" }] },
  opening_brief: "Review the new selection.",
  discussion_prompts: ["Request the holdings statement."],
};
const changed = prepareMeetingDraft(report, draft);
assert.equal(changed.sameSelection, false);
assert.deepEqual(changed.draft, { ...draft, report });

const untouchedBrief = { ...draft, brief: draft.report.opening_brief, discussion: "" };
assert.deepEqual(prepareMeetingDraft(report, untouchedBrief).draft, {
  report,
  brief: report.opening_brief,
  discussion: "",
});
assert.deepEqual(prepareMeetingDraft(report, null).draft, {
  report,
  brief: report.opening_brief,
  discussion: report.discussion_prompts.join("\n"),
});
""",
        ],
        cwd=EXAMPLE_DIR / "ui",
        check=True,
        timeout=30,
    )
