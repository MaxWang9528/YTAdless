// The offline watch page (YTAssets scripts/offline/: watch.html, watch.js, watch.css; PLAN.md §6.8,
// offline player 2026-12-15) with the player role's manifest scripts, fed the shared sample
// TestVectors/watch-details/sample.json. Owner: Module D.
//
// On device the page is ytadless-offline://m.youtube.com/watch?v=ID; jsdom gives a custom scheme an
// opaque origin (no storage), so the page runs at the https URL with the same path and query.
// The harness runs inline scripts only, so watch.html's `<script src>` is replaced by watch.js's
// text: it then runs where it does on device, after the start scripts and before layout.js (end).

import test from 'node:test';
import assert from 'node:assert/strict';
import { createPage, assertClean, assertMatchesVector, readText, readJSON, PATHS, NAMESPACE } from './harness.mjs';
import { installMediaFakes, installMediaSession } from './media-fakes.mjs';

const ID = '0e3GPea1Tyg';
const URL_ = `https://m.youtube.com/watch?v=${ID}`;
const FIXTURE = 'sample.json';
const SAMPLE = readJSON(PATHS.vectors, 'watch-details', FIXTURE);
const WATCH_JS = readText(PATHS.scripts, 'offline', 'watch.js');
const SCRIPT_TAG = '<script src="/_offline/watch.js"></script>';

function pageHTML() {
  const html = readText(PATHS.scripts, 'offline', 'watch.html');
  assert.ok(html.includes(SCRIPT_TAG), 'watch.html loads /_offline/watch.js');
  assert.ok(!WATCH_JS.includes('</script'), 'watch.js can be inlined');
  return html.replace(SCRIPT_TAG, () => `<script>${WATCH_JS}</script>`);
}

async function offlinePage(t, { details = SAMPLE, status = 200, scripts = 'all' } = {}) {
  let media = null;
  let session = null;
  const page = await createPage({
    role: 'player',
    url: URL_,
    html: pageHTML(),
    scripts,
    routes: [
      { match: '/_offline/details', status, body: details },
      { match: () => true, status: 404, body: '' },   // SponsorBlock and friends: offline
    ],
    beforeScripts: (win) => {
      media = installMediaFakes(win);
      session = installMediaSession(win);
    },
  });
  t.after(() => page.close());
  await page.flush(20);
  const { document } = page;
  return { page, document, media, session, video: document.querySelector('video.html5-main-video') };
}

const texts = (nodes) => [...nodes].map((n) => n.textContent);

test('watch.js › header › names itself and its owner on line 1', () => {
  assert.match(WATCH_JS.split('\n')[0], /^\/\/ watch\.js — owner: Module D \(PLAN\.md §6\.8\)\.$/);
  assert.match(WATCH_JS, /const CONFIG = Object\.freeze\(/);
  assert.doesNotMatch(WATCH_JS, /innerHTML|outerHTML|insertAdjacentHTML|document\.write/);
});

test(`watch.js › ${FIXTURE} › mweb player skeleton: the video plays the saved MP4`, async (t) => {
  const { page, document, media, video } = await offlinePage(t);
  assert.ok(document.querySelector('body > #player-container-id.player-container > #player.player-size > #movie_player.html5-video-player > .html5-video-container > video'));
  assert.ok(document.querySelector('ytm-app .player-placeholder-wrapper .player-size'));
  assert.equal(video.getAttribute('src'), `/_offline/media?v=${ID}`);
  assert.ok(video.hasAttribute('playsinline') && video.hasAttribute('controls'));
  assert.ok(media(video).plays >= 1, 'autoplays');
  assert.equal(video.getAttribute('poster'), `/_offline/image?v=${ID}&name=thumbnail.jpg`);
  assert.equal(typeof document.querySelector('#movie_player').playVideo, 'function');
  assert.ok(page.requests.some((r) => r.url === `https://m.youtube.com/_offline/details?v=${ID}`));
  assertClean(page);
});

test(`watch.js › ${FIXTURE} › renders title, views, channel, likes and description`, async (t) => {
  const { page, document } = await offlinePage(t);
  assert.equal(document.title, `${SAMPLE.title} - YouTube`);
  assert.equal(document.querySelector('.yto-title').textContent, SAMPLE.title);
  assert.match(document.querySelector('.yto-meta').textContent, /^1\.2M views · 5 years ago/);
  const channel = document.querySelector('.yto-channel-row');
  assert.equal(channel.getAttribute('href'), 'https://m.youtube.com/@SampleChannel');
  assert.equal(channel.querySelector('.yto-channel-name').textContent, 'Sample Channel');
  assert.ok(channel.querySelector('.yto-verified'), 'verified check');
  assert.equal(channel.querySelector('.yto-subscribers').textContent, '1.5M subscribers');
  assert.equal(channel.querySelector('img.yto-avatar').getAttribute('src'), `/_offline/image?v=${ID}&name=a1b2c3d4.jpg`);
  assert.equal(document.querySelector('.yto-likes').textContent, '👍 20K');
  const desc = document.querySelector('#yto-description');
  assert.equal(desc.querySelector('.yto-description-text').textContent, SAMPLE.description.text);
  assert.ok(desc.classList.contains('yto-collapsed'));
  document.querySelector('.yto-meta').click();
  assert.ok(!desc.classList.contains('yto-collapsed'), 'tapping the views line expands the description');
  assertClean(page);
});

test(`watch.js › ${FIXTURE} › data markup renders as text`, async (t) => {
  const { page, document } = await offlinePage(t);
  assert.equal(document.querySelectorAll('script').length, 1, 'only watch.js itself');
  assert.equal(document.querySelector('#yto-page b'), null);
  assert.match(document.querySelector('.yto-description-text').textContent, /<b>not markup<\/b>/);
  const second = document.querySelectorAll('#yto-comments > .yto-comment')[1];
  assert.match(second.querySelector('.yto-comment-text').textContent, /<script>alert\(1\)<\/script> as plain text/);
  assertClean(page);
});

test(`watch.js › ${FIXTURE} › links: timestamps seek, URLs are normal links`, async (t) => {
  const { page, document, media, video } = await offlinePage(t);
  const stamps = document.querySelectorAll('.yto-description-text .yto-timestamp');
  assert.deepEqual(texts(stamps), ['0:00', '1:05']);
  for (const s of stamps) assert.equal(s.hasAttribute('href'), false, 'no href: router.js leaves it alone');
  video.pause();
  stamps[1].click();
  assert.equal(media(video).currentTime, 65);
  assert.equal(media(video).paused, false, 'a timestamp plays');
  document.querySelector('#yto-comments .yto-timestamp').click();
  assert.equal(media(video).currentTime, 65);
  const link = document.querySelector('.yto-description-text a[href]');
  assert.equal(link.textContent, 'https://example.com/page');
  assert.equal(link.getAttribute('href'), 'https://example.com/page');
  assert.deepEqual(page.posted('route'), []);
  link.click();
  assert.deepEqual(page.posted('route').map((m) => [m.url, m.trigger]), [['https://example.com/page', 'click']]);
  assertClean(page);
});

test(`watch.js › ${FIXTURE} › comments, creator, pinned, heart and saved replies`, async (t) => {
  const { page, document } = await offlinePage(t);
  assert.match(document.querySelector('#yto-comments .yto-section-header').textContent, /^Comments\s*4\.1K$/);
  const top = document.querySelectorAll('#yto-comments > .yto-comment');
  assert.equal(top.length, 2);
  const [pinned, second] = top;
  assert.equal(pinned.querySelector('.yto-pinned').textContent, '📌 Pinned by @SampleChannel');
  const author = pinned.querySelector('.yto-comment-header .yto-author');
  assert.equal(author.textContent, '@SampleChannel');
  assert.ok(author.classList.contains('yto-creator'));
  assert.equal(author.getAttribute('href'), 'https://m.youtube.com/@SampleChannel');
  assert.match(pinned.querySelector('.yto-comment-header').textContent, /· 5 years ago$/);
  assert.equal(pinned.querySelector('.yto-comment-likes').textContent, '👍 1.1K');
  const toggle = pinned.querySelector('.yto-replies-toggle');
  assert.equal(toggle.textContent, '12 replies · 2 saved');
  const replies = pinned.querySelector('.yto-replies');
  assert.equal(replies.hidden, true);
  toggle.click();
  assert.equal(replies.hidden, false);
  assert.equal(toggle.getAttribute('aria-expanded'), 'true');
  const replyNodes = replies.querySelectorAll('.yto-comment');
  assert.equal(replyNodes.length, 2);
  assert.equal(replyNodes[0].querySelector('.yto-heart').textContent, '❤ by @SampleChannel');
  assert.equal(replyNodes[0].querySelector('img.yto-avatar').getAttribute('src'), `/_offline/image?v=${ID}&name=e5f6a7b8.jpg`);
  const placeholder = replyNodes[1].querySelector('.yto-avatar-placeholder');
  assert.ok(placeholder, 'a reply without avatar gets a placeholder');
  assert.equal(placeholder.textContent, 'v');
  // An unmapped avatar URL (viewer-three's wasn't saved) is a placeholder too.
  assert.equal(second.querySelector('img'), null);
  assert.equal(second.querySelector('.yto-avatar-placeholder').textContent, 'v');
  assert.equal(second.querySelector('.yto-comment-likes').textContent, '👍 ');
  assert.equal(second.querySelector('.yto-replies-toggle'), null);
  assert.match(second.querySelector('.yto-comment-header').textContent, /3 years ago \(edited\)/);
  assert.equal(document.querySelector('.yto-not-saved'), null);
  assertClean(page);
});

test(`watch.js › ${FIXTURE} › the Downloaded indicator is shown`, async (t) => {
  const { page, document } = await offlinePage(t);
  const badge = document.querySelector('#yto-downloaded-badge');
  assert.ok(badge);
  assert.match(badge.textContent, /^Downloaded · playing from this iPhone· saved Dec 15, 2026$/);
  assert.ok(badge.compareDocumentPosition(document.querySelector('.yto-title')) & 4, 'badge sits above the title');
  assertClean(page);
});

test(`watch.js › ${FIXTURE} › videoMeta reaches native through hooks.js and player-bridge.js`, async (t) => {
  const { page, session } = await offlinePage(t);
  const metas = page.posted('videoMeta');
  assert.ok(metas.length >= 1, 'videoMeta posted');
  const meta = metas.at(-1);
  assertMatchesVector(meta, 'videoMeta');
  assert.equal(meta.videoId, ID);
  assert.equal(meta.title, SAMPLE.title);
  assert.equal(meta.author, 'Sample Channel');
  assert.equal(meta.lengthSeconds, 1543);
  assert.equal(meta.thumbnailURL, SAMPLE.thumbnailURL);
  const pr = page.window.ytInitialPlayerResponse;
  assert.equal(pr.videoDetails.lengthSeconds, '1543');
  assert.equal(pr.videoDetails.channelId, SAMPLE.channel.channelId);
  assert.equal(session.metadata && session.metadata.title, SAMPLE.title, 'lock screen title');
  assertClean(page);
});

test(`watch.js › ${FIXTURE} › layout command page/video applies its classes`, async (t) => {
  const { page, document } = await offlinePage(t);
  const html = document.documentElement;
  assert.ok(html.classList.contains('ytadless-watch-view'));
  assert.deepEqual(await page.cmd('layout', { mode: 'video' }), { ok: true, mode: 'video' });
  assert.ok(html.classList.contains('ytadless-layout-video'));
  assert.deepEqual(await page.cmd('layout', { mode: 'page' }), { ok: true, mode: 'page' });
  assert.ok(!html.classList.contains('ytadless-layout-video'));
  assert.ok(html.classList.contains('ytadless-watch-view'));
  for (const command of ['pause', 'play']) {
    assert.deepEqual(await page.cmd(command), { ok: true }, `${command} finds the offline <video>`);
  }
  assertClean(page);
});

test('watch.js › details not saved (savedAt "") › note instead of comments', async (t) => {
  const minimal = { version: 1, videoId: ID, title: 'Only the title', channel: { name: 'Some Author', isVerified: false },
    description: { text: '', links: [] }, comments: [], images: {}, savedAt: '' };
  const { page, document } = await offlinePage(t, { details: minimal });
  assert.equal(document.querySelector('.yto-title').textContent, 'Only the title');
  assert.equal(document.querySelector('.yto-not-saved').textContent, "Comments weren't saved with this download.");
  assert.equal(document.querySelectorAll('.yto-comment').length, 0);
  assert.equal(document.querySelector('#yto-description'), null);
  assert.equal(document.querySelector('.yto-channel-name').textContent, 'Some Author');
  assert.equal(document.querySelector('.yto-channel-row .yto-avatar-placeholder').textContent, 'S');
  assert.equal(document.querySelector('.yto-badge-saved'), null, 'no saved date');
  assert.ok(document.querySelector('#yto-downloaded-badge'));
  assert.equal(page.posted('videoMeta').at(-1).title, 'Only the title');
  assertClean(page);
});

test('watch.js › details fetch fails › badge and a note, nothing throws', async (t) => {
  const { page, document } = await offlinePage(t, { status: 404, details: '' });
  assert.ok(document.querySelector('#yto-downloaded-badge'));
  assert.equal(document.querySelector('.yto-title').textContent, 'Downloaded video');
  assert.match(document.querySelector('.yto-note').textContent, /couldn't be loaded/);
  assertClean(page);
});

test('watch.js › without the injected scripts › still renders and never throws', async (t) => {
  const { page, document } = await offlinePage(t, { scripts: 'none' });
  assert.equal(page.window[NAMESPACE], undefined);
  assert.equal(document.querySelectorAll('#yto-comments > .yto-comment').length, 2);
  assert.equal(page.pageErrors.length, 0);
});

// Real-shaped data: WatchDetailsParser's output for the committed /next fixtures
// (Core/Tests/YTCoreTests/WatchDetailsSeamTests.swift keeps this vector in step with the parser).
const REAL_FIXTURE = '2026-12-15-assembled-rfscVS0vtbw.json';
const REAL = readJSON(PATHS.vectors, 'watch-details', REAL_FIXTURE);

test(`watch.js › ${REAL_FIXTURE} › renders parser output: every comment, its links and replies, images mapped or placeholders`, async (t) => {
  const real = { ...REAL, videoId: ID };   // the page's URL id
  const { page, document } = await offlinePage(t, { details: real });
  assert.equal(document.querySelector('.yto-title').textContent, REAL.title);
  assert.equal(document.querySelector('#yto-description .yto-description-text').textContent, REAL.description.text);
  const descLinks = document.querySelectorAll('#yto-description .yto-description-text a');
  assert.equal(descLinks.length, REAL.description.links.length, 'one anchor per description link');
  for (const [i, link] of REAL.description.links.entries()) {
    assert.equal(descLinks[i].textContent, REAL.description.text.slice(link.start, link.start + link.length));
  }
  const nodes = document.querySelectorAll('#yto-comments > .yto-comment');
  assert.equal(nodes.length, REAL.comments.length, 'every saved comment');
  for (const [i, c] of REAL.comments.entries()) {
    const node = nodes[i];
    assert.equal(node.querySelector('.yto-comment-text').textContent, c.text, `comment ${c.id} text`);
    const replyNodes = node.querySelectorAll('.yto-replies .yto-comment');
    assert.equal(replyNodes.length, c.replies.length, `comment ${c.id} replies`);
    for (const [j, r] of c.replies.entries()) {
      assert.equal(replyNodes[j].querySelector('.yto-comment-text').textContent, r.text, `reply ${r.id} text`);
    }
  }
  assert.ok(REAL.comments.some((c) => c.replies.length > 0), 'the vector has replies');
  const imgs = [...document.querySelectorAll('img')].map((i) => i.getAttribute('src'));
  assert.ok(imgs.every((src) => src.startsWith('/_offline/image?v=')), 'only saved images load, never remote ones');
  assertClean(page);
});
