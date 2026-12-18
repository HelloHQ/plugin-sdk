import fontkit from "@pdf-lib/fontkit";
import { PDFDocument, PageSizes, StandardFonts, rgb, type PDFFont, type PDFPage } from "pdf-lib";
import fontBytes from "../fonts/NotoSansSC-Regular.ttf";
import type { Lang, ReportBlock, TableBlock } from "./report";

const [pageWidth, pageHeight] = PageSizes.A4;
const margin = 40;
const bottom = 54;
const contentWidth = pageWidth - 2 * margin;
const ink = rgb(0.10, 0.15, 0.21);
const muted = rgb(0.28, 0.34, 0.41);
const accent = rgb(0.12, 0.31, 0.55);
const rule = rgb(0.79, 0.83, 0.87);
const tableFill = rgb(0.93, 0.95, 0.97);

// Widths for the report's summary and detail tables.
const columnShares: Record<number, number[]> = {
  5: [0.112, 0.17, 0.17, 0.181, 0.367],
  7: [0.176, 0.108, 0.142, 0.125, 0.142, 0.125, 0.182],
};

interface PdfCopy {
  unavailableCharacters: string;
  pageNumber(page: number, count: number): string;
}

const pdfCopy: Record<Lang, PdfCopy> = {
  en: {
    unavailableCharacters: "Some portfolio names contain characters unavailable in this PDF.",
    pageNumber: (page, count) => `Page ${page} of ${count}`,
  },
  "zh-Hans": {
    unavailableCharacters: "部分投资组合名称中的字符无法在此 PDF 中显示。",
    pageNumber: (page, count) => `第 ${page} 页，共 ${count} 页`,
  },
};

export async function createReportPdf(
  blocks: ReportBlock[],
  generatedAt: string,
  lang: Lang = "en",
  evidenceRevision?: string,
): Promise<Uint8Array> {
  const copy = pdfCopy[lang];
  const document = await PDFDocument.create({ updateMetadata: false });
  const title = blocks.find(block => block[0] === "h1");
  const reportTitle = title?.[0] === "h1" ? title[1] : "Report Pack";
  document.setTitle(reportTitle);
  document.setProducer("HelloHQ Report Pack");
  document.setLanguage(lang);
  if (evidenceRevision) document.setKeywords([`report_pack_evidence:${evidenceRevision}`]);
  document.setCreationDate(new Date(generatedAt));
  document.registerFontkit(fontkit);
  const body = await document.embedFont(fontBytes, { subset: true });
  const heading = lang === "en" ? await document.embedFont(StandardFonts.HelveticaBold) : body;
  const layout = new ReportLayout(document, body, heading, copy, reportTitle);
  for (const block of blocks) layout.draw(block);
  layout.finish();
  return document.save();
}

class ReportLayout {
  private page: PDFPage;
  private y = 0;
  private section = "";
  private readonly characters: Set<number>;
  private readonly headingCharacters: Set<number>;
  private replacedCharacters = false;

  constructor(
    private readonly document: PDFDocument,
    private readonly body: PDFFont,
    private readonly heading: PDFFont,
    private readonly copy: PdfCopy,
    private readonly title: string,
  ) {
    this.characters = new Set(body.getCharacterSet());
    this.headingCharacters = heading === body ? this.characters : new Set(heading.getCharacterSet());
    this.page = this.addPage();
  }

  draw(block: ReportBlock): void {
    switch (block[0]) {
      case "h1":
        this.paragraph(block[1], this.headingFont(block[1]), 26, 6);
        break;
      case "h2":
        this.section = block[1];
        if (block[2] === "appendix") this.page = this.addPage();
        this.reserve(68);
        this.y -= 12;
        this.paragraph(block[1], this.headingFont(block[1]), 14, 6);
        break;
      case "p":
        this.paragraph(block[1], this.body, 10, 8);
        break;
      case "ul":
        for (const item of block[1]) this.paragraph(item, this.body, 9.75, 5, true);
        break;
      case "table":
        this.table(block);
        break;
    }
  }

  finish(): void {
    if (this.replacedCharacters) {
      this.paragraph(this.copy.unavailableCharacters, this.body, 9, 0);
    }
    const pages = this.document.getPages();
    pages.forEach((page, index) => {
      const number = this.copy.pageNumber(index + 1, pages.length);
      page.drawLine({
        start: { x: margin, y: 42 },
        end: { x: pageWidth - margin, y: 42 },
        thickness: 0.5,
        color: rule,
      });
      page.drawText(this.title, { x: margin, y: 27, font: this.body, size: 8, color: muted });
      page.drawText(number, {
        x: pageWidth - margin - this.body.widthOfTextAtSize(number, 8),
        y: 27,
        font: this.body,
        size: 8,
        color: muted,
      });
    });
  }

  private addPage(): PDFPage {
    const page = this.document.addPage(PageSizes.A4);
    page.drawText("HELLOHQ", { x: margin, y: pageHeight - 34, font: this.heading, size: 9, color: accent });
    this.y = pageHeight - 57;
    return page;
  }

  private reserve(height: number): void {
    if (this.y - height < bottom) this.page = this.addPage();
  }

  private headingFont(text: string): PDFFont {
    for (const character of text) {
      if (!this.headingCharacters.has(character.codePointAt(0)!)) return this.body;
    }
    return this.heading;
  }

  private textForFont(text: string): string {
    return Array.from(text, (character) => {
      if (this.characters.has(character.codePointAt(0)!)) return character;
      this.replacedCharacters = true;
      return "?";
    }).join("");
  }

  private paragraph(text: string, font: PDFFont, size: number, after: number, bullet = false): void {
    const content = font === this.body ? this.textForFont(text) : text;
    const lineHeight = size * 1.35;
    const indent = bullet ? 11 : 0;
    const lines = wrap(content, font, size, contentWidth - indent);
    const height = lines.length * lineHeight;
    if (height <= pageHeight - 57 - bottom) this.reserve(height);
    for (const [index, line] of lines.entries()) {
      this.reserve(lineHeight);
      const style = { y: this.y - size, font, size, color: ink };
      if (bullet && index === 0) this.page.drawText("•", { x: margin, ...style });
      this.page.drawText(line, { x: margin + indent, ...style });
      this.y -= lineHeight;
    }
    this.y -= after;
  }

  private table([, columns, rows, aligns]: TableBlock): void {
    const shares = columnShares[columns.length] ?? columns.map(() => 1 / columns.length);
    const widths = shares.map((share) => share * contentWidth);
    const header = this.prepareRow(columns, widths, this.heading, 8.75);
    const body = rows.map((row) => this.prepareRow(row, widths, this.body, 9.25));

    this.reserve(header.height + (body[0]?.height ?? 0));
    this.drawRow(header, widths, aligns, true);
    for (const row of body) {
      if (this.y - row.height < bottom) {
        this.page = this.addPage();
        if (this.section) this.paragraph(this.section, this.body, 11, 8);
        this.drawRow(header, widths, aligns, true);
      }
      this.drawRow(row, widths, aligns);
    }
    this.y -= 8;
  }

  private prepareRow(values: string[], widths: number[], font: PDFFont, size: number): PdfRow {
    const cells = values.map((value, index) =>
      wrap(font === this.body ? this.textForFont(value) : value, font, size, widths[index] - 12));
    const lineHeight = size + 3;
    return {
      cells,
      font,
      size,
      lineHeight,
      height: Math.max(1, ...cells.map((cell) => cell.length)) * lineHeight + 12,
    };
  }

  private drawRow(row: PdfRow, widths: number[], aligns: ("l" | "r")[], header = false): void {
    const rowBottom = this.y - row.height;
    if (header) {
      this.page.drawRectangle({ x: margin, y: rowBottom, width: contentWidth, height: row.height, color: tableFill });
    }
    let x = margin;
    for (const [index, cell] of row.cells.entries()) {
      const width = widths[index];
      for (const [lineIndex, text] of cell.entries()) {
        const textX = aligns[index] === "r"
          ? x + width - 6 - row.font.widthOfTextAtSize(text, row.size)
          : x + 6;
        this.page.drawText(text, {
          x: textX,
          y: this.y - 6 - row.size - lineIndex * row.lineHeight,
          font: row.font,
          size: row.size,
          color: header ? accent : ink,
        });
      }
      x += width;
    }
    this.page.drawLine({
      start: { x: margin, y: rowBottom },
      end: { x: pageWidth - margin, y: rowBottom },
      thickness: 0.4,
      color: rule,
    });
    this.y = rowBottom;
  }
}

interface PdfRow {
  cells: string[][];
  font: PDFFont;
  size: number;
  lineHeight: number;
  height: number;
}

function wrap(text: string, font: PDFFont, size: number, width: number): string[] {
  const fits = (line: string) => font.widthOfTextAtSize(line, size) <= width;
  const lines: string[] = [];
  let line = "";
  for (const word of text.trim().split(/\s+/u)) {
    const next = line ? `${line} ${word}` : word;
    if (fits(next)) {
      line = next;
      continue;
    }
    if (fits(word)) {
      if (line) lines.push(line);
      line = word;
      continue;
    }
    if (line) line += " ";
    for (const character of word) {
      if (line && !fits(line + character)) {
        lines.push(line.trimEnd());
        line = "";
      }
      line += character;
    }
  }
  if (line) lines.push(line);
  return lines;
}
