"""The current package formats the figures supplied by the app."""

import pytest

from report_pack import generate


def _snapshot():
    day = "2026-09-30T00:00:00.000Z"

    def subtotal(recorded, complete):
        dated = day if recorded is not None else None
        return {
            "recorded": recorded,
            "complete": complete,
            "first_valuation": dated,
            "last_valuation": dated,
        }

    row = {
        "currency": "SGD",
        "assets": subtotal("100000.0001", True),
        "liabilities": subtotal("0", False),
        "net_worth": None,
    }
    return {
        "generated_at": "2026-12-10T06:00:00.000Z",
        "portfolios": [
            {
                "id": "family",
                "name": "Family Trust",
                "currencies": [row],
                "has_unassigned_valuations": False,
            }
        ],
        "currencies": [row],
        "has_unassigned_valuations": False,
        "has_unresolved_ownership": False,
        "shared_interests": [],
        "unavailable_equivalents": ["USD"],
        "adjusted_group": {
            "name": "Family group",
            "currencies": [
                {
                    "currency": "SGD",
                    "assets": subtotal("50000.0001", True),
                    "liabilities": subtotal("0", False),
                    "net_worth": None,
                },
            ],
        },
    }


@pytest.mark.parametrize(
    ("lang", "unavailable", "fx_note", "adjusted"),
    [
        ("en", "Unavailable", "USD equivalent unavailable", "Adjusted group totals"),
        ("zh-Hans", "不可用", "无法显示USD等值金额", "集团调整后合计"),
    ],
)
def test_host_snapshot_formats_exact_subtotals_and_date(
    lang, unavailable, fx_note, adjusted
):
    report = generate(
        {"report_pack_snapshot": _snapshot()},
        lang,
        portfolio_ids=["family"],
        report_type="net_worth",
    )
    tables = [block for block in report["blocks"] if block[0] == "table"]
    assert tables[0][2][0][1] == "100000.0001"
    assert tables[0][2][0][2].startswith("0 ")
    assert tables[0][2][0][3] == unavailable
    assert tables[1][2][0][1] == "50000.0001"
    document = report["documents"]["text"]["content"]
    assert fx_note in document and adjusted in document
    assert "2026-09-30" in document


def test_meeting_fingerprint_changes_with_source_figures():
    snapshot = _snapshot()

    def generate_meeting():
        return generate(
            {"report_pack_snapshot": snapshot},
            portfolio_ids=["family"],
            report_type="family_meeting",
        )

    prepared = generate_meeting()
    assert "SGD" in prepared["discussion_prompts"][0]
    snapshot["generated_at"] = "2026-12-11T06:00:00.000Z"
    assert (
        prepared["financial_fingerprint"] == generate_meeting()["financial_fingerprint"]
    )
    snapshot["currencies"][0]["assets"]["recorded"] = "120000"
    assert (
        prepared["financial_fingerprint"] != generate_meeting()["financial_fingerprint"]
    )
