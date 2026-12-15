# SPDX-License-Identifier: Apache-2.0
"""Read a single English capital-call notice from host-extracted PDF text."""

from __future__ import annotations

import re
from datetime import date, datetime
from decimal import Decimal, localcontext
from typing import Any

from hellohq_plugin_sdk.protocol import ERR_INVALID_INPUT, PluginError, UnsupportedFunction
from hellohq_plugin_sdk.sidecar import serve

EXTRACTION_SCHEMA = "hellohq.capital-notice.extraction@1"
MAX_PAGES = 40
MAX_TEXT = 60_000
MAX_FIELD = 240

_HEADING = re.compile(
    r"^(?:(amended|revised|withdrawn)\s+)?capital\s+call(?:\s+notice)?"
    r"(?:\s+(amendment|withdrawal))?$",
    re.IGNORECASE,
)
_REVISION_KINDS = {
    "amended": "amendment",
    "revised": "amendment",
    "amendment": "amendment",
    "withdrawn": "withdrawal",
    "withdrawal": "withdrawal",
}
_LABELS = {
    "administrator": ("administrator", "fund administrator"),
    "fund": ("fund", "fund name", "fund legal name", "re"),
    "investor": ("investor", "investor legal name", "investing entity", "lp name", "limited partner"),
    "investor_reference": ("investor reference", "investor id", "lp reference", "lp id"),
    "call_reference": ("call reference", "capital call reference", "call number", "notice reference"),
    "installment": ("installment", "instalment"),
    "issued_on": ("date of notice", "issue date", "notice date"),
    "due_on": ("due date", "date due", "date notice is due", "payment due"),
    "net_due": ("net cash due", "net amount due", "amount due", "net capital call", "net contribution"),
    "currency": ("currency", "payment currency", "call currency"),
    "gross": ("gross call", "gross capital call"),
    "fees": ("fees", "management fees"),
    "offset": ("offset", "credit applied", "distribution offset"),
    "revision_reason": ("reason for amendment", "reason for withdrawal", "revision reason"),
}
_BY_LABEL = {label: key for key, labels in _LABELS.items() for label in labels}
_ROW = re.compile(r"^([A-Za-z ]{2,40}?)(?:\s*:\s*|[ \t]{2,})(\S.*)$")
# The cash codes accepted by HelloHQ's proposal validator. The bundle has no
# runtime dependencies. Precious metals and ISO test/no-currency codes cannot
# specify how to fund a call.
_CASH_CURRENCIES = frozenset(
    """
    AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND BOB BRL
    BSD BTN BWP BYN BZD CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF DKK DOP DZD EGP
    ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD GNF GTQ GYD HKD HNL HTG HUF IDR ILS INR
    IQD IRR ISK JMD JOD JPY KES KGS KHR KMF KPW KRW KWD KYD KZT LAK LBP LKR LRD LSL
    LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MYR MZN NAD NGN NIO NOK NPR
    NZD OMR PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD
    SHP SLE SOS SRD SSP STN SVC SYP SZL THB TJS TMT TND TOP TRY TTD TWD TZS UAH UGX
    USD UYU UZS VED VES VND VUV WST XAF XCD XOF XPF YER ZAR ZMW ZWG
    """.split()
)
_NUMBER = re.compile(
    r"(?:(?P<before>[A-Z]{3})\s*)?(?P<symbol>[$€£])?\s*"
    r"(?P<number>(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]{1,8})?)"
    r"(?:\s*(?P<after>[A-Z]{3}))?"
)
# English narrow currency symbols supported by the amount grammar.
_SYMBOL_CURRENCIES = {
    "$": {
        "ARS",
        "AUD",
        "BBD",
        "BMD",
        "BND",
        "BSD",
        "BZD",
        "CAD",
        "CLP",
        "COP",
        "CUC",
        "CUP",
        "DOP",
        "FJD",
        "GYD",
        "HKD",
        "JMD",
        "KYD",
        "LRD",
        "MXN",
        "NAD",
        "NZD",
        "SBD",
        "SGD",
        "SRD",
        "TTD",
        "TWD",
        "USD",
        "UYU",
        "XCD",
    },
    "€": {"EUR"},
    "£": {"FKP", "GBP", "GIP", "SHP", "SSP", "SYP"},
}
_NUMERIC_DATE = re.compile(r"([0-9]{1,2})[/-]([0-9]{1,2})[/-]([0-9]{4})")
_ISO_DATE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
_BREAKDOWN_FIELDS = ("gross", "fees", "offset")


def _date(raw: str) -> tuple[str, str | None]:
    if _ISO_DATE.fullmatch(raw):
        return date.fromisoformat(raw).isoformat(), None
    numeric = _NUMERIC_DATE.fullmatch(raw)
    if numeric:
        first, second, year = map(int, numeric.groups())
        if first <= 12 and second <= 12 and first != second:
            raise ValueError("ambiguous_date")
        month, day = (second, first) if first > 12 else (first, second)
        return date(year, month, day).isoformat(), None
    for layout in ("%B %d, %Y", "%b %d, %Y", "%d %B %Y", "%d %b %Y"):
        try:
            return datetime.strptime(raw, layout).date().isoformat(), None
        except ValueError:
            continue
    # Keep cutoff times and time zones for the reviewer to resolve explicitly.
    raise ValueError("unrecognized_date")


def _consistent_symbol(symbol: str | None, currency: str) -> bool:
    return symbol is None or currency in _SYMBOL_CURRENCIES[symbol]


def _money(raw: str) -> tuple[str, str | None]:
    match = _NUMBER.fullmatch(raw.upper())
    if match is None:
        raise ValueError("unrecognized_amount")
    before, after = match.group("before", "after")
    if before and after and before != after:
        raise ValueError("conflicting_currency")
    currency = before or after
    if currency is not None and currency not in _CASH_CURRENCIES:
        raise ValueError("unrecognized_currency")
    if currency and not _consistent_symbol(match["symbol"], currency):
        raise ValueError("conflicting_currency")
    digits = match["number"].replace(",", "")
    if len(digits.split(".", 1)[0]) > 24:
        raise ValueError("unrecognized_amount")
    exact = format(Decimal(digits), "f")
    if "." in exact:
        exact = exact.rstrip("0").rstrip(".")
    return exact, currency


def _value(field: str, raw: str) -> tuple[str, str | None]:
    if field in ("issued_on", "due_on"):
        return _date(raw)
    if field == "net_due" or field in _BREAKDOWN_FIELDS:
        return _money(raw)
    if field == "currency":
        raw = raw.upper()
        if raw not in _CASH_CURRENCIES:
            raise ValueError("unrecognized_currency")
    return raw, None


def _in_currency(raw: str, currency: str) -> bool:
    match = _NUMBER.fullmatch(raw.upper())
    if match is None:
        return False
    explicit = match["before"] or match["after"]
    return (explicit is None or explicit == currency) and _consistent_symbol(match["symbol"], currency)


def _page_rows(values: Any) -> list[tuple[int, str]]:
    if not isinstance(values, list) or not 1 <= len(values) <= MAX_PAGES:
        raise PluginError("Expected between 1 and 40 notice pages.", ERR_INVALID_INPUT)
    pages: list[tuple[int, str]] = []
    length = 0
    used: set[int] = set()
    for page in values:
        if not isinstance(page, dict) or page.keys() != {"page", "text"}:
            raise PluginError("Invalid notice page.", ERR_INVALID_INPUT)
        number, body = page.get("page"), page.get("text")
        if type(number) is not int or not 1 <= number <= MAX_PAGES or number in used or not isinstance(body, str):
            raise PluginError("Invalid notice page.", ERR_INVALID_INPUT)
        length += len(body.encode("utf-16-le", errors="surrogatepass")) // 2
        if length > MAX_TEXT:
            raise PluginError("Notice text is too long.", ERR_INVALID_INPUT)
        used.add(number)
        pages.append((number, body))
    return sorted(pages)


def extract(pages: Any) -> dict[str, Any]:
    source = _page_rows(pages)
    kinds: set[str] = set()
    found: dict[str, list[dict[str, Any]]] = {}
    review: dict[str, str] = {}
    for page, body in source:
        for line, row in enumerate(re.split(r"\r\n?|\n", body), start=1):
            row = row.strip()
            heading = _HEADING.fullmatch(row)
            if heading:
                qualifiers = [word.lower() for word in heading.groups() if word]
                if qualifiers:
                    kinds.update(_REVISION_KINDS[word] for word in qualifiers)
                else:
                    kinds.add("capital_call")
                continue
            match = _ROW.fullmatch(row)
            if match is None:
                continue
            field = _BY_LABEL.get(match[1].strip().lower())
            if field is None:
                continue
            raw = match[2].strip()
            if len(raw.encode("utf-16-le", errors="surrogatepass")) // 2 > MAX_FIELD or any(
                ord(char) < 32 or ord(char) == 127 for char in raw
            ):
                review[field] = "unrecognized_value"
                continue
            try:
                value, currency = _value(field, raw)
            except ValueError as error:
                code = str(error)
                if field == "net_due" and code in ("conflicting_currency", "unrecognized_currency"):
                    review["currency"] = code
                review[field] = (
                    code
                    if code
                    in {
                        "ambiguous_date",
                        "unrecognized_date",
                        "unrecognized_amount",
                        "conflicting_currency",
                        "unrecognized_currency",
                    }
                    else "unrecognized_date"
                )
                continue
            evidence = {"page": page, "line": line, "raw": raw}
            found.setdefault(field, []).append({"value": value, **evidence})
            # A fee or gross call can be in a different currency. Only the
            # payable row can establish the currency of the obligation.
            if field == "net_due" and currency is not None:
                found.setdefault("currency", []).append({"value": currency, **evidence})

    result: dict[str, Any] = {"schema": EXTRACTION_SCHEMA, "kind": None, "fields": {}, "needs_review": {}}
    # Some amendments repeat the plain "Capital Call Notice" heading.
    if len(kinds) > 1:
        kinds.discard("capital_call")
    if len(kinds) != 1:
        return {**result, "needs_review": {"kind": "unrecognized_notice" if not kinds else "conflicting_values"}}
    # A bundle can repeat the call reference and the payable amount for
    # different investors. Do not combine terms across distinct references.
    if any(
        len({entry["value"] for entry in found.get(field, ())}) > 1
        for field in ("call_reference", "installment", "investor_reference")
    ):
        return {**result, "needs_review": {"kind": "multiple_obligations"}}
    kind = kinds.pop()
    result["kind"] = kind

    fields = {}
    for field, candidates in found.items():
        if len({candidate["value"] for candidate in candidates}) > 1:
            review[field] = "conflicting_values"
        elif field not in review:
            fields[field] = candidates[0]
    # Check every payable row, including repeats with the same decimal amount.
    payable_symbols = {
        amount["symbol"]
        for candidate in found.get("net_due", ())
        if (amount := _NUMBER.fullmatch(candidate["raw"].upper())) and amount["symbol"] is not None
    }
    currency_codes = {candidate["value"] for candidate in found.get("currency", ())}
    if (
        len(currency_codes) > 1
        or len(payable_symbols) > 1
        or any(not _consistent_symbol(symbol, code) for symbol in payable_symbols for code in currency_codes)
    ):
        for field in ("net_due", "currency"):
            fields.pop(field, None)
            review.setdefault(field, "conflicting_currency")
        review["currency"] = "conflicting_currency"
    # v1 has a single currency for all amounts displayed by the review form.
    payable = fields.get("currency")
    for field in _BREAKDOWN_FIELDS:
        if field not in fields:
            continue
        if payable is None:
            fields.pop(field)
            review[field] = "unrecognized_currency"
        elif any(not _in_currency(candidate["raw"], payable["value"]) for candidate in found[field]):
            fields.pop(field)
            review[field] = "conflicting_currency"
    if "issued_on" in fields and "due_on" in fields and fields["due_on"]["value"] < fields["issued_on"]["value"]:
        fields.pop("due_on")
        review["due_on"] = "conflicting_values"
    # In the simple gross-less-credit layout, surface a discrepancy for
    # review. The stated net remains the administrator's payable amount.
    if {"gross", "offset", "net_due", "currency"} <= fields.keys() and "fees" not in found and "fees" not in review:
        with localcontext() as context:
            context.prec = 40  # 24 integral and up to 8 fractional digits.
            stated_net = Decimal(fields["net_due"]["value"])
            if Decimal(fields["gross"]["value"]) - Decimal(fields["offset"]["value"]) != stated_net:
                for field in ("gross", "offset"):
                    fields.pop(field)
                    review[field] = "conflicting_values"
    required = ("administrator", "fund", "investor", "issued_on")
    if kind != "withdrawal":
        required += ("due_on", "net_due", "currency")
    for field in required:
        if field not in fields:
            review.setdefault(field, "missing")
    if not ("call_reference" in fields or "investor_reference" in fields):
        review.setdefault("call_reference", "missing")
    return {**result, "fields": fields, "needs_review": review}


def dispatch(function: str, args: Any) -> dict[str, Any]:
    if function != "run":
        raise UnsupportedFunction(function)
    inner = args.get("input") if isinstance(args, dict) else None
    fn = inner.get("function", "main") if isinstance(inner, dict) else "main"
    if fn == "main":
        return {
            "type": "empty-state",
            "title": "Private Fund Capital Notices",
            "description": "Open a fund holding and choose Capital notices in its Documents tab.",
        }
    if fn != "extract":
        raise UnsupportedFunction("unknown")
    payload = inner.get("args")
    if not isinstance(payload, dict) or payload.keys() != {"pages"}:
        raise PluginError("Expected selected notice pages.", ERR_INVALID_INPUT)
    return extract(payload["pages"])


if __name__ == "__main__":
    serve(dispatch)
