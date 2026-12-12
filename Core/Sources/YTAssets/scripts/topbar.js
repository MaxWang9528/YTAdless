// topbar.js — owner: Module B (PLAN.md §6.2 "Top bar buttons").
//
// Browse only. Adds the app's buttons to mweb's top bar, just before its Search button:
//   Paste   native reads the clipboard and opens the YouTube link on it (PasteLink, YTCore)
//   ladybug opens the Debug panel (log, Capture, Settings). An outline SVG drawn like the SF Symbol
//           `ladybug` in the expanded player's header (user decision 2026-12-12: no 🐞 emoji).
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
      '.ytadless-topbar-debug{width:40px;height:48px;padding:0}' +
      '.ytadless-topbar-debug>svg{width:22px;height:22px;display:block;pointer-events:none}',
    BUTTONS: [
      { action: 'paste', className: 'ytadless-topbar-paste', text: 'Paste', label: 'Paste a YouTube link' },
      { action: 'debug', className: 'ytadless-topbar-debug', icon: 'ladybug', label: 'Debug and Settings' },
    ],
    // 24×24 outline icons in currentColor, so they follow mweb's light/dark text colour. Built with
    // createElementNS: mweb enforces Trusted Types, so innerHTML with markup would throw.
    ICONS: {
      ladybug: [
        ['ellipse', { cx: '12', cy: '14.2', rx: '6', ry: '6.8' }],  // shell
        ['path', { d: 'M9 7.9a3 3 0 0 1 6 0' }],                     // head
        ['path', { d: 'M12 7.5V21' }],                               // wing split
        ['path', { d: 'M10.4 5.3 8.8 3.4M13.6 5.3l1.6-1.9' }],       // antennae
        ['path', { d: 'M6.2 11.6H3.8M6 15H3.4M6.7 18.4l-2.1 1.5M17.8 11.6h2.4M18 15h2.6M17.3 18.4l2.1 1.5' }],  // legs
        ['circle', { cx: '9.3', cy: '12.6', r: '1', fill: 'currentColor', stroke: 'none' }],  // spots
        ['circle', { cx: '14.7', cy: '12.6', r: '1', fill: 'currentColor', stroke: 'none' }],
        ['circle', { cx: '9.4', cy: '16.6', r: '1', fill: 'currentColor', stroke: 'none' }],
        ['circle', { cx: '14.6', cy: '16.6', r: '1', fill: 'currentColor', stroke: 'none' }],
      ],
    },
  });

  const ns = window.__ytadless;
  if (!ns || typeof ns.guard !== 'function') return;

  ns.guard(SOURCE, () => {
    if (ns.config.role !== 'browse') return;

    let container = null;
    let scheduled = false;

    function buildIcon(shapes) {
      const SVG_NS = 'http://www.w3.org/2000/svg';
      const svg = document.createElementNS(SVG_NS, 'svg');
      const attrs = { viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', 'stroke-width': '1.6',
        'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true', focusable: 'false' };
      for (const [name, value] of Object.entries(attrs)) svg.setAttribute(name, value);
      for (const [tag, shapeAttrs] of shapes) {
        const shape = document.createElementNS(SVG_NS, tag);
        for (const [name, value] of Object.entries(shapeAttrs)) shape.setAttribute(name, value);
        svg.appendChild(shape);
      }
      return svg;
    }

    function buildContainer() {
      const box = document.createElement('div');
      box.className = CONFIG.CONTAINER_CLASS;
      for (const spec of CONFIG.BUTTONS) {
        const button = document.createElement('button');
        button.type = 'button';
        button.className = spec.className;
        if (spec.icon) button.appendChild(buildIcon(CONFIG.ICONS[spec.icon] || []));
        else button.textContent = spec.text;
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
