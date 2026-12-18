// SPDX-License-Identifier: Apache-2.0

import { HQHost, HQHostError, HQPermissionError, type PortfolioName } from "@hellohq/plugin-sdk";
import type { Lang, Report, ReportType, StandardReport, TextFormat } from "./report";
import {
  draftForSelection, encodePdf, hasComparativeClaim, meetingBlocks, prepareMeetingDraft, revisionArgs,
  type MeetingDraft, type RevisionRef, type StoredRevision,
} from "./meeting";

type Format = TextFormat | "pdf";

const english = {
  title: "Report Pack",
  reportType: "Report type",
  netWorth: "Standard Financial Report",
  familyMeeting: "Meeting-ready Pack",
  portfolioAppendix: "Include portfolio appendix",
  previewOnly: "Preview only. You don’t have permission to save this report.",
  language: "Language",
  portfolios: "Portfolios",
  selected: "{count} selected",
  selectAll: "Select all",
  clearSelection: "Clear selection",
  refresh: "Refresh",
  generate: "Generate report",
  unnamed: "Unnamed portfolio",
  loadingPortfolios: "Loading portfolios…",
  emptyWorkspace: "No portfolios are available in this workspace.",
  loadError: "Could not load portfolios. Refresh to try again.",
  hostUpdate: "Update HelloHQ to use this version of Report Pack.",
  readDenied: "Allow access to portfolio names and totals in the plugin’s permissions, then refresh.",
  preview: "PDF preview",
  pdfPage: "Page {page} of {count}",
  pdfPageError: "This PDF page could not be displayed.",
  choosePortfolios: "Choose portfolios to prepare a report.",
  readyToGenerate: "Generate the report to preview the selected portfolios.",
  loadingReport: "Preparing report…",
  unavailableReport: "The report is missing its preview or read time.",
  reportError: "The report could not be prepared: {message}",
  denied: "Permission denied: {message}",
  savePdf: "Save PDF",
  moreFormats: "More formats",
  saveMarkdown: "Save as Markdown",
  saveHtml: "Save as HTML",
  saveText: "Save as text",
  saved: "Saved {name}.",
  cancelled: "Save cancelled. Nothing was written.",
  saveDenied: "Saving files is not permitted for this plugin.",
  savedRevisions: "Saved revisions",
  openRevision: "Open revision",
  openingBrief: "Opening brief",
  discussionPoints: "Discussion points (one per line)",
  updateDraft: "Save draft and preview",
  checkDraft: "Confirm this preview",
  saveSeparate: "Save as separate draft",
  repairExport: "Confirm file was saved",
  fileMissing: "File was not saved",
  draftRevision: "Draft revision {version}. Review the PDF before confirming it.",
  checkedRevision: "Checked revision {version}. Save PDF exports this exact copy.",
  refreshFigures: "Refresh figures",
  changedFigures: "Figures refreshed. Review your brief and discussion points against the new preview.",
  changedPortfolios: "Portfolios changed. Review the brief and discussion points for the new selection before confirming.",
  figuresAvailable: "Updated figures are available. Refresh for a new draft, or save this checked revision.",
  saveChecked: "Save checked PDF",
  unsupportedClaim: "Needs review. One snapshot cannot establish a change over time. Try wording such as “Review USD exposure against dated statements.”",
  revisionConflict: "A newer revision exists. Open it from Saved revisions, or save your edits separately.",
  unsavedEdits: "Save and preview the edited draft before confirming it.",
  exportPending: "PDF saved · export record pending.",
  verifyFile: "Check whether the PDF was saved before retrying. Confirm the result below.",
  exportRecorded: "Export record updated.",
  noExportAttempt: "No export attempt was found for this revision.",
  fileDiffers: "The selected file differs from the checked PDF. Choose the exact saved copy.",
  checkedLabel: "Checked",
  draftLabel: "Draft",
  saveError: "The file could not be saved: {message}",
};

const UI: Record<Lang, typeof english> = {
  en: english,
  "zh-Hans": {
    title: "报告包",
    reportType: "报告类型",
    netWorth: "标准财务报告",
    familyMeeting: "会议资料包",
    portfolioAppendix: "包含投资组合附录",
    previewOnly: "仅可预览。您没有保存此报告的权限。",
    language: "语言",
    portfolios: "投资组合",
    selected: "已选 {count} 个",
    selectAll: "全选",
    clearSelection: "清除选择",
    refresh: "刷新",
    generate: "生成报告",
    unnamed: "未命名投资组合",
    loadingPortfolios: "正在加载投资组合…",
    emptyWorkspace: "此工作区没有可用的投资组合。",
    loadError: "无法加载投资组合。请刷新后重试。",
    hostUpdate: "请更新 HelloHQ 以使用此版本的报告包。",
    readDenied: "请在插件权限中允许读取投资组合名称和合计，然后刷新。",
    preview: "PDF 预览",
    pdfPage: "第 {page} 页，共 {count} 页",
    pdfPageError: "无法显示此 PDF 页面。",
    choosePortfolios: "选择投资组合以生成报告。",
    readyToGenerate: "生成报告以预览所选的投资组合。",
    loadingReport: "正在生成报告…",
    unavailableReport: "报告缺少预览内容或读取时间。",
    reportError: "无法生成报告：{message}",
    denied: "权限被拒绝：{message}",
    savePdf: "保存 PDF",
    moreFormats: "更多格式",
    saveMarkdown: "保存为 Markdown",
    saveHtml: "保存为 HTML",
    saveText: "保存为文本",
    saved: "已保存 {name}。",
    cancelled: "已取消保存，未写入任何内容。",
    saveDenied: "此插件无权保存文件。",
    savedRevisions: "已保存的版本",
    openRevision: "打开版本",
    openingBrief: "会议简报",
    discussionPoints: "讨论要点（每行一条）",
    updateDraft: "保存并预览草稿",
    checkDraft: "确认此预览",
    saveSeparate: "另存为独立草稿",
    repairExport: "确认文件已保存",
    fileMissing: "文件未保存",
    draftRevision: "草稿版本 {version}。请检查 PDF 后确认。",
    checkedRevision: "已确认版本 {version}。保存 PDF 将导出此版本。",
    refreshFigures: "刷新数据",
    changedFigures: "数据已刷新。请对照新预览检查简报和讨论要点。",
    changedPortfolios: "所选投资组合已更改。确认前，请按新的投资组合范围复核简报和讨论要点。",
    figuresAvailable: "已有更新的数据。可以刷新并生成新草稿，或保存当前已确认版本。",
    saveChecked: "保存已确认的 PDF",
    unsupportedClaim: "需要复核。单期数据无法证明变化。可改为“根据有日期的对账单核对美元敞口”。",
    revisionConflict: "已有更新版本。请打开已保存的版本，或另存您的修改。",
    unsavedEdits: "请先保存并预览修改后的草稿。",
    exportPending: "PDF 已保存 · 导出记录待确认。",
    verifyFile: "重试前请核实 PDF 是否已保存，并在下方确认。",
    exportRecorded: "导出记录已更新。",
    noExportAttempt: "未找到此修订版的导出记录。",
    fileDiffers: "所选文件与已确认的 PDF 不同。请选择完全相同的已保存副本。",
    checkedLabel: "已确认",
    draftLabel: "草稿",
    saveError: "无法保存文件：{message}",
  },
};

type CopyKey = keyof typeof english;
type ReportError = { key: "reportError" | "denied"; message: string };

const host = new HQHost();
const app = document.querySelector<HTMLElement>("#app")!;
const languageToggle = document.querySelector<HTMLButtonElement>("#language-toggle")!;
const languageValue = document.querySelector<HTMLElement>("#language-value")!;
const languageList = document.querySelector<HTMLElement>("#language-list")!;
const languageOptions = languageList.querySelectorAll<HTMLButtonElement>("[data-language]");
const closeLanguageMenu = wireToolbarMenu(languageToggle, languageList);
const reportType = document.querySelector<HTMLSelectElement>("#report-type")!;
const appendixOption = document.querySelector<HTMLElement>("#appendix-option")!;
const appendix = document.querySelector<HTMLInputElement>("#portfolio-appendix")!;
const portfolioList = document.querySelector<HTMLElement>("#portfolio-list")!;
const portfolioStatus = document.querySelector<HTMLElement>("#portfolio-status")!;
const selectedCount = document.querySelector<HTMLElement>("#selected-count")!;
const selectAll = document.querySelector<HTMLButtonElement>("#select-all")!;
const refresh = document.querySelector<HTMLButtonElement>("#refresh")!;
const generate = document.querySelector<HTMLButtonElement>("#generate")!;
const formatsToggle = document.querySelector<HTMLButtonElement>("#formats-toggle")!;
const closeFormatsMenu = wireToolbarMenu(formatsToggle, document.querySelector("#formats-list")!);
const exportButtons = app.querySelectorAll<HTMLButtonElement>("button[data-format]");
const exportStatus = document.querySelector<HTMLElement>("#export-status")!;
const reportPanel = document.querySelector<HTMLElement>("#report-panel")!;
const preview = document.querySelector<HTMLElement>("#preview")!;
const meetingEditor = document.querySelector<HTMLElement>("#meeting-editor")!;
const brief = document.querySelector<HTMLTextAreaElement>("#brief")!;
const discussion = document.querySelector<HTMLTextAreaElement>("#discussion")!;
const updateDraft = document.querySelector<HTMLButtonElement>("#update-draft")!;
const checkDraft = document.querySelector<HTMLButtonElement>("#check-draft")!;
const saveSeparate = document.querySelector<HTMLButtonElement>("#save-separate")!;
const repairExport = document.querySelector<HTMLButtonElement>("#repair-export")!;
const fileMissing = document.querySelector<HTMLButtonElement>("#file-missing")!;
const reviewStatus = document.querySelector<HTMLElement>("#review-status")!;
const revisionOptions = document.querySelector<HTMLElement>("#revision-options")!;
const revisionList = document.querySelector<HTMLSelectElement>("#revision-list")!;
const openRevision = document.querySelector<HTMLButtonElement>("#open-revision")!;

const portfolioInputs = new Map<string, HTMLInputElement>();
const selectedIds = new Set<string>();
let lang: Lang = initialLang();
interface PreparedReport {
  report: Report;
  pdf: Uint8Array;
  pages: HTMLElement;
}

let current: PreparedReport | null = null;
let appendixAllowed = false;
let exportFormats = new Set<Format>();
let namesLoading = false;
let namesError: "loadError" | "readDenied" | "hostUpdate" | null = null;
let reportLoading = false;
let reportError: ReportError | null = null;
let saving = false;
let meetingAllowed = false;
let receivedContext = false;
let meetingEditable = false;
let meetingCheckable = false;
let meetingDraft: MeetingDraft | null = null;
let activeRevision: RevisionRef | null = null;
let revisions: RevisionRef[] = [];
let draftDirty = false;
let revisionConflict = false;
let draftReviewNotice: "changedFigures" | "changedPortfolios" | null = null;
let figuresAvailable = false;
let exportRecovery: "pending" | "unknown" | null = null;

// All previews and exports belong to the current report selection.
let previewJob: AbortController | null = null;

function initialLang(): Lang {
  const tag = navigator.language.toLowerCase();
  return tag === "zh" || tag === "zh-cn" || tag === "zh-sg" || tag.startsWith("zh-hans")
    ? "zh-Hans"
    : "en";
}

function t(key: CopyKey, values: Record<string, string | number> = {}): string {
  return UI[lang][key].replace(/\{(\w+)\}/g, (token, name: string) => String(values[name] ?? token));
}

function translate(): void {
  document.documentElement.lang = lang;
  document.title = t("title");
  reportPanel.setAttribute("aria-label", t("preview"));
  for (const option of languageOptions) {
    const selected = option.dataset.language === lang;
    option.setAttribute("aria-checked", String(selected));
    if (selected) {
      languageValue.textContent = option.textContent;
      languageValue.lang = lang;
    }
  }
  for (const element of app.querySelectorAll<HTMLElement>("[data-copy]")) {
    element.textContent = t(element.dataset.copy as CopyKey);
  }
}

async function loadPortfolios(): Promise<void> {
  if (namesLoading || saving) return;
  invalidateReport();
  namesLoading = true;
  namesError = null;
  syncControls();
  updatePreview();
  try {
    const context = await host.readReportPackContext();
    const portfolios = context.portfolios;
    if (!Array.isArray(portfolios) || !Array.isArray(context.export_formats) ||
        !Array.isArray(context.report_types) ||
        !context.report_types.includes("net_worth") ||
        typeof context.family_meeting_appendix !== "boolean") {
      throw new Error(t("hostUpdate"));
    }
    appendixAllowed = context.family_meeting_appendix;
    meetingAllowed = context.report_types.includes("family_meeting");
    meetingEditable = context.meeting_editable === true;
    meetingCheckable = context.meeting_checkable === true;
    for (const option of reportType.options) {
      option.hidden = !context.report_types.includes(option.value as ReportType);
      option.disabled = option.hidden;
    }
    if (!context.report_types.includes(reportType.value as ReportType)) {
      reportType.value = "net_worth";
    }
    exportFormats = new Set(context.export_formats);
    portfolioInputs.clear();
    const choices = document.createDocumentFragment();
    for (const portfolio of portfolios) {
      if (!portfolio.id || portfolioInputs.has(portfolio.id)) continue;
      choices.append(portfolioOption(portfolio));
    }
    portfolioList.replaceChildren(choices);
    for (const id of selectedIds) {
      if (!portfolioInputs.has(id)) selectedIds.delete(id);
    }
    if (!receivedContext) {
      receivedContext = true;
      if (context.initial_portfolio_id && portfolioInputs.has(context.initial_portfolio_id)) {
        selectedIds.add(context.initial_portfolio_id);
      }
      if (context.report_types.includes(context.initial_report_type)) {
        reportType.value = context.initial_report_type;
      }
    }
    if (meetingAllowed) await loadRevisions();
  } catch (error) {
    portfolioInputs.clear();
    portfolioList.replaceChildren();
    selectedIds.clear();
    appendixAllowed = false;
    meetingAllowed = false;
    meetingEditable = false;
    meetingCheckable = false;
    revisions = [];
    exportFormats.clear();
    namesError = error instanceof HQPermissionError
      ? "readDenied"
      : error instanceof HQHostError && error.code === "bad_request"
        ? "hostUpdate"
        : "loadError";
  } finally {
    namesLoading = false;
    syncControls();
    updatePreview();
  }
}

function portfolioOption(portfolio: PortfolioName): HTMLLabelElement {
  const label = document.createElement("label");
  label.className = "portfolio-option";
  const input = document.createElement("input");
  input.type = "checkbox";
  const name = document.createElement("span");
  const title = portfolio.name?.trim();
  if (!title) name.dataset.copy = "unnamed";
  name.textContent = title || t("unnamed");
  label.append(input, name);
  portfolioInputs.set(portfolio.id, input);
  input.addEventListener("change", () => {
    if (input.checked) selectedIds.add(portfolio.id);
    else selectedIds.delete(portfolio.id);
    selectionChanged();
  });
  return label;
}

function allSelected(): boolean {
  return selectedIds.size > 0 && selectedIds.size === portfolioInputs.size;
}

function invalidateReport(): void {
  previewJob?.abort();
  previewJob = null;
  current = null;
  reportError = null;
  reportLoading = false;
  setExportStatus("");
}

function startPreview(): AbortSignal {
  previewJob?.abort();
  previewJob = new AbortController();
  return previewJob.signal;
}

function selectionChanged(): void {
  invalidateReport();
  syncControls();
  updatePreview();
}

function reportArgs(lang: Lang, type: ReportType, ids = [...selectedIds]) {
  return {
    lang,
    report_type: type,
    include_portfolio_appendix: type === "family_meeting" && appendixAllowed && appendix.checked,
    portfolio_ids: ids,
    time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone ?? "",
    utc_offset_minutes: -new Date().getTimezoneOffset(),
  };
}

async function generateReport(): Promise<void> {
  if (namesLoading || saving || !selectedIds.size) return;
  invalidateReport();
  const signal = startPreview();
  // The host starts a new WebView session when the family workspace changes.
  const previousDraft = meetingDraft && { ...meetingDraft, brief: brief.value, discussion: discussion.value };
  const requestedLang = lang;
  const requestedType = reportType.value as ReportType;
  const args = reportArgs(requestedLang, requestedType);
  reportLoading = true;
  syncControls();
  updatePreview();
  try {
    const report = await host.compute<Report>("report", args);
    if (signal.aborted) return;
    if (report.lang !== requestedLang || report.report_type !== requestedType ||
        report.include_portfolio_appendix !== args.include_portfolio_appendix ||
        !Array.isArray(report.blocks) || !report.display_time) {
      throw new Error(t("unavailableReport"));
    }
    if (report.report_type === "family_meeting") {
      const { draft, sameSelection } = prepareMeetingDraft(report, previousDraft);
      if (!sameSelection) activeRevision = null;
      meetingDraft = draft;
      brief.value = meetingDraft.brief;
      discussion.value = meetingDraft.discussion;
      draftReviewNotice = previousDraft && (sameSelection ? "changedFigures" : "changedPortfolios");
      figuresAvailable = false;
      draftDirty = true;
      revisionConflict = false;
      exportRecovery = null;
      const prepared = await renderReport(report, signal, meetingDraft);
      if (signal.aborted) return;
      current = prepared;
      if (meetingEditable) await persistDraft();
    } else {
      const prepared = await renderReport(report, signal);
      if (signal.aborted) return;
      if (exportFormats.has("pdf")) {
        const source = report.revision_source;
        if (!source) throw new Error(t("unavailableReport"));
        await host.compute("report_pack_preview_standard_pdf", {
          source,
          name: standardPdfName(report),
          pdf: encodePdf(prepared.pdf),
        });
      }
      if (!signal.aborted) current = prepared;
    }
  } catch (error) {
    if (signal.aborted) return;
    if (current) {
      setExportStatus(t("saveError", { message: errorMessage(error) }), true);
    } else {
      reportError = error instanceof HQPermissionError
        ? { key: "denied", message: error.permissionId }
        : { key: "reportError", message: errorMessage(error) };
    }
  } finally {
    if (!signal.aborted) {
      reportLoading = false;
      syncControls();
      updatePreview();
    }
  }
}

async function renderReport(report: Report, signal: AbortSignal, draft?: MeetingDraft, savedPdf?: Uint8Array): Promise<PreparedReport> {
  const [{ createReportPdf }, { renderPdfPreview }] = await Promise.all([
    import("./pdf.js"),
    import("./pdf_preview.js"),
  ]);
  signal.throwIfAborted();
  const pdf = savedPdf ?? await createReportPdf(
    draft ? meetingBlocks(draft) : report.blocks, report.generated_at, report.lang, report.evidence_revision,
  );
  signal.throwIfAborted();
  const pages = await renderPdfPreview(pdf, {
    signal,
    pageLabel: (page, count) => t("pdfPage", { page, count }),
    pageError: t("pdfPageError"),
  });
  return { report, pdf, pages };
}

function revisionKey(revision: RevisionRef): string {
  return `${revision.id}:${revision.version}`;
}

async function loadRevisions(): Promise<void> {
  try {
    revisions = await host.compute<RevisionRef[]>("report_pack_revisions", {});
  } catch {
    revisions = [];
  }
  const selected = revisionList.value;
  const options = revisions.map(revision => {
    const option = document.createElement("option");
    option.value = revisionKey(revision);
    const date = new Date(revision.created_at).toLocaleString(lang);
    const scope = revision.portfolios.map(id => portfolioInputs.get(id)?.nextElementSibling?.textContent ?? "").filter(Boolean);
    const state = t(revision.checked ? "checkedLabel" : "draftLabel");
    option.textContent = [date, `r${revision.version} ${state}`, scope.join(", ")].filter(Boolean).join(" · ");
    return option;
  });
  revisionList.replaceChildren(...options);
  if (selected) revisionList.value = selected;
}

async function reopenRevision(): Promise<void> {
  const revision = revisions.find(item => revisionKey(item) === revisionList.value);
  if (!revision || saving || reportLoading) return;
  invalidateReport();
  await withBusy(async () => {
    const saved = await host.compute<StoredRevision>("report_pack_open_revision", revisionArgs(revision));
    meetingDraft = saved.draft;
    activeRevision = saved;
    lang = saved.draft.report.lang;
    reportType.value = "family_meeting";
    brief.value = saved.draft.brief;
    discussion.value = saved.draft.discussion;
    selectedIds.clear();
    for (const id of saved.portfolios) selectedIds.add(id);
    draftReviewNotice = null;
    figuresAvailable = false;
    draftDirty = false;
    revisionConflict = false;
    exportRecovery = saved.export_state === "pending" ? "unknown" : null;
    if (exportRecovery) setExportStatus(t("verifyFile"));
    translate();
    const pdf = Uint8Array.from(atob(saved.pdf), char => char.charCodeAt(0));
    current = await renderReport(saved.draft.report, startPreview(), saved.draft, pdf);
    updatePreview();
    if (saved.checked && !exportRecovery) {
      await checkForUpdatedFigures(saved.draft.report, saved.portfolios);
    }
  });
}

async function persistDraft(separate = false): Promise<void> {
  if (!current || !meetingDraft || !meetingEditable) return;
  const { documents: unusedExports, ...report } = meetingDraft.report;
  const result = await host.compute<RevisionRef | { status: "conflict" }>("report_pack_save_revision", {
    ...revisionArgs(activeRevision),
    separate,
    ...(meetingDraft.report.revision_source ? { source: meetingDraft.report.revision_source } : {}),
    draft: JSON.stringify({ ...meetingDraft, report }),
    pdf: encodePdf(current.pdf),
  });
  revisionConflict = "status" in result;
  if (!("status" in result)) {
    activeRevision = result;
    draftDirty = false;
  } else {
    draftDirty = true;
  }
  await loadRevisions();
}

async function updateMeetingDraft(separate = false): Promise<void> {
  if (!meetingDraft || !current || saving || !meetingEditable) return;
  await withBusy(async () => {
    draftDirty = true;
    meetingDraft = { ...meetingDraft!, brief: brief.value, discussion: discussion.value };
    current = await renderReport(meetingDraft.report, startPreview(), meetingDraft);
    draftReviewNotice = null;
    exportRecovery = null;
    updatePreview();
    await persistDraft(separate);
  });
}

async function approveDraft(): Promise<void> {
  if (!meetingCheckable || !activeRevision || draftDirty || !meetingDraft || hasComparativeClaim(meetingDraft)) return;
  await withBusy(async () => {
    const result = await host.compute<RevisionRef | { status: "conflict" }>("report_pack_check_revision", revisionArgs(activeRevision));
    revisionConflict = "status" in result;
    if (!("status" in result)) activeRevision = result;
    draftReviewNotice = null;
    await loadRevisions();
  });
}

interface MeetingExport {
  status: "saved" | "cancelled" | "verify_file" | "file_differs" | "record_pending" | "recorded" | "no_attempt" | "denied" | "busy";
  name?: string;
}

async function exportMeetingPdf(fileExists?: boolean): Promise<void> {
  if (fileExists === undefined && !figuresAvailable && current && activeRevision &&
      await checkForUpdatedFigures(current.report, activeRevision.portfolios)) return;
  const result = await host.compute<MeetingExport>(
    fileExists === undefined ? "report_pack_export_revision" : "report_pack_repair_export",
    { ...revisionArgs(activeRevision), file_exists: fileExists ?? false },
  );
  exportRecovery = result.status === "verify_file" || result.status === "file_differs"
    ? "unknown" : result.status === "record_pending" ? "pending" : null;
  const messages: Record<MeetingExport["status"], CopyKey> = {
    saved: "saved",
    cancelled: "cancelled",
    verify_file: "verifyFile",
    file_differs: "fileDiffers",
    record_pending: "exportPending",
    recorded: "exportRecorded",
    no_attempt: "noExportAttempt",
    denied: "saveDenied",
    busy: "verifyFile",
  };
  setExportStatus(t(messages[result.status], { name: result.name ?? "" }), result.status === "denied");
}

async function checkForUpdatedFigures(report: Report, portfolios: string[]): Promise<boolean> {
  if (!report.financial_fingerprint) return false;
  try {
    const fresh = await host.compute<Report>("report", reportArgs(report.lang, "family_meeting", portfolios));
    figuresAvailable = fresh.financial_fingerprint !== undefined &&
      fresh.financial_fingerprint !== report.financial_fingerprint;
  } catch {
    // The host rechecks permissions independently when exporting the saved bytes.
  }
  return figuresAvailable;
}

async function withBusy(action: () => Promise<void>): Promise<void> {
  if (saving || reportLoading) return;
  saving = true;
  setExportStatus("");
  syncControls();
  try {
    await action();
  } catch (error) {
    setExportStatus(t("saveError", { message: errorMessage(error) }), true);
  } finally {
    saving = false;
    syncControls();
  }
}

function syncMeetingControls(meeting: boolean, busy: boolean): void {
  revisionOptions.hidden = !meetingAllowed || !revisions.length;
  revisionList.disabled = busy;
  openRevision.disabled = busy || !revisionList.value;
  meetingEditor.hidden = !meeting || !meetingDraft;
  if (meetingEditor.hidden) return;
  const unsupported = meetingDraft !== null && hasComparativeClaim({
    ...meetingDraft,
    brief: brief.value,
    discussion: discussion.value,
  });
  brief.readOnly = !meetingEditable || busy;
  discussion.readOnly = brief.readOnly;
  updateDraft.hidden = !meetingEditable;
  updateDraft.disabled = busy || !draftDirty || revisionConflict;
  checkDraft.hidden = !meetingCheckable;
  checkDraft.disabled = busy || !activeRevision || activeRevision.checked ||
    draftDirty || revisionConflict || unsupported;
  saveSeparate.hidden = !meetingEditable || !revisionConflict;
  saveSeparate.disabled = busy;
  repairExport.hidden = !exportRecovery || !exportFormats.has("pdf");
  fileMissing.hidden = exportRecovery !== "unknown" || !exportFormats.has("pdf");
  repairExport.disabled = fileMissing.disabled = busy;
  reviewStatus.textContent = revisionConflict ? t("revisionConflict")
    : unsupported ? t("unsupportedClaim")
    : figuresAvailable ? t("figuresAvailable")
    : draftReviewNotice ? t(draftReviewNotice)
    : draftDirty ? t("unsavedEdits")
    : activeRevision ? t(activeRevision.checked ? "checkedRevision" : "draftRevision", { version: activeRevision.version })
    : !meetingEditable ? t("previewOnly") : "";
}

function updatePreview(): void {
  if (current) {
    preview.replaceChildren(current.pages);
    if (!exportFormats.size && !exportStatus.textContent) setExportStatus(t("previewOnly"));
    return;
  }
  const prompt = document.createElement("p");
  prompt.className = "preview-message";
  if (reportError) {
    prompt.classList.add("error");
    prompt.setAttribute("role", "alert");
    prompt.textContent = t(reportError.key, { message: reportError.message });
  } else if (reportLoading) {
    prompt.setAttribute("role", "status");
    prompt.textContent = t("loadingReport");
  } else if (!namesLoading && !namesError && portfolioInputs.size > 0) {
    prompt.textContent = t(selectedIds.size ? "readyToGenerate" : "choosePortfolios");
  }
  preview.replaceChildren(prompt);
}

function canExport(): boolean {
  const status = current?.report.data_status;
  if (status !== "complete" && status !== "partial" && status !== "no_totals") return false;
  if (current?.report.report_type !== "family_meeting") return true;
  return activeRevision?.checked === true && !draftDirty && exportRecovery === null;
}

function standardPdfName(report: StandardReport): string {
  return report.documents.markdown.filename.replace(/\.md$/, ".pdf");
}

async function save(format: Format): Promise<void> {
  if (!current || saving || reportLoading || !canExport() || !exportFormats.has(format)) return;
  const { report, pdf } = current;
  const fromMenu = format !== "pdf";
  closeFormatsMenu(fromMenu);
  saving = true;
  syncControls();
  try {
    if (report.report_type === "family_meeting") {
      await exportMeetingPdf();
      return;
    }
    let filename: string;
    let content: string | Uint8Array;
    if (format === "pdf") {
      content = pdf;
      filename = standardPdfName(report);
    } else {
      ({ filename, content } = report.documents[format]);
    }
    const { saved } = await host.writeExternal(filename, content);
    setExportStatus(saved ? t("saved", { name: filename }) : t("cancelled"));
  } catch (error) {
    setExportStatus(error instanceof HQPermissionError
      ? t("saveDenied")
      : t("saveError", { message: errorMessage(error) }), true);
  } finally {
    saving = false;
    syncControls();
    if (fromMenu && document.activeElement === document.body) formatsToggle.focus();
  }
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function setExportStatus(text: string, error = false): void {
  exportStatus.textContent = text;
  exportStatus.classList.toggle("error", error);
}

function wireToolbarMenu(trigger: HTMLButtonElement, list: HTMLElement): (restoreFocus?: boolean) => void {
  const root = trigger.parentElement!;
  const items = Array.from(list.querySelectorAll("button"));
  const enabledItems = () => items.filter(item => !item.disabled);

  function close(restoreFocus = false): void {
    if (list.hidden) return;
    list.hidden = true;
    trigger.setAttribute("aria-expanded", "false");
    if (restoreFocus) trigger.focus();
  }

  function open(edge?: "first" | "last"): void {
    const enabled = enabledItems();
    if (!enabled.length) return;
    list.hidden = false;
    trigger.setAttribute("aria-expanded", "true");
    const selected = edge === undefined
      ? enabled.find(item => item.getAttribute("aria-checked") === "true")
      : undefined;
    (selected ?? enabled[edge === "last" ? enabled.length - 1 : 0]).focus();
  }

  trigger.addEventListener("click", () => {
    if (list.hidden) open();
    else close(true);
  });
  root.addEventListener("keydown", (event) => {
    if (event.target === trigger && (event.key === "ArrowDown" || event.key === "ArrowUp")) {
      event.preventDefault();
      open(event.key === "ArrowDown" ? "first" : "last");
      return;
    }
    if (list.hidden) return;
    if (event.key === "Escape" || event.key === "Tab") {
      if (event.key === "Escape") event.preventDefault();
      close(true);
      return;
    }

    const enabled = enabledItems();
    const index = enabled.indexOf(event.target as HTMLButtonElement);
    if (index < 0) return;
    let next: HTMLButtonElement;
    switch (event.key) {
      case "ArrowDown":
        next = enabled[(index + 1) % enabled.length];
        break;
      case "ArrowUp":
        next = enabled[(index + enabled.length - 1) % enabled.length];
        break;
      case "Home":
        next = enabled[0];
        break;
      case "End":
        next = enabled[enabled.length - 1];
        break;
      default:
        return;
    }
    event.preventDefault();
    next.focus();
  });
  for (const eventName of ["pointerdown", "focusin"]) {
    document.addEventListener(eventName, (event) => {
      if (!list.hidden && !root.contains(event.target as Node)) close();
    });
  }
  return close;
}

function syncControls(): void {
  reportPanel.setAttribute("aria-busy", String(reportLoading));
  portfolioList.setAttribute("aria-busy", String(namesLoading));
  portfolioStatus.classList.toggle("error", namesError !== null);
  portfolioStatus.textContent = namesLoading
    ? t("loadingPortfolios")
    : namesError
    ? t(namesError)
    : portfolioInputs.size === 0
    ? t("emptyWorkspace")
    : "";

  const busy = namesLoading || reportLoading || saving;
  reportType.disabled = busy || namesError !== null;
  appendixOption.hidden = !appendixAllowed || reportType.value !== "family_meeting";
  if (!appendixAllowed) appendix.checked = false;
  appendix.disabled = appendixOption.hidden || reportType.disabled;
  languageToggle.disabled = busy;
  if (saving) closeLanguageMenu();
  refresh.disabled = namesLoading || reportLoading || saving;
  generate.disabled = refresh.disabled || !selectedIds.size;
  const refreshingMeeting = reportType.value === "family_meeting" &&
    draftForSelection(meetingDraft, selectedIds) !== null;
  generate.textContent = t(refreshingMeeting ? "refreshFigures" : "generate");
  selectAll.disabled = busy || !portfolioInputs.size;
  selectAll.textContent = t(allSelected() ? "clearSelection" : "selectAll");
  selectedCount.textContent = t("selected", { count: selectedIds.size });
  for (const [id, input] of portfolioInputs) {
    input.checked = selectedIds.has(id);
    input.disabled = busy;
  }

  const exportDisabled = reportLoading || saving || !canExport();
  const meeting = current?.report.report_type === "family_meeting";
  formatsToggle.disabled = meeting || exportDisabled || !["html", "markdown", "text"].some(
    format => exportFormats.has(format as TextFormat),
  );
  if (formatsToggle.disabled) closeFormatsMenu();
  for (const button of exportButtons) {
    const format = button.dataset.format as Format;
    button.disabled = exportDisabled || !exportFormats.has(format) || (meeting && format !== "pdf");
    if (format === "pdf") button.textContent = t(meeting && figuresAvailable ? "saveChecked" : "savePdf");
  }
  syncMeetingControls(Boolean(meeting), busy);
}

for (const option of languageOptions) {
  option.addEventListener("click", () => {
    closeLanguageMenu(true);
    const next = option.dataset.language as Lang;
    if (next === lang) return;
    const hadReport = current !== null || reportLoading;
    lang = next;
    translate();
    if (hadReport) {
      void generateReport();
    } else {
      setExportStatus("");
      syncControls();
      updatePreview();
    }
  });
}
reportType.addEventListener("change", selectionChanged);
appendix.addEventListener("change", selectionChanged);
selectAll.addEventListener("click", () => {
  const clear = allSelected();
  selectedIds.clear();
  if (!clear) {
    for (const id of portfolioInputs.keys()) selectedIds.add(id);
  }
  selectionChanged();
});
refresh.addEventListener("click", () => void loadPortfolios());
generate.addEventListener("click", () => void generateReport());
openRevision.addEventListener("click", () => void reopenRevision());
revisionList.addEventListener("change", syncControls);
updateDraft.addEventListener("click", () => void updateMeetingDraft());
saveSeparate.addEventListener("click", () => void updateMeetingDraft(true));
checkDraft.addEventListener("click", () => void approveDraft());
repairExport.addEventListener("click", () => void withBusy(() => exportMeetingPdf(true)));
fileMissing.addEventListener("click", () => void withBusy(() => exportMeetingPdf(false)));
for (const field of [brief, discussion]) {
  field.addEventListener("input", () => {
    draftDirty = true;
    setExportStatus("");
    syncControls();
  });
}
for (const button of exportButtons) {
  button.addEventListener("click", () => void save(button.dataset.format as Format));
}

translate();
void loadPortfolios();
