"""Synthetic notices. Field order follows the public ILPA sample letter."""

from datetime import date, timedelta
from pathlib import Path

ORDINARY = """Capital Call Notice
Administrator: Cedar Examples Administration
RE: Cedar Examples Growth Fund II, L.P.
Investing Entity: Example Family Trust
Investor Reference: INV-017
Call Reference: CALL-2027-03
Date of Notice: March 1, 2027

Date Notice is Due: March 15, 2027
Amount Due: USD 80,000.00
Gross Call: USD 85,000.00
Credit Applied: USD 5,000.00
"""

AMENDMENT = (
    ORDINARY.replace("Capital Call Notice", "Amended Capital Call Notice")
    .replace("March 1, 2027", "March 3, 2027")
    .replace("80,000.00", "75,000.00")
    .replace("85,000.00", "80,000.00")
    + "Reason for Amendment: Corrected investment allocation\n"
)

WITHDRAWAL = (
    ORDINARY.split("Date Notice is Due:", 1)[0].replace("Capital Call Notice", "Capital Call Withdrawal")
    + "Reason for Withdrawal: Call cancelled by the sample administrator.\n"
)

AMBIGUOUS = ORDINARY.replace("March 15, 2027", "03/04/2027") + "Investing Entity: Example Holding Company\n"


def notice_pdf(text: str, *following_pages: str) -> bytes:
    """Build a searchable PDF from the supplied pages."""
    pages = (text, *following_pages)
    page_references = " ".join(f"{4 + 2 * index} 0 R" for index in range(len(pages)))
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Kids [{page_references}] /Count {len(pages)} >>".encode(),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    for page in pages:
        operators = [b"BT /F1 12 Tf 54 735 Td 19 TL"]
        for line in page.splitlines():
            escaped = line.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
            operators.append(f"({escaped}) Tj T*".encode("ascii"))
        content = b"\n".join([*operators, b"ET\n"])
        content_reference = len(objects) + 2
        objects.extend(
            [
                b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources "
                + f"<< /Font << /F1 3 0 R >> >> /Contents {content_reference} 0 R >>".encode(),
                f"<< /Length {len(content)} >>\nstream\n".encode() + content + b"endstream",
            ]
        )
    output = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for index, obj in enumerate(objects, 1):
        offsets.append(len(output))
        output.extend(f"{index} 0 obj\n".encode() + obj + b"\nendobj\n")
    xref_at = len(output)
    output.extend(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode())
    for offset in offsets[1:]:
        output.extend(f"{offset:010d} 00000 n \n".encode())
    output.extend(f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref_at}\n%%EOF\n".encode())
    return bytes(output)


def write_sample_notices(directory: Path) -> None:
    """Prepare fictional uploads with upcoming deadlines for manual QA."""
    directory.mkdir()
    today = date.today()
    original_issued = (today - timedelta(days=3)).isoformat()
    original_due = (today + timedelta(days=14)).isoformat()
    original = ORDINARY.replace("March 1, 2027", original_issued).replace("March 15, 2027", original_due)
    amendment = AMENDMENT.replace("March 3, 2027", (today - timedelta(days=1)).isoformat()).replace(
        "March 15, 2027", (today + timedelta(days=21)).isoformat()
    )
    cover_pages = [f"Amendment appendix {index}" for index in range(1, 6)]
    second_call = (
        original.replace("CALL-2027-03", "CALL-2027-04")
        .replace("80,000.00", "10,000.00")
        .replace("85,000.00", "15,000.00")
    )
    withdrawal = WITHDRAWAL.replace("March 1, 2027", today.isoformat())
    samples = {
        "original.pdf": notice_pdf(original),
        "amendment.pdf": notice_pdf(*cover_pages, amendment),
        "second-call.pdf": notice_pdf(second_call),
        "withdrawal.pdf": notice_pdf(withdrawal),
        "ambiguous.pdf": notice_pdf(AMBIGUOUS),
        "no-searchable-text.pdf": notice_pdf(""),
    }
    for filename, pdf in samples.items():
        (directory / filename).write_bytes(pdf)
