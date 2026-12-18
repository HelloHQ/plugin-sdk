// SPDX-License-Identifier: Apache-2.0

import type { MeetingReport, ReportBlock } from "./report";

export interface MeetingDraft {
  report: MeetingReport;
  brief: string;
  discussion: string;
}

export interface RevisionRef {
  id: string;
  version: number;
  checked: boolean;
  created_at: string;
  portfolios: string[];
}

export interface StoredRevision extends RevisionRef {
  draft: MeetingDraft;
  pdf: string;
  export_state?: "pending" | "saved" | "cancelled";
}

export function draftForSelection(
  draft: MeetingDraft | null,
  selection: ReadonlySet<string>,
): MeetingDraft | null {
  const portfolios = draft?.report.model.portfolios;
  if (!Array.isArray(portfolios) || portfolios.length !== selection.size) return null;
  const previous = new Set(portfolios.map(({ id }) => id));
  return [...selection].every(id => previous.has(id)) ? draft : null;
}

export function prepareMeetingDraft(
  report: MeetingReport,
  previous: MeetingDraft | null,
): { draft: MeetingDraft; sameSelection: boolean } {
  const draft = {
    report,
    brief: report.opening_brief ?? "",
    discussion: report.discussion_prompts?.join("\n") ?? "",
  };
  if (!previous) return { draft, sameSelection: false };

  const selection = new Set(report.model.portfolios.map(({ id }) => id));
  const sameSelection = draftForSelection(previous, selection) !== null;
  // On a new selection, regenerate untouched suggestions from the new figures.
  if (sameSelection || previous.brief !== (previous.report.opening_brief ?? "")) {
    draft.brief = previous.brief;
  }
  if (sameSelection || previous.discussion !== (previous.report.discussion_prompts?.join("\n") ?? "")) {
    draft.discussion = previous.discussion;
  }
  return { draft, sameSelection };
}

export function revisionArgs(revision: RevisionRef | null) {
  return revision ? { id: revision.id, version: revision.version } : {};
}

export function meetingBlocks(draft: MeetingDraft): ReportBlock[] {
  const { report, brief, discussion } = draft;
  const chinese = report.lang === "zh-Hans";
  const points = discussion.split("\n").map(point => point.trim()).filter(Boolean);
  const summary = report.blocks.findIndex(block => block[0] === "h2");
  const insertion = summary === -1 ? report.blocks.length : summary;
  const notes: ReportBlock[] = [];
  if (brief.trim()) notes.push(["h2", chinese ? "会议简报" : "Opening brief"], ["p", brief.trim()]);
  if (points.length) notes.push(["h2", chinese ? "讨论要点" : "Discussion points"], ["ul", points]);
  return [...report.blocks.slice(0, insertion), ...notes, ...report.blocks.slice(insertion)];
}

/** We only have one financial snapshot. Flag comparative language for review. */
export function hasComparativeClaim(draft: MeetingDraft): boolean {
  const unsupported = /\b(?:increas\w*|decreas\w*|rose|risen|fell|fallen|grew|growth|dropped|higher|lower|up by|down by|outperformed|underperformed)\b|增加|减少|增长|下降|上升|下跌|高于|低于|升至|降至|同比|环比/iu;
  return unsupported.test(draft.brief) || unsupported.test(draft.discussion);
}

export function encodePdf(pdf: Uint8Array): string {
  const chunks: string[] = [];
  for (let i = 0; i < pdf.length; i += 0x8000) {
    chunks.push(String.fromCharCode(...pdf.subarray(i, i + 0x8000)));
  }
  return btoa(chunks.join(""));
}
