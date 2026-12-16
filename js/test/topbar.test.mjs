// topbar.js: the app's Paste and Debug buttons in mweb's top bar (PLAN.md §6.2 "Top bar buttons").
// Owner: Module B.
//
// The top-bar markup follows mweb's classes from the ytmweb c3_base CSS/JS (2026-11-27); an
// anonymous capture has no client-rendered DOM.

import test from 'node:test';
import assert from 'node:assert/strict';
import { createPage, assertClean, assertMatchesVector } from './harness.mjs';

const TOPBAR =
  '<ytm-mobile-topbar-renderer><header class="mobile-topbar-header" data-mode="browse">' +
  '<div class="mobile-topbar-header-content non-search-mode">' +
  '<div class="logo">YouTube</div>' +
  '<ytm-wrapper><button class="topbar-button-search-button" aria-label="Search YouTube"></button></ytm-wrapper>' +
  '<button class="topbar-menu-button-avatar-button" aria-label="Account"></button>' +
  '</div></header></ytm-mobile-topbar-renderer>';

const VIEW_MODEL_TOPBAR =
  '<div class="ytTopBarViewModelHost" data-mode="browse"><div class="ytTopBarViewModelTrailingButtons">' +
  '<button class="ytTopBarViewModelSearchButton"></button><button class="avatar"></button>' +
  '</div></div>';

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function topbarPage(t, { role = 'browse', body = TOPBAR } = {}) {
  const page = await createPage({
    role,
    url: 'https://m.youtube.com/',
    scripts: ['topbar.js'],
    html: `<html><head><title>YouTube</title></head><body>${body}</body></html>`,
  });
  t.after(() => page.close());
  // Scripts run at document start; the buttons go in on the first mutation pass.
  await wait(150);
  return page;
}

function rowOrder(page, rowSelector) {
  const row = page.document.querySelector(rowSelector);
  return [...row.children].map((el) => el.className || el.tagName.toLowerCase());
}

test('topbar.js › browse top bar › Paste and Debug sit just before Search', async (t) => {
  const page = await topbarPage(t);
  assert.deepEqual(rowOrder(page, '.mobile-topbar-header-content'),
    ['logo', 'ytadless-topbar-buttons', 'ytm-wrapper', 'topbar-menu-button-avatar-button']);
  const buttons = [...page.document.querySelectorAll('.ytadless-topbar-buttons > button')];
  assert.deepEqual(buttons.map((b) => b.getAttribute('aria-label')), ['Paste a YouTube link', 'Debug and Settings']);
  assert.equal(buttons[0].textContent, 'Paste');
  // The ladybug is an outline SVG icon (like the player header's SF Symbol), not the 🐞 emoji.
  const icon = buttons[1].querySelector('svg');
  assert.ok(icon, 'Debug button has an SVG icon');
  assert.equal(icon.getAttribute('stroke'), 'currentColor');
  assert.equal(buttons[1].textContent, '');
  assertClean(page, 'browse top bar');
});

test('topbar.js › browse top bar › taps post topbarAction paste and debug', async (t) => {
  const page = await topbarPage(t);
  let mwebSawTap = false;
  page.document.querySelector('.mobile-topbar-header').addEventListener('click', () => { mwebSawTap = true; });
  page.document.querySelector('.ytadless-topbar-paste').click();
  page.document.querySelector('.ytadless-topbar-debug').click();
  const actions = page.posted('topbarAction');
  assert.deepEqual(actions.map((m) => m.action), ['paste', 'debug']);
  for (const m of actions) assertMatchesVector(m, 'topbarAction');
  assert.equal(mwebSawTap, false);
  assertClean(page, 'taps');
});

test('topbar.js › top bar rendered later › buttons are added once it appears', async (t) => {
  const page = await topbarPage(t, { body: '<div id="app"></div>' });
  assert.equal(page.document.querySelector('.ytadless-topbar-buttons'), null);
  page.document.getElementById('app').innerHTML = TOPBAR;
  await wait(150);
  assert.ok(page.document.querySelector('.mobile-topbar-header-content > .ytadless-topbar-buttons'));
  assertClean(page, 'late top bar');
});

test('topbar.js › mweb re-renders the top bar › buttons come back, only once', async (t) => {
  const page = await topbarPage(t);
  page.document.querySelector('ytm-mobile-topbar-renderer').outerHTML = TOPBAR;
  await wait(150);
  assert.equal(page.document.querySelectorAll('.ytadless-topbar-buttons').length, 1);
  assert.ok(page.document.querySelector('.mobile-topbar-header-content > .ytadless-topbar-buttons'));
  assertClean(page, 're-render');
});

test('topbar.js › view-model top bar › buttons go before its Search button', async (t) => {
  const page = await topbarPage(t, { body: VIEW_MODEL_TOPBAR });
  assert.deepEqual(rowOrder(page, '.ytTopBarViewModelTrailingButtons'),
    ['ytadless-topbar-buttons', 'ytTopBarViewModelSearchButton', 'avatar']);
  assertClean(page, 'view model');
});

test('topbar.js › no top bar › nothing added, no errors', async (t) => {
  const page = await topbarPage(t, { body: '<div>no header</div>' });
  await wait(100);
  assert.equal(page.document.querySelector('.ytadless-topbar-buttons'), null);
  assertClean(page, 'no top bar');
});
