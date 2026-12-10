// SPDX-License-Identifier: Apache-2.0

import "./pdf-worker.js";
import { getDocument } from "./pdf-renderer.js";

interface PreviewOptions {
  signal: AbortSignal;
  pageLabel: (page: number, count: number) => string;
  pageError: string;
}

/** Render the generated PDF from memory under the plugin WebView's local CSP. */
export async function renderPdfPreview(
  bytes: Uint8Array,
  { signal, pageLabel, pageError }: PreviewOptions,
): Promise<HTMLElement> {
  signal.throwIfAborted();
  // The bundled worker module registers its handler on the main thread. PDF.js
  // can then parse these bytes without a worker URL or remote document resources.
  const load = getDocument({
    data: bytes.slice(),
    useWasm: false,
    useSystemFonts: true,
    useWorkerFetch: false,
  });
  let observer: IntersectionObserver | undefined;
  const close = () => {
    observer?.disconnect();
    void load.destroy().catch(() => {});
  };
  signal.addEventListener("abort", close, { once: true });

  try {
    const pdf = await load.promise;
    signal.throwIfAborted();
    const pages = document.createElement("div");
    pages.className = "pdf-pages";

    async function draw(pageNumber: number, figure: HTMLElement): Promise<void> {
      const page = await pdf.getPage(pageNumber);
      signal.throwIfAborted();
      const viewport = page.getViewport({ scale: 2 });
      const canvas = document.createElement("canvas");
      canvas.width = Math.ceil(viewport.width);
      canvas.height = Math.ceil(viewport.height);
      canvas.setAttribute("aria-hidden", "true");
      const task = page.render({ canvas, viewport, background: "#fff" });
      const cancel = () => task.cancel();
      signal.addEventListener("abort", cancel, { once: true });
      try {
        await task.promise;
        const content = await page.getTextContent();
        signal.throwIfAborted();
        const text = document.createElement("p");
        text.className = "visually-hidden";
        text.textContent = content.items
          .map(item => "str" in item ? item.str + (item.hasEOL ? "\n" : " ") : "")
          .join("");
        figure.replaceChildren(canvas, text);
      } finally {
        signal.removeEventListener("abort", cancel);
        page.cleanup();
      }
    }

    observer = new IntersectionObserver(entries => {
      for (const { target, isIntersecting } of entries) {
        if (!isIntersecting || !(target instanceof HTMLElement) || signal.aborted) continue;
        observer?.unobserve(target);
        void draw(Number(target.dataset.page), target).catch(() => {
          if (signal.aborted) return;
          const message = document.createElement("p");
          message.className = "preview-message error";
          message.textContent = pageError;
          target.replaceChildren(message);
        });
      }
    });

    for (let page = 1; page <= pdf.numPages; page++) {
      const figure = document.createElement("figure");
      figure.className = "pdf-page";
      figure.dataset.page = String(page);
      figure.setAttribute("aria-label", pageLabel(page, pdf.numPages));
      pages.append(figure);
      if (page === 1) await draw(page, figure);
      else observer.observe(figure);
    }
    return pages;
  } catch (error) {
    signal.removeEventListener("abort", close);
    close();
    throw error;
  }
}
