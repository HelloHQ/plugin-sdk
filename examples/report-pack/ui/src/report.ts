// SPDX-License-Identifier: Apache-2.0

export type Lang = "en" | "zh-Hans";
export type ReportType = "net_worth" | "family_meeting";
export type TextFormat = "markdown" | "html" | "text";
export type TableBlock = [
  "table",
  string[],
  string[][],
  ("l" | "r")[],
  ("currency_totals" | "portfolios")?,
];
export type ReportBlock =
  | ["h1" | "h2" | "p", string, ("notice" | "disclaimer" | "coverage" | "scope" | "appendix")?]
  | ["ul", string[], ("notes" | "coverage")?]
  | TableBlock;

interface ReportContent {
  revision_source?: string;
  discussion_prompts?: string[];
  opening_brief?: string;
  financial_fingerprint?: string;
  evidence_revision?: string;
  lang: Lang;
  include_portfolio_appendix: boolean;
  generated_at: string;
  display_time: string;
  data_status: "complete" | "partial" | "withheld" | "no_totals" | "no_portfolios";
  model: { portfolios: { id: string }[]; summary: { portfolio_count: number } };
  blocks: ReportBlock[];
}

type Documents = Record<TextFormat, { filename: string; content: string }>;

export interface StandardReport extends ReportContent {
  report_type: "net_worth";
  documents: Documents;
}

export interface MeetingReport extends ReportContent {
  report_type: "family_meeting";
  documents?: Documents;
}

export type Report = StandardReport | MeetingReport;
