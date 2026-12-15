// watch.js — owner: Module D (PLAN.md §6.8).
//
// The offline watch page of a downloaded video (offline player, user request 2026-12-15:
// "download videos open up in the normal player … as close to normal as possible … some indicator
// that you are watching a downloaded video"). Loaded by watch.html at
// ytadless-offline://m.youtube.com/watch?v=ID, which Web/OfflineSchemeHandler serves with the MP4,
// the saved details (YTCore WatchDetails, TestVectors/watch-details/sample.json) and images, all
// same-origin. The player webview's manifest scripts are injected here as on m.youtube.com:
//   - the <video> sits in mweb's player DOM, so layout.js (page / video modes, collapsed bar),
//     player-bridge.js (playback, commands, PiP) and background.js find it unchanged;
//   - `window.ytInitialPlayerResponse = {videoDetails}` goes through hooks.js's trap, which emits
//     `playerResponse`: player-bridge.js posts videoMeta (native title, history) and
//     media-session.js fills the lock screen.
// Then the page is drawn like mweb's: a "Downloaded" badge, title, views, channel, likes, the
// description (timestamps seek, URLs are normal links that router.js routes), and the saved
// comments with their saved replies. `savedAt === ""` means the details weren't saved (the
// handler synthesized them from the Downloads list): a note stands in for the comments.
// Data only ever reaches the DOM through textContent / attributes, never as markup. Works without
// window.__ytadless too (it then logs to the console only) and never throws into the page.
(() => {
  'use strict';

  const SOURCE = 'watch.js';
  // Everything about the page's URLs and mweb's look lives here (OfflineVideo.swift, 2026-12-15;
  // mweb watch page strings from the 2026-11 captures).
  const CONFIG = Object.freeze({
    DETAILS_PATH: '/_offline/details',
    MEDIA_PATH: '/_offline/media',
    IMAGE_PATH: '/_offline/image',
    VIDEO_ID: /^[A-Za-z0-9_-]{11}$/,        // = OfflineVideo.isVideoId
    TITLE_SUFFIX: ' - YouTube',               // mweb's document.title
    DEFAULT_TITLE: 'Downloaded video',
    // Links on the page point at the real site, so router.js sends them to browse.
    SITE_ORIGIN: 'https://m.youtube.com',
    LINK_PROTOCOLS: ['http:', 'https:'],
    VIDEO: '#movie_player video.html5-main-video',
    MOVIE_PLAYER: '#movie_player',
    PAGE: '#yto-page',
    // HTMLMediaElement error codes (MediaError).
    MEDIA_ERRORS: { 1: 'MEDIA_ERR_ABORTED', 2: 'MEDIA_ERR_NETWORK', 3: 'MEDIA_ERR_DECODE', 4: 'MEDIA_ERR_SRC_NOT_SUPPORTED' },
    BADGE_TEXT: 'Downloaded · playing from this iPhone',
    NOT_SAVED_NOTE: "Comments weren't saved with this download.",
    NO_COMMENTS_NOTE: 'No comments were saved with this download.',
    LOAD_FAILED_NOTE: "This download's details couldn't be loaded.",
    MORE: '...more',
    SHOW_LESS: 'Show less',
    THUMBNAIL: { width: 480, height: 360 },   // i.ytimg.com hqdefault
    SVG_NS: 'http://www.w3.org/2000/svg',
    // 24×24 paths: a download arrow over a base line (badge), and mweb's verified check.
    ICON_DOWNLOADED: 'M17 18v1H6v-1h11zm-.5-6.6-.7-.7-3.8 3.7V4h-1v10.4l-3.8-3.8-.7.7 5 5 5-4.9z',
    ICON_VERIFIED: 'M12 2C6.5 2 2 6.5 2 12s4.5 10 10 10 10-4.5 10-10S17.5 2 12 2zM9.8 17.3l-4.2-4.1L7 11.8l2.8 2.7L17 7.4l1.4 1.4-8.6 8.5z',
  });

  const ns = window.__ytadless || null;

  function log(level, ...args) {
    try {
      if (ns && typeof ns.log === 'function') ns.log(level, SOURCE, ...args);
      else if (level === 'warn' || level === 'error') console.warn(SOURCE, ...args);
    } catch (_) { /* never throw into the page */ }
  }

  function guard(fn) {
    if (ns && typeof ns.guard === 'function') return ns.guard(SOURCE, fn);
    try {
      const result = fn();
      if (result && typeof result.then === 'function') result.then(undefined, (e) => log('error', e));
      return result;
    } catch (e) {
      log('error', e);
      return undefined;
    }
  }

  guard(() => {
    const str = (v) => (typeof v === 'string' ? v : '');
    const params = new URLSearchParams(location.search);
    const videoId = params.get('v');
    if (location.pathname !== '/watch' || !videoId || !CONFIG.VIDEO_ID.test(videoId)) {
      log('warn', 'not an offline watch URL:', String(location.href));
      return;
    }
    // One line that answers the custom scheme's device questions (origin, secure context, Now Playing).
    log('info', 'offline page', videoId, 'origin=' + String(location.origin), 'secure=' + String(window.isSecureContext === true),
      'mediaSession=' + String(Boolean(navigator.mediaSession)));

    // ── video ───────────────────────────────────────────────────────────────────────────────

    const video = document.querySelector(CONFIG.VIDEO);
    const player = document.querySelector(CONFIG.MOVIE_PLAYER);

    function play() {
      if (!video) return;
      try {
        const result = video.play();
        if (result && typeof result.then === 'function') {
          result.then(undefined, (e) => log('info', 'play() refused:', e && e.name));
        }
      } catch (e) {
        log('info', 'play() threw:', e && e.name);
      }
    }

    if (video) {
      video.addEventListener('error', () => guard(() => {
        const error = video.error;
        const code = error ? error.code : 0;
        log('error', 'video error', code, CONFIG.MEDIA_ERRORS[code] || 'unknown', error && error.message ? error.message : '');
      }));
      video.addEventListener('loadedmetadata', () => guard(() => {
        log('info', 'video loaded', Math.round(Number(video.duration) || 0) + ' s',
          (video.videoWidth || 0) + 'x' + (video.videoHeight || 0));
      }));
      video.setAttribute('src', CONFIG.MEDIA_PATH + '?v=' + encodeURIComponent(videoId));
      play();
    } else {
      log('error', 'no <video> in watch.html');
    }

    // layout.js's collapsed bar prefers the YouTube player API on #movie_player.
    if (player && video) {
      player.playVideo = () => guard(play);
      player.pauseVideo = () => guard(() => video.pause());
      player.seekTo = (seconds) => guard(() => seek(seconds, false));
      player.getVideoData = () => ({ video_id: videoId });
    }

    function seek(seconds, andPlay) {
      if (!video) return;
      const to = Number(seconds);
      if (!Number.isFinite(to) || to < 0) return;
      video.currentTime = to;
      if (andPlay && video.paused) play();
    }

    // ── helpers ─────────────────────────────────────────────────────────────────────────────

    function el(tag, className, text) {
      const node = document.createElement(tag);
      if (className) node.className = className;
      if (text !== undefined && text !== null) node.textContent = String(text);
      return node;
    }

    function icon(path, className) {
      const svg = document.createElementNS(CONFIG.SVG_NS, 'svg');
      svg.setAttribute('viewBox', '0 0 24 24');
      svg.setAttribute('aria-hidden', 'true');
      if (className) svg.setAttribute('class', className);
      const p = document.createElementNS(CONFIG.SVG_NS, 'path');
      p.setAttribute('d', path);
      svg.appendChild(p);
      return svg;
    }

    function safeURL(text) {
      try {
        const url = new URL(String(text));
        return CONFIG.LINK_PROTOCOLS.includes(url.protocol) ? url.href : null;
      } catch (_) {
        return null;
      }
    }

    function siteURL(path) {
      const p = str(path);
      return p.startsWith('/') && !p.startsWith('//') ? safeURL(CONFIG.SITE_ORIGIN + p) : null;
    }

    function channelURL(handle, channelId) {
      const h = str(handle);
      if (/^@[^\s/?#]+$/.test(h)) return siteURL('/' + encodeURI(h));
      const id = str(channelId);
      return /^[A-Za-z0-9_-]+$/.test(id) ? siteURL('/channel/' + id) : null;
    }

    /** A saved image's local URL, or null when the remote URL wasn't saved. */
    function imageURL(details, remote) {
      const name = remote && details.images && typeof details.images === 'object'
        && Object.prototype.hasOwnProperty.call(details.images, remote) ? details.images[remote] : null;
      if (typeof name !== 'string' || name === '') return null;
      return CONFIG.IMAGE_PATH + '?v=' + encodeURIComponent(videoId) + '&name=' + encodeURIComponent(name);
    }

    function avatar(details, remote, name, small) {
      const src = imageURL(details, str(remote));
      const size = small ? ' yto-avatar-small' : '';
      if (src) {
        const img = el('img', 'yto-avatar' + size);
        img.setAttribute('src', src);
        img.setAttribute('alt', '');
        img.setAttribute('loading', 'lazy');
        return img;
      }
      const letter = str(name).replace(/^@/, '').trim().charAt(0) || '?';
      const placeholder = el('span', 'yto-avatar yto-avatar-placeholder' + size, letter);
      placeholder.setAttribute('aria-hidden', 'true');
      return placeholder;
    }

    /**
     * Text with YouTube's tappable spans (WatchDetails.Link: UTF-16 start/length, like JS strings).
     * A timestamp seeks the video (no href, so router.js leaves it alone); a URL is a normal link.
     */
    function richText(text, links) {
      const fragment = document.createDocumentFragment();
      const source = str(text);
      const spans = (Array.isArray(links) ? links : [])
        .filter((l) => l && Number.isInteger(l.start) && Number.isInteger(l.length) && l.start >= 0 && l.length > 0
          && l.start + l.length <= source.length)
        .sort((a, b) => a.start - b.start);
      let at = 0;
      for (const link of spans) {
        if (link.start < at) continue;  // overlapping span: keep the first
        const label = source.slice(link.start, link.start + link.length);
        let node = null;
        if (Number.isFinite(link.seconds) && link.seconds >= 0) {
          node = el('a', 'yto-timestamp', label);
          node.setAttribute('role', 'link');
          node.setAttribute('tabindex', '0');
          node.dataset.seconds = String(link.seconds);
          const seconds = link.seconds;
          node.addEventListener('click', (e) => guard(() => {
            e.preventDefault();
            e.stopPropagation();
            seek(seconds, true);
          }));
        } else {
          const href = safeURL(link.url);
          if (href) {
            node = el('a', 'yto-link', label);
            node.setAttribute('href', href);
          }
        }
        if (!node) continue;
        if (link.start > at) fragment.appendChild(document.createTextNode(source.slice(at, link.start)));
        fragment.appendChild(node);
        at = link.start + link.length;
      }
      if (at < source.length) fragment.appendChild(document.createTextNode(source.slice(at)));
      return fragment;
    }

    function savedDate(savedAt) {
      const date = new Date(str(savedAt));
      if (Number.isNaN(date.getTime())) return '';
      try {
        return date.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' });
      } catch (_) {
        return date.toISOString().slice(0, 10);
      }
    }

    function plural(count, one, many) {
      return String(count) + ' ' + (String(count) === '1' ? one : many);
    }

    // ── page parts ──────────────────────────────────────────────────────────────────────────

    function badge(details) {
      const node = el('div', 'yto-badge');
      node.id = 'yto-downloaded-badge';
      node.setAttribute('role', 'status');
      node.appendChild(icon(CONFIG.ICON_DOWNLOADED));
      node.appendChild(el('span', 'yto-badge-text', CONFIG.BADGE_TEXT));
      const date = details ? savedDate(details.savedAt) : '';
      if (date) node.appendChild(el('span', 'yto-badge-saved', '· saved ' + date));
      return node;
    }

    function metaLine(details) {
      const parts = [str(details.shortViewCountText) || str(details.viewCountText), str(details.relativeDateText) || str(details.dateText)]
        .filter((s) => s !== '');
      const node = el('div', 'yto-meta');
      node.id = 'yto-meta';
      node.appendChild(document.createTextNode(parts.join(' · ')));
      return node;
    }

    function channelRow(details) {
      const channel = details.channel && typeof details.channel === 'object' ? details.channel : {};
      const href = siteURL(channel.path) || channelURL('', channel.channelId);
      const row = el(href ? 'a' : 'div', 'yto-channel-row');
      if (href) row.setAttribute('href', href);
      row.appendChild(avatar(details, channel.avatarURL, channel.name, false));
      const text = el('div', 'yto-channel-text');
      const name = el('span', 'yto-channel-name', str(channel.name));
      if (channel.isVerified === true) name.appendChild(icon(CONFIG.ICON_VERIFIED, 'yto-verified'));
      text.appendChild(name);
      if (str(channel.subscriberCountText)) text.appendChild(el('span', 'yto-subscribers', channel.subscriberCountText));
      row.appendChild(text);
      return row;
    }

    function actions(details) {
      const row = el('div', 'yto-actions');
      const likes = str(details.likeCountText);
      row.appendChild(el('span', 'yto-pill yto-likes', '👍 ' + (likes || 'Like')));
      return row;
    }

    function description(details, meta) {
      const desc = details.description && typeof details.description === 'object' ? details.description : {};
      const text = str(desc.text);
      const box = el('div', 'yto-description yto-collapsed');
      box.id = 'yto-description';
      const head = [str(details.viewCountText), str(details.dateText)].filter((s) => s !== '').join('  ');
      if (head) box.appendChild(el('div', 'yto-description-head', head));
      const body = el('div', 'yto-description-text');
      body.appendChild(richText(text, desc.links));
      box.appendChild(body);
      const toggle = el('a', 'yto-description-toggle', CONFIG.MORE);
      toggle.setAttribute('role', 'button');
      box.appendChild(toggle);

      const setExpanded = (expanded) => {
        box.classList.toggle('yto-collapsed', !expanded);
        toggle.textContent = expanded ? CONFIG.SHOW_LESS : CONFIG.MORE;
      };
      box.addEventListener('click', (e) => guard(() => {
        if (e.target instanceof Element && e.target.closest('a') && e.target.closest('a') !== toggle) return;
        setExpanded(box.classList.contains('yto-collapsed'));
      }));
      meta.appendChild(el('span', 'yto-meta-more', CONFIG.MORE));
      meta.addEventListener('click', () => guard(() => {
        setExpanded(true);
        if (typeof box.scrollIntoView === 'function') box.scrollIntoView({ block: 'nearest' });
      }));
      return text === '' && !head ? null : box;
    }

    function comment(details, c, isReply) {
      const node = el('div', 'yto-comment' + (isReply ? ' yto-reply' : ''));
      node.appendChild(avatar(details, c.authorAvatarURL, c.author, isReply));
      const body = el('div', 'yto-comment-body');
      if (str(c.pinnedText)) body.appendChild(el('div', 'yto-pinned', '📌 ' + c.pinnedText));

      const header = el('div', 'yto-comment-header');
      const href = channelURL(c.author, c.authorChannelId);
      const author = el(href ? 'a' : 'span', 'yto-author' + (c.isCreator === true ? ' yto-creator' : ''), str(c.author));
      if (href) author.setAttribute('href', href);
      header.appendChild(author);
      if (c.isVerified === true) header.appendChild(icon(CONFIG.ICON_VERIFIED, 'yto-verified'));
      if (str(c.publishedTime)) header.appendChild(document.createTextNode(' · ' + c.publishedTime));
      body.appendChild(header);

      const text = el('div', 'yto-comment-text');
      text.appendChild(richText(c.text, c.links));
      body.appendChild(text);

      const toolbar = el('div', 'yto-comment-toolbar');
      toolbar.appendChild(el('span', 'yto-comment-likes', '👍 ' + str(c.likeCountText)));
      if (str(c.heartText)) toolbar.appendChild(el('span', 'yto-heart', c.heartText));
      body.appendChild(toolbar);

      if (!isReply) {
        const replies = Array.isArray(c.replies) ? c.replies.filter((r) => r && typeof r === 'object') : [];
        const total = str(c.replyCountText);
        if (replies.length > 0 || total) {
          const shown = total ? plural(total, 'reply', 'replies') : plural(replies.length, 'reply', 'replies');
          const savedNote = total && total !== String(replies.length)
            ? ' · ' + (replies.length === 0 ? 'none saved' : replies.length + ' saved')
            : '';
          const toggle = el('button', 'yto-replies-toggle', shown + savedNote);
          toggle.type = 'button';
          toggle.setAttribute('aria-expanded', 'false');
          body.appendChild(toggle);
          if (replies.length === 0) {
            toggle.disabled = true;
          } else {
            const list = el('div', 'yto-replies');
            list.hidden = true;
            for (const reply of replies) list.appendChild(comment(details, reply, true));
            body.appendChild(list);
            toggle.addEventListener('click', () => guard(() => {
              list.hidden = !list.hidden;
              toggle.setAttribute('aria-expanded', String(!list.hidden));
            }));
          }
        }
      }
      node.appendChild(body);
      return node;
    }

    function comments(details) {
      const section = el('section', 'yto-comments');
      section.id = 'yto-comments';
      const header = el('div', 'yto-section-header', 'Comments');
      if (str(details.commentCountText)) header.appendChild(el('span', 'yto-count', details.commentCountText));
      section.appendChild(header);
      const list = Array.isArray(details.comments) ? details.comments.filter((c) => c && typeof c === 'object') : [];
      if (details.savedAt === '') {
        section.appendChild(el('div', 'yto-note yto-not-saved', CONFIG.NOT_SAVED_NOTE));
      } else if (list.length === 0) {
        section.appendChild(el('div', 'yto-note', CONFIG.NO_COMMENTS_NOTE));
      } else {
        for (const c of list) section.appendChild(comment(details, c, false));
      }
      return section;
    }

    // ── player response (hooks.js → player-bridge.js, media-session.js) ───────────────────────

    function publishPlayerResponse(details, title) {
      const remote = safeURL(details.thumbnailURL) || 'https://i.ytimg.com/vi/' + videoId + '/hqdefault.jpg';
      const length = Number(details.lengthSeconds);
      const channel = details.channel && typeof details.channel === 'object' ? details.channel : {};
      window.ytInitialPlayerResponse = {
        videoDetails: {
          videoId,
          title,
          author: str(channel.name),
          channelId: str(channel.channelId),
          lengthSeconds: String(Number.isFinite(length) && length > 0 ? Math.round(length) : 0),
          thumbnail: { thumbnails: [{ url: remote, width: CONFIG.THUMBNAIL.width, height: CONFIG.THUMBNAIL.height }] },
          isLiveContent: false,
        },
      };
    }

    // ── render ──────────────────────────────────────────────────────────────────────────────

    const page = document.querySelector(CONFIG.PAGE);

    function render(details) {
      if (!page) return;
      const title = str(details.title) || CONFIG.DEFAULT_TITLE;
      document.title = title + CONFIG.TITLE_SUFFIX;
      const poster = imageURL(details, str(details.thumbnailURL));
      if (video && poster) video.setAttribute('poster', poster);

      const nodes = [badge(details), el('h1', 'yto-title', title)];
      const meta = metaLine(details);
      nodes.push(meta, channelRow(details), actions(details));
      const desc = description(details, meta);
      if (desc) nodes.push(desc);
      nodes.push(comments(details));
      page.replaceChildren(...nodes);
      page.removeAttribute('aria-busy');
      publishPlayerResponse(details, title);
      log('info', 'rendered', videoId, details.savedAt === '' ? '(details not saved)' : '(saved ' + str(details.savedAt) + ')',
        (Array.isArray(details.comments) ? details.comments.length : 0) + ' comments');
    }

    function renderFailure(reason) {
      log('warn', 'details unavailable:', reason);
      if (!page) return;
      document.title = CONFIG.DEFAULT_TITLE + CONFIG.TITLE_SUFFIX;
      page.replaceChildren(badge(null), el('h1', 'yto-title', CONFIG.DEFAULT_TITLE), el('div', 'yto-note', CONFIG.LOAD_FAILED_NOTE));
      page.removeAttribute('aria-busy');
    }

    if (page) page.appendChild(badge(null));  // the indicator shows before the details arrive

    const detailsURL = CONFIG.DETAILS_PATH + '?v=' + encodeURIComponent(videoId);
    return Promise.resolve()
      .then(() => fetch(detailsURL, { cache: 'no-store' }))
      .then((response) => {
        if (!response.ok) throw new Error('HTTP ' + response.status);
        return response.json();
      })
      .then((details) => {
        if (!details || typeof details !== 'object' || details.videoId !== videoId) throw new Error('details for another video');
        return details;
      })
      .then((details) => guard(() => render(details)),
        (error) => guard(() => renderFailure(String(error && error.message ? error.message : error))));
  });
})();
