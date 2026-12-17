import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
from hellohq_plugin_sdk.protocol import PluginError
from jsonschema import Draft202012Validator

from bundle import build
from capital_notices import extract
from sample_notices import AMBIGUOUS, AMENDMENT, ORDINARY, WITHDRAWAL, notice_pdf


def parse(text: str) -> dict:
    return extract([{"page": 1, "text": text}])


def test_ordinary_and_amended():
    result = parse(ORDINARY)
    assert result["kind"] == "capital_call"
    assert result["needs_review"] == {}
    assert result["fields"]["net_due"] == {
        "value": "80000",
        "page": 1,
        "line": 10,
        "raw": "USD 80,000.00",
    }
    assert result["fields"]["currency"]["value"] == "USD"
    assert result["fields"]["due_on"]["value"] == "2027-03-15"

    amendment = parse(AMENDMENT)
    assert amendment["kind"] == "amendment"
    assert amendment["fields"]["call_reference"] == result["fields"]["call_reference"]
    assert amendment["fields"]["net_due"]["value"] == "75000"
    assert amendment["fields"]["revision_reason"]["value"] == "Corrected investment allocation"


def test_ambiguous_date_and_investor_require_review():
    result = parse(AMBIGUOUS)
    assert result["needs_review"]["due_on"] == "ambiguous_date"
    assert result["needs_review"]["investor"] == "conflicting_values"
    assert "due_on" not in result["fields"]
    assert "investor" not in result["fields"]


@pytest.mark.parametrize("code", ["ZZZ", "XXX", "XTS", "XAU"])
def test_unknown_and_non_cash_currency_is_not_offered(code):
    result = parse(ORDINARY.replace("Amount Due: USD", f"Amount Due: {code}"))
    assert "net_due" not in result["fields"]
    assert "currency" not in result["fields"]
    assert result["needs_review"]["currency"] == "unrecognized_currency"


def test_reversed_deadline_and_missing_administrator_need_review():
    notice = "\n".join(row for row in ORDINARY.splitlines() if not row.startswith("Administrator:"))
    result = parse(notice.replace("March 1, 2027", "March 16, 2027"))
    assert "due_on" not in result["fields"]
    assert result["needs_review"]["due_on"] == "conflicting_values"
    assert result["needs_review"]["administrator"] == "missing"


def test_inconsistent_gross_less_credit_withholds_breakdown_only():
    result = parse(ORDINARY.replace("80,000.00", "70,000.00"))
    assert result["fields"]["net_due"]["value"] == "70000"
    for field in ("gross", "offset"):
        assert field not in result["fields"]
        assert result["needs_review"][field] == "conflicting_values"
    with_fees = parse(ORDINARY.replace("80,000.00", "90,000.00") + "Fees: USD 10,000\n")
    assert with_fees["fields"]["gross"]["value"] == "85000"
    assert not with_fees["needs_review"]


def test_distinct_investor_references_keep_the_bundle_in_manual_review():
    other = ORDINARY.replace("Example Family Trust", "Other Family Trust").replace("INV-017", "INV-018")
    result = extract([{"page": 1, "text": ORDINARY}, {"page": 2, "text": other}])
    assert result["kind"] is None
    assert result["fields"] == {}
    assert result["needs_review"] == {"kind": "multiple_obligations"}


def test_gross_total_and_bare_dollar_do_not_give_payable_currency():
    notice = ORDINARY.replace("Amount Due: USD 80,000.00", "Amount Due: $80,000.00")
    result = parse(notice)
    assert result["fields"]["net_due"]["value"] == "80000"
    assert result["needs_review"]["currency"] == "missing"
    assert "currency" not in result["fields"]
    result = parse(notice.replace("Amount Due: $80,000.00", ""))
    assert "net_due" not in result["fields"]


@pytest.mark.parametrize(
    ("row", "field"),
    [
        ("Gross Call: EUR 85,000", "gross"),
        ("Fees: £15", "fees"),
        ("Distribution Offset: SGD 5,000", "offset"),
    ],
)
def test_breakdown_with_a_different_currency_needs_review(row, field):
    lines = [line for line in ORDINARY.splitlines() if not line.lower().startswith(("gross", "fee", "distribution"))]
    result = parse("\n".join([*lines, row]))
    assert result["fields"]["net_due"]["value"] == "80000"
    assert result["fields"]["currency"]["value"] == "USD"
    assert field not in result["fields"]
    assert result["needs_review"][field] == "conflicting_currency"


def test_conflicting_or_invalid_values_are_not_emitted():
    conflict = parse(ORDINARY + "Currency: EUR\nAmount Due: USD 79,000\n")
    assert conflict["needs_review"]["net_due"] == "conflicting_values"
    assert conflict["needs_review"]["currency"] == "conflicting_currency"
    invalid = parse(ORDINARY.replace("80,000.00", "80,00.00").replace("March 15, 2027", "2027-02-30"))
    assert "net_due" not in invalid["fields"]
    assert "due_on" not in invalid["fields"]


@pytest.mark.parametrize(
    "payable",
    [
        "USD €80,000.00",
        "USD €80,000.00\nCurrency: EUR",
        "SEK $80,000.00",
        "$80,000.00 SEK",
        "$80,000.00\nCurrency: EUR",
        "$80,000.00\nCurrency: SEK",
        "USD 80,000.00\nAmount Due: €80,000.00",
        "USD 80,000.00\nCurrency: EUR",
        "$80,000.00\nAmount Due: €80,000.00",
    ],
)
def test_conflicting_payable_currency_requires_review(payable: str):
    result = parse(ORDINARY.replace("USD 80,000.00", payable))
    for field in ("net_due", "currency"):
        assert field not in result["fields"]
        assert result["needs_review"][field] == "conflicting_currency"


@pytest.mark.parametrize(
    ("payable", "currency"),
    [
        ("USD $80,000.00", "USD"),
        ("$80,000.00\nCurrency: SGD", "SGD"),
        ("MXN $80,000.00", "MXN"),
        ("EUR €80,000.00", "EUR"),
        ("£80,000.00 GBP", "GBP"),
        ("SEK 80,000.00", "SEK"),
    ],
)
def test_compatible_symbol_or_explicit_currency_preserves_payable_amount(payable: str, currency: str):
    notice = ORDINARY.replace("USD", currency).replace(f"{currency} 80,000.00", payable)
    result = parse(notice)
    assert result["fields"]["net_due"]["value"] == "80000"
    assert result["fields"]["currency"]["value"] == currency
    assert result["fields"]["gross"]["value"] == "85000"
    assert result["fields"]["offset"]["value"] == "5000"
    assert result["needs_review"] == {}


@pytest.mark.parametrize(
    "heading",
    [
        "Amended Capital Call Withdrawal",
        "Withdrawn Capital Call Notice Amendment",
        "Amended Capital Call Notice\nCapital Call Withdrawal",
    ],
)
def test_conflicting_revision_headings_require_review(heading: str):
    result = parse(ORDINARY.replace("Capital Call Notice", heading))
    assert result["kind"] is None
    assert result["fields"] == {}
    assert result["needs_review"] == {"kind": "conflicting_values"}


def test_amendment_with_repeated_plain_heading_keeps_page_evidence():
    result = extract(
        [
            {"page": 1, "text": "Capital Call Notice"},
            {
                "page": 6,
                "text": AMENDMENT.replace("Amended Capital Call Notice", "Revised Capital Call Notice Amendment"),
            },
        ]
    )
    assert result["kind"] == "amendment"
    assert result["fields"]["net_due"]["value"] == "75000"
    assert result["fields"]["net_due"]["page"] == 6
    assert result["needs_review"] == {}


def test_withdrawal_does_not_require_payable_fields():
    result = parse(WITHDRAWAL)
    assert result["kind"] == "withdrawal"
    assert result["fields"]["call_reference"] == parse(ORDINARY)["fields"]["call_reference"]
    assert result["fields"]["revision_reason"]["value"] == "Call cancelled by the sample administrator."
    assert not {"due_on", "net_due", "currency"}.intersection(result["fields"])
    assert result["needs_review"] == {}


def test_withdrawal_still_requires_notice_identity():
    result = parse("Capital Call Withdrawal")
    assert result["kind"] == "withdrawal"
    assert result["needs_review"] == dict.fromkeys(
        ("administrator", "fund", "investor", "issued_on", "call_reference"), "missing"
    )


def test_refuses_wrong_notice_or_duplicate_pages():
    assert parse(ORDINARY.replace("Capital Call Notice", "Distribution Notice"))["fields"] == {}
    with pytest.raises(PluginError) as error:
        extract([{"page": 1, "text": ""}, {"page": 1, "text": ""}])
    assert error.value.code == "invalid_input"


def test_sidecar_runs_in_isolated_python(tmp_path: Path):
    sidecar = tmp_path / "plugin.py"
    code = build()
    assert code == build()
    sidecar.write_text(code, encoding="utf-8")
    request = {
        "id": 1,
        "function": "run",
        "args": {"context": {}, "input": {"function": "extract", "args": {"pages": [{"page": 1, "text": AMENDMENT}]}}},
    }
    reply = subprocess.run(
        [sys.executable, "-I", str(sidecar)],
        input=json.dumps(request) + '\n{"type":"shutdown"}\n',
        text=True,
        capture_output=True,
        check=True,
        timeout=10,
    )
    messages = [json.loads(line) for line in reply.stdout.splitlines()]
    assert messages[0]["type"] == "ready"
    assert messages[1]["id"] == 1
    assert messages[1]["result"]["fields"]["net_due"]["value"] == "75000"
    assert not reply.stderr


def test_manifest():
    example = Path(__file__).resolve().parents[1]
    registry = Path(os.environ.get("HELLOHQ_PLUGIN_REGISTRY_DIR", example.parents[2] / "plugin-registry"))
    schema = registry / "schema/manifest.schema.json"
    if not schema.is_file() and os.environ.get("HELLOHQ_REQUIRE_REGISTRY") != "1":
        pytest.skip("Set HELLOHQ_PLUGIN_REGISTRY_DIR to validate the registry schema.")
    manifest = json.loads((example / "manifest.json").read_text())
    Draft202012Validator(json.loads(schema.read_text())).validate(manifest)
    assert {entry["id"] for entry in manifest["permissions"]} == {"read:external_input"}


_FIXTURE_FILE = Path(__file__).with_name("contract") / "extraction-v1.fixtures.json"
_FIXTURES = json.loads(_FIXTURE_FILE.read_text())


@pytest.mark.parametrize("fixture", _FIXTURES, ids=[fixture["name"] for fixture in _FIXTURES])
def test_shared_extraction_fixture(fixture):
    assert extract(fixture["args"]["pages"]) == fixture["result"]


def test_extraction_matches_canonical_contract():
    protocol = os.environ.get("HELLOHQ_PLUGIN_PROTOCOL_DIR")
    if protocol is None and os.environ.get("HELLOHQ_REQUIRE_PROTOCOL") != "1":
        pytest.skip("Set HELLOHQ_PLUGIN_PROTOCOL_DIR for canonical schema validation.")
    assert protocol, "Set HELLOHQ_PLUGIN_PROTOCOL_DIR for canonical schema validation."
    canonical = Path(protocol) / "features/capital-notices"
    assert _FIXTURE_FILE.read_bytes() == (canonical / _FIXTURE_FILE.name).read_bytes()

    args_schema = json.loads((canonical / "extract-args.schema.json").read_text())
    result_schema = json.loads((canonical / "extraction.schema.json").read_text())
    Draft202012Validator.check_schema(args_schema)
    Draft202012Validator.check_schema(result_schema)
    args_validator = Draft202012Validator(args_schema)
    result_validator = Draft202012Validator(result_schema)
    for fixture in _FIXTURES:
        args_validator.validate(fixture["args"])
        result_validator.validate(extract(fixture["args"]["pages"]))


def test_text_limit_uses_the_same_units_as_the_host():
    with pytest.raises(PluginError) as error:
        extract([{"page": 1, "text": "😀" * 30_001}])
    assert error.value.code == "invalid_input"


@pytest.mark.skipif(shutil.which("pdftotext") is None, reason="Poppler is required to test the synthetic PDF.")
def test_searchable_pdf_layout(tmp_path: Path):
    path = tmp_path / "capital-call.pdf"
    path.write_bytes(notice_pdf(ORDINARY))
    extracted = subprocess.run(
        ["pdftotext", "-layout", str(path), "-"], capture_output=True, text=True, check=True, timeout=10
    ).stdout
    assert parse(extracted)["fields"]["net_due"]["value"] == "80000"
