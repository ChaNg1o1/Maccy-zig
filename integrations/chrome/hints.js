(() => {
  if (globalThis.maccyZigHints) {
    globalThis.maccyZigHints.abort();
    delete globalThis.maccyZigHints;
    return false;
  }

  const controller = new AbortController();
  globalThis.maccyZigHints = controller;
  let last = "";
  let sent = 0;
  function publish(event) {
    if (!document.hasFocus() || document.hidden) return;
    const field = document.activeElement;
    if (!field || field.type === "password" ||
        /password|one-time-code|cc-|webauthn/i.test(field.autocomplete || "")) return;
    const selected = event?.type === "copy" ? window.getSelection()?.anchorNode : null;
    const origin = (selected?.nodeType === 1 ? selected : selected?.parentElement) || field;
    const cell = origin.closest("td,th,[role=gridcell]");
    const header = cell?.closest("table")?.tHead?.rows[0]?.cells[cell.cellIndex];
    const hint = {
      adapter: "browser",
      host: location.hostname,
      route: location.pathname.split("/").slice(0, 6).map(
        part => /^[a-z0-9_-]{1,24}$/i.test(part) ? part : ""
      ).join("/").slice(0, 96),
      field: [field.getAttribute("aria-label"), field.name, field.placeholder,
              field.labels?.[0]?.textContent, field.type].filter(Boolean).join(" ").slice(0, 96),
      column: header?.textContent?.trim().slice(0, 72) || "",
      record: cell?.parentElement?.rowIndex != null ? "row-" + cell.parentElement.rowIndex : "",
    };
    const signature = JSON.stringify(hint);
    if (event?.type !== "copy" && signature === last && Date.now() - sent < 1000) return;
    sent = Date.now();
    last = signature;
    chrome.runtime.sendMessage(hint).catch(() => {});
  }
  for (const event of ["focus", "focusin", "copy", "popstate", "pageshow"]) {
    window.addEventListener(event, publish, { capture: true, signal: controller.signal });
  }
  publish();
  return true;
})();
