// topbar.js — owner: Module B (PLAN.md §6.2 "Top bar buttons").
//
// Browse only. Adds the app's buttons to mweb's top bar, just before its Search button:
//   Paste   native reads the clipboard and opens the YouTube link on it (PasteLink, YTCore)
//   🐞      opens the Debug panel (log, Capture, Settings)
// A tap posts topbarAction{action}. mweb renders the top bar in the client and re-renders it on
// navigation, so a MutationObserver puts the buttons back whenever they go missing or move. They
// sit inside mweb's row of trailing buttons, which mweb itself hides while the search box is open
// (`[data-mode=searching] > .non-search-mode {display:none}`), so they never cover the search box.
(() => {
  'use strict';

  const SOURCE = 'topbar.js';
  const CONFIG = Object.freeze({
    // mweb's Search button, 48×48. From the ytmweb c3_base CSS and JS (fetched 2026-11-27):
    // `.topbar-button-search-button` in `.mobile-topbar-header-content.non-search-mode`; the
    // newer top-bar view model uses `.ytTopBarViewModelSearchButton` in
    // `.ytTopBarViewModelTrailingButtons`. Tried in order.
    SEARCH_BUTTONS: ['.topbar-button-search-button', '.ytTopBarViewModelSearchButton'],
    // The row the Search button sits in; the buttons go before the row's child holding Search.
    ROWS: ['.mobile-topbar-header-content', '.ytTopBarViewModelTrailingButtons'],
    // Re-check at most this often while the page mutates (ms).
    RECHECK_DELAY_MS: 60,
    CONTAINER_CLASS: 'ytadless-topbar-buttons',
    STYLE_ID: 'ytadless-topbar-style',
    // `ytm-mobile-topbar-renderer{pointer-events:none}` with `button{pointer-events:auto}` in
    // mweb's CSS: the buttons must be <button>s, or re-enable pointer events themselves.
    CSS:
      '.ytadless-topbar-buttons{display:flex;align-items:center;flex-shrink:0;pointer-events:auto}' +
      '.ytadless-topbar-buttons>button{pointer-events:auto;border:0;margin:0;color:inherit;' +
      'background:transparent;-webkit-tap-highlight-color:transparent;cursor:pointer;' +
      'display:flex;align-items:center;justify-content:center}' +
      '.ytadless-topbar-paste{height:32px;padding:0 12px;margin-right:2px;border-radius:16px;' +
      'background:rgba(128,128,128,.22)!important;font:500 14px/1 Roboto,Arial,sans-serif}' +
      '.ytadless-topbar-debug{width:40px;height:48px;padding:0;font-size:18px;line-height:1}',
    BUTTONS: [
      { action: 'paste', className: 'ytadless-topbar-paste', text: 'Paste', label: 'Paste a YouTube link' },
      { action: 'debug', className: 'ytadless-topbar-debug', text: '\u{1F41E}', label: 'Debug and Settings' },
    ],
  });

  const ns = window.__ytadless;
  if (!ns || typeof ns.guard !== 'function') return;

  ns.guard(SOURCE, () => {
    if (ns.config.role !== 'browse') return;

    let container = null;
    let scheduled = false;

    function buildContainer() {
      const box = document.createElement('div');
      box.className = CONFIG.CONTAINER_CLASS;
      for (const spec of CONFIG.BUTTONS) {
        const button = document.createElement('button');
        button.type = 'button';
        button.className = spec.className;
        button.textContent = spec.text;
        button.setAttribute('aria-label', spec.label);
        button.dataset.ytadlessAction = spec.action;
        button.addEventListener('click', (e) => ns.guard(SOURCE, () => {
          e.preventDefault();
          e.stopPropagation();
          ns.post('topbarAction', { action: spec.action });
        }));
        box.appendChild(button);
      }
      return box;
    }

    function ensureStyle() {
      if (document.getElementById(CONFIG.STYLE_ID)) return;
      const parent = document.head || document.documentElement;
      if (!parent) return;
      const style = document.createElement('style');
      style.id = CONFIG.STYLE_ID;
      style.textContent = CONFIG.CSS;
      parent.appendChild(style);
    }

    function findSearchButton() {
      for (const selector of CONFIG.SEARCH_BUTTONS) {
        const found = document.querySelector(selector);
        if (found) return found;
      }
      return null;
    }

    /// Where the buttons belong: before the row's child that holds Search (or before Search).
    function anchor(search) {
      let row = null;
      for (const selector of CONFIG.ROWS) {
        row = search.closest(selector);
        if (row) break;
      }
      let child = search;
      if (row) {
        while (child.parentElement && child.parentElement !== row) child = child.parentElement;
        if (child.parentElement !== row) child = search;
      }
      return { parent: child.parentElement, before: child };
    }

    function ensure() {
      const search = findSearchButton();
      if (!search) return;
      const { parent, before } = anchor(search);
      if (!parent) return;
      if (container && container.parentElement === parent && container.nextElementSibling === before) return;
      ensureStyle();
      if (!container) {
        container = buildContainer();
        ns.log('info', SOURCE, 'added Paste and Debug to the top bar');
      }
      parent.insertBefore(container, before);
    }

    function schedule() {
      if (scheduled) return;
      scheduled = true;
      setTimeout(() => ns.guard(SOURCE, () => {
        scheduled = false;
        ensure();
      }), CONFIG.RECHECK_DELAY_MS);
    }

    const observer = new MutationObserver(() => ns.guard(SOURCE, schedule));
    observer.observe(document.documentElement, { childList: true, subtree: true });
    ensure();
  });
})();
