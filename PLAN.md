# YTadless: Plan

Status (2026-11-11): Phase 0 implemented (contracts, bridge, harness, minimal app); `swift test`,
`npm test` and `xtool dev build` are green. The `phase0` tag waits for the device check in §8 step 8.
Read CLAUDE.md first; it holds the conventions and the decisions this plan relies on (D1, D2, …
below refer to CLAUDE.md §Decisions).

## 1. What we're building

A personal, never-distributed iOS app: a native SwiftUI shell around **m.youtube.com** running in
WKWebView. YouTube's own player plays the video. The app adds:

1. **Ad-free playback and browsing.** Three layers: a WKContentRuleList (network blocking plus
   static element hiding), document-start scripts that strip ad fields from player and feed data,
   and cosmetic hiding of promoted tiles and shelves.
2. **Watch while browsing.** Two WKWebViews, `browse` and `player`, share one data store (one
   login). Tapping a video in `browse` opens it in `player`. The player can be expanded, docked at
   the top, or a draggable mini-player.
3. **Background audio.** Playback continues when the app is backgrounded or the screen is locked.
4. **Picture-in-picture** over other apps, and **lock-screen / Control Center** controls showing
   title, duration, play/pause and seek.

Non-goals: a general-purpose browser, a native YouTube client (no innertube playback of our own),
downloads, distribution, iPad-specific UI.

## 2. Findings that shape the design

| # | Finding | Consequence | Verified how |
|---|---------|-------------|--------------|
| F1 | `xtool.yml` `infoPath:` names a partial Info.plist that xtool **merges over its defaults; our keys win**. xtool's defaults allow **portrait only** on iPhone. | `Config/Info.plist` holds `UIBackgroundModes: [audio]`, the landscape orientations, and (in Phase 0) the file-sharing keys. | xtool source (`PackLib/Planner.swift`), plus the scaffold's built `Info.plist` |
| F2 | xtool walks SwiftPM dependencies and copies each resource bundle (`<Package>_<Target>.bundle`) into the `.app`. `Bundle.module` resolves it through `Bundle.main.resourceURL`. Local path packages work. | Scripts and rules ship as resources of a `YTAssets` target in the Core package. | Test project built with `xtool dev build`. Bundle present in `.app`; accessor inspected |
| F3 | `swift test` builds **every** target in a package. An iOS target that imports SwiftUI fails on Linux (`no such module 'SwiftUI'`). | Pure logic lives in a **separate local package** `Core/` (D3). `swift test --package-path Core` passed on Linux, including `Bundle.module` resource loading. | Ran both in the scratchpad |
| F4 | Toolchain: Swift 6.4.2, xtool 1.24.0, iOS SDK **27.1**, device iOS 27.2. | Deployment target `iOS 26.0` (D18). | `xtool sdk status`, SDKSettings.json |
| F5 | Node was not installed in WSL. | Installed 2026-11-11 with fnm: Node 26.13.1 LTS, npm 11.20. jsdom 31.0.0 is pinned in `js/package.json`. | `which node` |
| F6 | uBO's m.youtube.com rules: `set ytInitialPlayerResponse.{adPlacements,playerAds,adSlots}`; `json-prune playerResponse.adPlacements … adSlots`; `json-prune-fetch-response` on `/player`, `/get_watch`, `resolve_url` (`endpoint.watchEndpoint.unserializedPrefetchData.playerResponse.*`); Shorts `entries.[-].command.reelWatchEndpoint.adClientParams.isAd` on `reel_watch_sequence`; `json-edit-fetch-response ..itemSectionRenderer.contents.*[?.adSlotRenderer]` on `/get_watch`. mweb routes watch-page navigations through **`/youtubei/v1/get_watch`**, which returns an array (`[].playerResponse…`). | These rules are the starting point for layer 2. The JSON path engine speaks uBO's `json-prune` dialect so upstream fixes port line by line (D8). | `uAssets/filters/filters.txt`, `quick-fixes.txt` |
| F7 | EasyList's m.youtube.com cosmetic rules: `ytm-companion-slot[data-content-type] > ytm-companion-ad-renderer`, `ytm-rich-item-renderer > ad-slot-renderer`, `lazy-list > ad-slot-renderer`. | Starting content for `rules/cosmetic.txt`. | `easylist_specific_hide.txt` |
| F8 | WKContentRuleList: actions `block`, `block-cookies`, `css-display-none`, `ignore-previous-rules`, `make-https`. **At most one condition per trigger** (`if-domain`/`unless-domain`/`if-top-url`/`unless-top-url`). Domains must be lowercase ASCII. The regex subset has no `\|` and no `{n}`. **A `css-display-none` rule with an invalid selector is silently skipped.** | The Swift RuleCompiler validates rules itself, and unsupported or invalid syntax fails the tests (D9). | WebKit `ContentExtensionParser.cpp`, `ContentExtensionError.cpp` |
| F9 | When an app with an inline video goes to the background, WebKit **pauses the video first, then fires `visibilitychange`**. Calling `play()` resumes audio in the background (given `UIBackgroundModes: audio` and a `.playback` session). Brave iOS's `MediaBackgroundingScript` relies on this: it spoofs `visibilityState`, tracks pauses that page code initiated, and re-plays system pauses. | `background.js` follows the same approach, plus intent tracking (D12). | Apple forums thread 819235 (DTS answer); Brave source |
| F10 | YouTube (Jan–Feb 2026) made background play **Premium-only in mobile browsers**: playback stops seconds after the screen goes dark. Brave's `brave-video-bg-play` scriptlet counters it with visibility spoofing, `_lact` refresh, `mediaSession` handler wrapping, and pause→replay. | Background play is the **highest-risk feature**. All of its countermeasures live in one file. | 9to5Google 2026-02-02; `brave/adblock-resources` |
| F11 | **Automatic PiP from inline WKWebView playback is not possible.** Apple DTS: PiP must come from a user-initiated action. `autopictureinpicture` works only when leaving *fullscreen*. Swipe-home from WebKit's fullscreen video does enter PiP. | PiP comes from a button tap, or from fullscreen video plus swipe home (D13). | Apple forums thread 819235 |
| F12 | **WebKit publishes Now Playing itself** for WKWebView media, and overrides the app's own `MPNowPlayingInfoCenter`/`MPRemoteCommandCenter` settings. WebKit supports `navigator.mediaSession` (metadata, `setPositionState`, action handlers). | Recommended: drive lock-screen controls from JS through Media Session. Native MP* is the fallback (D11, **needs your approval**; it changes the original spec). | Apple forums (WKWebView overriding Now Playing; hiding WKWebView lock-screen controls); WebKit bugs about Now Playing SPI |
| F13 | iOS lets only one video-with-audio media session play at a time. | The browse view must never play media (D14). | WebKit `MediaSessionManagerIOS` restrictions |
| F14 | No Mac means no Safari Web Inspector. | The app must be its own debugger: JS console and errors forwarded to an in-app log, plus an on-device capture of the DOM and original responses for fixtures (D19). | — |

## 3. Architecture

```
┌──────────────────────────── App target  Sources/YTadless  (iOS only) ──────────────────────────┐
│ RootView[P0] ── PlayerLayoutView[C] ── WebViewContainer(browse)   WebViewContainer(player)        │
│                    │ reads/writes presentation      ▲ hosts long-lived WKWebViews (never re-parented)│
│              PlayerSession[P0] (@Observable: request, presentation, PlaybackState)                │
│                ▲                         ▲                                                        │
│  MediaCoordinator[D]               WebViewStore[B] owns both WKWebViews (shared data store):      │
│   AVAudioSession, lifecycle,        configuration · user scripts from manifest · content rules ·  │
│   interruptions → JS commands       message handler → BridgeEventHub[P0] · Router · JS commands    │
└────────────────────────────────┬───────────────────────────────────────────▲─────────────────────┘
          JSCommand ─ callAsyncJavaScript (page world)        BridgeMessage ─ webkit.messageHandlers.ytadless
                                 ▼                                           │
┌─────────── page world of each WKWebView  (Core/Sources/YTAssets/scripts, order from manifest.json) ┐
│ config prelude → bridge.js[P0] → debug.js[B] → hooks.js · player-ads.js · feed-ads.js[A] →          │
│ router.js[B] → player-bridge.js[P0→D] · background.js · media-session.js[D] → layout.js[C]          │
└─────────────────────────────────────────────────────────────────────────────────────────────────────┘
  + WKContentRuleList compiled at launch from rules/network.txt + rules/cosmetic.txt [A], applied by [B]

Core package (pure Swift, Linux-testable): YTCore = Router · Bridge types · PlaybackState ·
PlayerPresentation · RuleCompiler · ScriptManifest/ScriptConfig;  YTAssets = scripts/, rules/, manifest.json
```

[P0] = written in Phase 0. [A]–[D] = module that owns it.

## 4. Repository layout and ownership

```
YTadless/
├── CLAUDE.md  PLAN.md
├── Package.swift          P0   app package (iOS); depends on ./Core
├── xtool.yml              P0
├── Config/Info.plist      P0   partial plist merged by xtool
├── Sources/YTadless/
│   ├── App/               P0   YTadlessApp, AppServices (composition root), RootView
│   ├── Shared/            P0   PlayerSession, BridgeEventHub, PlayerControlling, WebViewContainer
│   ├── Web/               B    WebViewStore, configuration, navigation/UI delegates, rule-list loader
│   ├── Debug/             B    DebugEntryView (RootView's overlay slot), log store + viewer, capture/export
│   ├── Player/            C    PlayerLayoutView and everything it uses
│   └── Media/             D    MediaCoordinator, audio session, lifecycle, PiP glue, (fallback) NowPlaying
├── Core/                       SwiftPM package "YTCore". No UIKit/WebKit/AVFoundation.
│   ├── Package.swift      P0
│   ├── Sources/YTCore/
│   │   ├── Bridge/        P0   BridgeMessage, JSCommand, decoding
│   │   ├── Scripts/       P0   ScriptManifest, ScriptConfig (prelude)
│   │   ├── Playback/      P0, then D   PlaybackState reducer; D adds pure policy helpers
│   │   ├── Routing/       P0 types, B logic
│   │   ├── Presentation/  P0 type, C state machine + mini-player geometry
│   │   └── Rules/         P0 API stub, A compiler + validator
│   ├── Sources/YTAssets/  resource target: YTAssets.swift (P0), manifest.json (P0),
│   │   ├── scripts/       bridge.js P0 · debug.js, router.js (+ browse tab state) B · hooks.js, player-ads.js, feed-ads.js A
│   │   │                  player-bridge.js P0→D · background.js, media-session.js D · layout.js C
│   │   └── rules/         network.txt, cosmetic.txt A
│   └── Tests/YTCoreTests/ one file per area: BridgeTests (P0), RoutingTests (B), RulesTests (A), …
├── TestVectors/           cross-language cases read by Swift AND Node tests (routing.json, bridge/*.json)
└── js/                    Node test project. Nothing in here ships.
    ├── package.json       P0   node --test; jsdom is the only devDependency
    ├── test/harness.mjs   P0   simulated page: loads manifest scripts, fake bridge, fake fetch/XHR
    ├── test/<script>.test.mjs  owned by the script's owner
    ├── fixtures/          player/ feed/ html/ dom/ bridge/ next/  (local/ is gitignored: signed-in captures)
    └── tools/             capture.mjs, report.mjs (A)
```

**Ownership rules** (these are what make parallel worktrees safe):

1. A module edits only the paths it owns. Phase-0 files are **frozen** once Phase 0 is merged:
   `Package.swift` (both), `xtool.yml`, `Config/Info.plist`, `App/`, `Shared/`, `Bridge/`,
   `Scripts/`, `manifest.json`, `bridge.js`, `YTAssets.swift`, `js/package.json` (and its
   lockfile), `js/test/harness.mjs`, plus the contract type files inside owner directories:
   `Routing/RoutingTypes.swift`, `Playback/PlaybackTypes.swift`, `Playback/PlaybackState.swift`,
   `Presentation/PlayerPresentation.swift`, and `Rules/RuleTypes.swift`. So are the P0 test files
   `js/test/{smoke,bridge,harness,vectors}.test.mjs`; `js/test/player-bridge.test.mjs` belongs to D
   with its script. P0's Swift test files fall under the add-only rule for `Core/Tests/YTCoreTests/`.
2. "P0 → X" means Phase 0 writes a first version and X owns the file from then on.
3. Shared directories (`TestVectors/`, `js/fixtures/`, `Core/Tests/YTCoreTests/`) are
   **add-only**. Add new files; never modify or delete a file another module created. There are
   two exceptions in `TestVectors/` (§5.8). Module B may *append* cases to `routing.json`, since
   it is the only Phase 1 module that routes, but never edits or deletes existing cases. The
   `bridge/` set is fixed.
4. If a module needs a frozen contract to change, it stops and asks the user rather than editing.
   Phase 0 defines the full contract up front (§5) so this should be rare.

## 5. Interfaces

### 5.1 Script manifest (`Core/Sources/YTAssets/manifest.json`, P0, frozen)

Swift (`ScriptManifest`) and the Node harness both read this file, so the device and the tests
load the same scripts in the same order. All scripts run in the **page** content world (D5).

`manifest.json` lists the **11 files** below (#1–#11; sponsorblock.js added 2026-11-25 with the user's approval). The config prelude (#0) is generated, not
a file, so it is not a manifest entry: both loaders always put it first.
`ScriptManifest.injectionPlan(for:debug:build:load:)` (Swift) and `injectionPlan()` (harness)
build the same list, `[prelude.js, …entries(for: role)]`. Each source gets a
`//# sourceURL=ytadless/<file>` line appended, so device stacks name the file. `problems()`
checks the structure: bridge.js first, unique plain `.js` names, non-empty roles, known owners.

| # | file | roles | injection | frames | owner |
|---|------|-------|-----------|--------|-------|
| 0 | *(generated config prelude, `prelude.js`; not in manifest.json)* | both | start | all | P0 |
| 1 | bridge.js | both | start | all | P0 |
| 2 | debug.js | both | start | all | B |
| 3 | hooks.js | both | start | all | A |
| 4 | player-ads.js | both | start | all | A |
| 5 | feed-ads.js | both | start | all | A |
| 6 | router.js | both | start | main | B |
| 7 | topbar.js | browse | start | main | B (added 2026-11-27: Paste and Debug in mweb's top bar) |
| 8 | player-bridge.js | player | start | main | P0→D |
| 9 | background.js | player | start | main | D |
| 10 | media-session.js | player | start | main | D |
| 11 | sponsorblock.js | player | start | main | D |
| 12 | layout.js | player | end | main | C |

```json
{ "version": 1,
  "scripts": [ { "file": "bridge.js", "roles": ["browse","player"], "injection": "start", "mainFrameOnly": false, "owner": "P0" } ] }
```

`frames: all` maps to `mainFrameOnly: false`. In manifest.json, `owner` is the module that owns
the file *now*, so player-bridge.js says `"D"`.

**The prelude** (`ScriptConfig.prelude(role:debug:build:)`) is the only JS that native code
generates. It defines a placeholder `window.__ytadless = {config}` (non-enumerable, configurable),
which bridge.js replaces with the frozen runtime. Its one data slot is
`{"build":…,"debug":…,"role":…}`, written by `ScriptConfig.jsonString`, which mirrors
`JSON.stringify` exactly. `TestVectors/prelude.json` pins the exact bytes, and both generators are
tested against it.

### 5.2 In-page runtime: `window.__ytadless` (bridge.js, P0)

A non-enumerable, frozen namespace. The name is a single constant in bridge.js and ScriptConfig.

| member | purpose |
|---|---|
| `config` | frozen `{role: 'browse'\|'player', debug: bool, build: string}` from the prelude; `{browse, false, 'unknown'}` if the prelude is missing |
| `post(type, payload) → bool` | `webkit.messageHandlers.ytadless.postMessage({...payload, v:1, type, frame:'main'\|'sub'})`. The payload goes through a JSON round trip with the *original* `JSON` functions (captured before hooks.js wraps them): functions and `undefined` are dropped, NaN/Infinity become `null`, and a cyclic payload becomes `{}`. `v`/`type`/`frame` can't be overridden. Returns false (never throws) when the handler is missing or the post fails |
| `on(evt, fn) → off()` / `emit(evt, ...args) → count` | event bus between scripts in the page. `emit` passes every argument (`playerResponse` has two). Each listener runs inside `guard('on:<evt>')`, so a throwing listener doesn't stop the others |
| `command(name, fn) → bool` | registers the one native→JS handler for `name` (§5.4). `fn(args)` gets the parsed args object and may return a value or a promise. A second registration is refused and reported |
| `cmd(name, argsJSON)` | entry point for native code. Parses `argsJSON` (a non-object becomes `{}`), awaits a promise result, returns the JSON-sanitized result (`undefined` → `null`) or `{error: string}` (`unknown-command: x`, `invalid-args`, or the thrown error as `Name: message`, which is also reported as `scriptError` from `cmd:<name>`). Never throws |
| `log(level, source, ...args)` | posts `log`. Args are joined with spaces (Errors as `Name: message`, objects as JSON). An unknown level becomes `info`. `debug` is dropped unless `config.debug` |
| `guard(source, fn) → fn()` | runs `fn` and returns its result; a throw (→ `undefined`) or a rejected returned promise is posted as `scriptError` (at most 50 per source per document). Every script body runs inside it; wrap callbacks too: `el.addEventListener('x', (e) => ns.guard(SOURCE, () => …))` |
| `hooks` | a **set-once** slot (the namespace itself is frozen): hooks.js (A) assigns `{addPruner({name, urls?, paths?, fn?}), originals}` (`originals` = debug ring buffer of pre-prune responses); a later assignment is refused and reported. Undefined until hooks.js runs, so readers check it |

`window.__ytadless` is non-enumerable, non-writable and non-configurable, and the object is
frozen. If bridge.js runs a second time in the same document, it does nothing.

In-page events:

| event | payload | emitter | listeners |
|---|---|---|---|
| `playerResponse` | `(pr, {source:'initial'\|'fetch'\|'xhr', url})`, after pruning | hooks.js (A) | player-bridge.js, media-session.js |
| `navigation` | `{url}` on every SPA URL change | router.js (B) | player-bridge.js, layout.js |
| `videoElement` | the main `<video>` each time it is (re)attached | player-bridge.js | background.js, media-session.js |
| `userIntent` | `{action:'play'\|'pause'\|'seek', source:'page'\|'native'\|'remote'}` | player-bridge.js, media-session.js | background.js |

### 5.3 JS → native messages (handler name `ytadless`, page world)

Every message carries `v: 1`, `type`, and `frame: 'main' | 'sub'`. Native code logs and ignores
unknown types. Each type has a sample JSON file in `TestVectors/bridge/` that Swift decodes and
the Node tests compare against.

| type | fields | posted by | consumed by |
|---|---|---|---|
| `ready` | `role, url` | bridge.js | B: debug log; re-queries `state` |
| `log` | `level, source, message` | any (debug.js forwards `console.warn/error`) | B: Debug log |
| `scriptError` | `source, message, stack?` | `guard` | B: Debug log + badge |
| `route` | `url, trigger: 'click'\|'history'\|'windowOpen'` | router.js | B → `Router.decide` |
| `pageChanged` | `url, title?` | router.js | B → `PlayerSession` |
| `filterHit` | `rule, count` | hooks.js and the ad scripts | B: Debug counters |
| `videoMeta` | `videoId, title, author, lengthSeconds?, thumbnailURL?, isLive` | player-bridge.js | `PlaybackState` → C, D |
| `playback` | `status, position, duration?, rate, videoId?` | player-bridge.js (~1 Hz while playing, plus on every change) | `PlaybackState` |
| `presentation` | `mode: 'inline'\|'pip'\|'fullscreen'` | player-bridge.js | `PlaybackState`; D (PiP restore → expand) |
| `selectTab` | `tab: 'home'\|'subscriptions'\|'you'` | router.js (browse) | B: `WebViewStore.showTab` (§6.2 "Browse tabs"; added 2026-11-25, user-approved) |
| `fullscreenRequest` | `enter: boolean` | player-bridge.js (instead of WebKit video full screen) | C: `AppFullscreenController` rotates to the expanded landscape layout; enter while landscape = exit (added 2026-11-25, **pending user approval**) |
| `topbarAction` | `action: 'paste'\|'debug'` | topbar.js (browse) | B: `WebViewStore` (paste → `PasteLink.openFromClipboard`; debug → opens the Debug panel) (§6.2 "Top bar buttons"; added 2026-11-27, user-approved) |

**Decoding** (`BridgeMessage.decode`). `isValidJSONObject` runs first, because on Darwin
`JSONSerialization.data` raises an Objective-C exception (a crash) on NaN. The decoder then uses
JSONDecoder with an envelope plus one payload struct per type. It throws `BridgeDecodingError`
for: not an object (`notAnObject`); `v != 1` (`unsupportedVersion`); no `type` (`missingType`);
`frame` not `main`/`sub` (`invalidFrame`); missing or mistyped fields (`invalidFields(type:detail:)`,
for example `lengthSeconds` sent as YouTube's string `"213"`). An unrecognised `type` is not an
error: it becomes `.unknown(type:)`. Optional fields may be absent or `null`. Numbers must be
finite, and `count` must be an integer.

**Vector format** (`TestVectors/bridge/<type>.json`). The set is fixed: one file per message type
plus `unknown.json`, and BridgeTests checks that the set matches. A new message type is a contract
change, so ask the user first. Format:
`{type, description, optional: [field…], enums: {field: [values]}, integers?: [field…], body, minimal?}`.
`body` has every field; `minimal` omits exactly the `optional` ones. Swift decodes both to the
values listed in `BridgeTests.swift`. The harness's `assertMatchesVector(message)` checks
anything a script actually posts: no unknown fields, the required fields present, types as in
`body`, finite numbers, and `enums`/`integers` respected. Every module's tests should run it over
`page.messages`.

### 5.4 Native → JS commands

Native sends commands with
`callAsyncJavaScript("return window.__ytadless ? __ytadless.cmd(name, args) : {error:'no-bridge'}", arguments: ["name": …, "args": <JSON string>], in: nil, contentWorld: .page)`.
Arguments always travel as a JSON string, never interpolated into source.

- `JSCommand.functionBody` is that function body, as a constant. `name` and `argumentsJSON`
  (sorted keys; non-finite numbers become 0) come from the enum. `TestVectors/commands.json`
  lists every command's name, args and handler file, and Swift checks each case against it.
- `JSCommandResult.json(from:)` turns the returned value into `send`'s `String?`: `nil`/`NSNull`
  becomes `nil`, `{error: String}` throws `JSCommandError.rejected(message)`, and anything else
  becomes sorted-key JSON (or throws `invalidResult`).
- `WebViewStore` (B) also has `send(_:to: WebRole)`, for `capture` in the browse view.
- Results are JSON-safe values. Transport commands answer `{ok: true}` (`seek`/`seekBy` add
  `position`), or `{error: 'Error: no-video'}` when there is no video.

| command | args → result | handler (owner) | sent by |
|---|---|---|---|
| `play`, `pause` | — | player-bridge.js (D) | C buttons, D |
| `seek` | `{to}` | player-bridge.js | C, D |
| `seekBy` | `{delta}` | player-bridge.js | C |
| `pip` | `{enter}` | player-bridge.js (D) | C's PiP button, **called inside the tap handler** |
| `state` | → `{meta, playback, presentation}` | player-bridge.js | B on `ready` and on foreground |
| `lifecycle` | `{state:'active'\|'inactive'\|'background'}` | background.js (D) | D |
| `audioInterruption` | `{phase:'began'\|'ended', shouldResume}` | background.js (D) | D |
| `layout` | `{mode:'page'\|'video'}` | layout.js (C) | C |
| `capture` | → `{url, title, html, originals[], counters, log[]}` | debug.js (B) | B Debug menu |
| `sponsorSegments` | `{videoId, segments: [{start, end, category}], autoSkip}` → `{ok: true, count}`; `autoSkip` false = Skip button instead of skipping (missing = true) | sponsorblock.js (D) | D, after each player `videoMeta` and on a settings change (added 2026-11-25, user-approved) |
| `captionTracks` | — → `{videoId: string\|null, tracks: [{baseUrl, languageCode, kind, name}], client: {clientVersion, signatureTimestamp}\|null}` (`baseUrl` absolute; `kind` is `'asr'` for auto-captions, else `''`; `client` is the page's ytcfg `INNERTUBE_CLIENT_VERSION`/`STS` for D's `/youtubei/v1/player` fallback, added 2026-11-25, **pending user approval**) | sponsorblock.js (D) | D's on-device sponsor detection (added 2026-11-25, user-approved) |
| `suggestedSegments` | `{videoId, segments: [{start, end, category}], autoSkip}` → `{ok: true, count}`; shown with a Skip button, or skipped with Undo when `autoSkip` is true (missing = false; `autoSkip` on both added 2026-11-25, user-approved) | sponsorblock.js (D) | D's on-device sponsor detection (added 2026-11-25, user-approved) |

Both segment commands also take an optional `hideMarkersInFullscreen: true` (added 2026-11-25,
**pending user approval**): Settings › Hide segment marks in full screen. Native sends it only when
the setting is on (missing = false) and re-sends on a change; the latest command's value wins.
sponsorblock.js then hides its seek-bar marks (not the Skip/Undo toast) while layout.js's video-mode
class is on `<html>` in a landscape viewport, i.e. the app's own full screen.

### 5.5 Swift contracts (Phase 0 writes every signature; owners fill in bodies)

Every public struct has an explicit `public init` with defaults for its optional fields, so the
app target (and C's debug "Open test video") can build values. The value enums are
`CaseIterable`. Files marked *frozen* are P0 contracts; Router.swift, ContentRules.swift and
PresentationGeometry.swift are stubs their owners rewrite.

```swift
// ── Core/Sources/YTCore (public, Sendable, Linux-clean) ─────────────────────────────
public enum WebRole: String, Codable, CaseIterable, Sendable { case browse, player }        // Bridge/BridgeMessage.swift

// Routing — types P0 (Routing/RoutingTypes.swift, frozen), logic B (Routing/Router.swift)
public struct VideoRequest: Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case video, short, live }
    public var id: String; public var kind: Kind
    public var startSeconds: Int?; public var playlistID: String?; public var playlistIndex: Int?
    public var watchURL: URL                       // canonical form: §6.2
    public init(id:kind:startSeconds: = nil, playlistID: = nil, playlistIndex: = nil, watchURL:)
}
public enum LinkKind: Equatable, Sendable { case video(VideoRequest), youtubePage(URL), signIn(URL), external(URL), ignore }
public enum NavigationTrigger: String, Codable, CaseIterable, Sendable { case click, history, windowOpen, location, initial }
public enum RouteDecision: Equatable, Sendable { case allow, openInPlayer(VideoRequest), openInBrowse(URL), openExternally(URL), cancel }
public enum Router {                               // P0 stub: identity / .ignore / .allow
    public static func normalize(_ url: URL) -> URL    // www./music./bare → m., http → https, youtu.be → watch
    public static func classify(_ url: URL) -> LinkKind
    public static func decide(_ url: URL, role: WebRole, trigger: NavigationTrigger) -> RouteDecision
}

// Bridge — P0, frozen (Bridge/)
public enum LogLevel: String, Codable, CaseIterable, Sendable { case debug, info, warn, error }
public enum BridgeMessage: Equatable, Sendable {
    case ready(role: WebRole, url: String)
    case log(level: LogLevel, source: String, message: String)
    case scriptError(source: String, message: String, stack: String?)
    case route(url: String, trigger: NavigationTrigger)
    case pageChanged(url: String, title: String?)
    case filterHit(rule: String, count: Int)
    case videoMeta(VideoMeta)
    case playback(PlaybackSnapshot)
    case presentation(MediaPresentation)
    case unknown(type: String)
    public var type: String { get }                // the wire type
    public static let protocolVersion = 1
    /// `body` is WKScriptMessage.body (an NSDictionary bridged to Any). See §5.3 "Decoding".
    public static func decode(_ body: Any) throws -> (message: BridgeMessage, isMainFrame: Bool)
}
public enum BridgeDecodingError: Error, Equatable, Sendable {
    case notAnObject, unsupportedVersion(Int?), missingType, invalidFrame(String?), invalidFields(type: String, detail: String)
}
public enum AppLifecycle: String, Codable, CaseIterable, Sendable { case active, inactive, background }
public enum PageLayout: String, Codable, CaseIterable, Sendable { case page, video }
public enum JSCommand: Equatable, Sendable {
    case play, pause, seek(to: Double), seekBy(Double), pip(enter: Bool), state
    case lifecycle(AppLifecycle), audioInterruption(began: Bool, shouldResume: Bool)
    case layout(PageLayout), capture
    public static let functionBody: String         // §5.4
    public var name: String { get }
    public var argumentsJSON: String { get }
}
public enum JSCommandError: Error, Equatable, Sendable { case rejected(String), invalidResult }
public enum JSCommandResult { public static func json(from result: Any?) throws -> String? }

// Playback — P0 (Playback/PlaybackTypes.swift, PlaybackState.swift; frozen). D may add pure helpers in new files.
public enum PlaybackStatus: String, Codable, CaseIterable, Sendable { case idle, loading, playing, paused, buffering, ended }
public enum MediaPresentation: String, Codable, CaseIterable, Sendable { case inline, pip, fullscreen }
public struct VideoMeta: Codable, Equatable, Sendable { videoId, title, author: String; lengthSeconds: Double?; thumbnailURL: String?; isLive: Bool }
public struct PlaybackSnapshot: Codable, Equatable, Sendable {
    status: PlaybackStatus; position: Double; duration: Double?; rate: Double; videoId: String?
    public static let idle                         // .idle, position 0, rate 1
}
public struct PlaybackState: Equatable, Sendable {
    public var meta: VideoMeta?; public var snapshot: PlaybackSnapshot; public var presentation: MediaPresentation
    public init(meta: = nil, snapshot: = .idle, presentation: = .inline)
    /// Applies videoMeta / playback / presentation, ignores the rest. Meta for a new video resets
    /// the snapshot to .loading (keeping rate); a snapshot for another video drops stale meta.
    public mutating func apply(_ message: BridgeMessage)
}

// Presentation — type P0 (Presentation/PlayerPresentation.swift, frozen); state machine + geometry C
public enum PlayerPresentation: Equatable, Hashable, Sendable {
    public enum Corner: CaseIterable, Hashable, Sendable { case topLeading, topTrailing, bottomLeading, bottomTrailing }
    case hidden, expanded, docked, mini(Corner)
}
// C's stub (Presentation/PresentationGeometry.swift, not frozen): PlanarVector, PresentationGesture,
// PlayerPresentation.next(after:), MiniPlayerGeometry.dockedHeight(forWidth:) / snapCorner(…).
// Plain Doubles, not CGSize/CGPoint: their conformances differ between Darwin and Linux.

// Scripts — P0, frozen (Scripts/)
public struct ScriptManifest: Decodable, Equatable, Sendable {           // decodes manifest.json
    public struct Entry: Decodable, Equatable, Sendable { file: String; roles: [WebRole]; injection: Injection; mainFrameOnly: Bool; owner: String }
    public enum Injection: String, Codable, Sendable { case start, end }
    public var version: Int; public var scripts: [Entry]
    public static func parse(_ json: String) throws -> ScriptManifest
    public func entries(for role: WebRole) -> [Entry]
    public func problems() -> [String]
    public func injectionPlan(for role: WebRole, debug: Bool, build: String, load: (String) throws -> String) rethrows -> [InjectedScript]
}
public struct InjectedScript: Equatable, Sendable { name, source: String; injection: ScriptManifest.Injection; mainFrameOnly: Bool; static let preludeName = "prelude.js" }
public enum ScriptConfig {
    public static let namespace = "__ytadless", messageHandlerName = "ytadless"   // = NS, HANDLER in bridge.js
    public static func prelude(role: WebRole, debug: Bool, build: String) -> String
    public static func configJSON(role: WebRole, debug: Bool, build: String) -> String
    public static func jsonString(_ string: String) -> String                      // ≡ JSON.stringify(string)
}

// Rules — types P0 (Rules/RuleTypes.swift, frozen); compiler A (Rules/ContentRules.swift; P0 stub returns "[]")
public struct RuleDiagnostic: Equatable, Sendable { file: String; line: Int; message: String }
public struct CompiledRules: Sendable { public let json: String; public let identifier: String; public let diagnostics: [RuleDiagnostic] }
public enum ContentRules {
    public static func compile(network: String, cosmetic: String) -> CompiledRules
    public static func identifier(for json: String) -> String     // "ytadless-" + 16 hex of FNV1a.hash64(json.utf8)
}
public enum FNV1a { public static func hash64<S: Sequence<UInt8>>(_: S) -> UInt64; public static func hex64(_: String) -> String }

// ── Core/Sources/YTAssets (P0, frozen) ──────────────────────────────────────────────
public enum YTAssets {
    public static func text(_ relativePath: String) throws -> String  // "manifest.json", "scripts/x.js", "rules/y.txt"
    public static func url(_ relativePath: String) throws -> URL      // rejects "", "/…", "..", "."
}
public enum YTAssetsError: Error, Equatable, Sendable { case bundleMissing, invalidPath(String), notFound(String), notUTF8(String) }

// ── Sources/YTadless/App (P0, frozen) ───────────────────────────────────────────────
@MainActor final class AppServices {       // composition root; `static let shared`, built once, so webviews are created once
    let session: PlayerSession; let hub: BridgeEventHub; let store: WebViewStore; let media: MediaCoordinator
}   // subscribes the hub: player-role, main-frame messages → session.playback.apply; then media.start()
struct RootView: View { let services: AppServices }   // PlayerLayoutView(store:session:) + .overlay { DebugEntryView(…) }

// ── Sources/YTadless/Shared (P0, frozen) ────────────────────────────────────────────
@MainActor @Observable final class PlayerSession {
    var request: VideoRequest?                       // nil = nothing loaded in the player
    var presentation: PlayerPresentation = .hidden
    var playback = PlaybackState()
    var browseTitle: String?
    func collapseForBrowsing()                       // .expanded → .mini(.bottomTrailing); other modes unchanged
}
@MainActor protocol PlayerControlling: AnyObject {
    func open(_ request: VideoRequest)               // load in player webview; .hidden → .expanded
    func close()                                     // pause, blank the player, → .hidden
    @discardableResult func send(_ command: JSCommand) async throws -> String?   // JSON result; throws JSCommandError
}
@MainActor final class BridgeEventHub {
    struct Event: Sendable { let role: WebRole; let isMainFrame: Bool; let message: BridgeMessage }
    func subscribe(_ handler: @escaping @MainActor (Event) -> Void) -> AnyObject   // keep the token; drop it to unsubscribe
    func publish(_ event: Event)
}
struct WebViewContainer: UIViewRepresentable { let webView: WKWebView }   // hosts an existing view; never creates one

// ── Module entry points, created as stubs in P0, owned by their module ──────────────
@MainActor final class WebViewStore: PlayerControlling {      // B (P0 writes a working minimal version)
    let browseWebView: WKWebView; let playerWebView: WKWebView
    init(session: PlayerSession, hub: BridgeEventHub)
}
@MainActor final class MediaCoordinator { init(session: PlayerSession, player: any PlayerControlling, hub: BridgeEventHub); func start() }  // D
struct PlayerLayoutView: View { init(store: WebViewStore, session: PlayerSession) }                                                      // C
struct DebugEntryView: View { init(store: WebViewStore, hub: BridgeEventHub, session: PlayerSession) }                                  // B
```

`DebugEntryView` (Debug/, B) is where B's Debug log and Capture UI attach. RootView overlays it
full-screen above the player, so it must let touches through wherever it draws nothing. It was
added in Phase 0 because RootView is frozen and had no slot for B's UI.

### 5.6 Rule file formats (A)

`rules/network.txt` is a small subset of Adblock Plus syntax. `!` starts a comment.

| syntax | becomes |
|---|---|
| `\|\|example.com^` | `block`; `url-filter` matching the domain and its subdomains |
| `\|\|youtube.com/pagead/` | `block` on a URL prefix |
| `$script,image,stylesheet,xhr,media,font,ping,subdocument` | `resource-type` (`xhr` → `fetch` + `raw`, `subdocument` → `child-document`) |
| `$third-party` / `$~third-party` | `load-type` |
| `$domain=a.com\|b.com` / `$domain=~a.com` | `if-domain: ["*a.com", …]` / `unless-domain` (one condition per rule, F8) |
| `@@…` | `ignore-previous-rules`; the compiler emits all exceptions after all blocks |
| `/regex/` | raw `url-filter`, validated against WebKit's regex subset |

`rules/cosmetic.txt` uses `domain##selector` or `##selector`, compiled to `css-display-none`.

Anything else is a **diagnostic, and the test suite fails on any diagnostic**: `##+js(…)`,
`#?#`, `:has-text()`, `#@#`, `$replace`, `$redirect`, `$removeparam`. Logic like that belongs in
the JS layer.

### 5.7 Node harness (`js/test/harness.mjs`, P0, frozen)

`createPage(options)` is async and resolves to a `page`. It mirrors the device in this order:

1. A document with only `<html>` (no `<head>`/`<body>`) and `readyState` `'loading'`. This is
   document start: a script that touches `document.body` at load fails here as it would on device.
2. Fakes are installed: `webkit.messageHandlers.ytadless` (records a `structuredClone` of each
   body, so it throws DataCloneError like WebKit), `fetch`, `Response`/`Request`/`Headers`, and
   `XMLHttpRequest`.
3. `beforeScripts(window, page)` runs: the place to install module mocks (media elements,
   `navigator.mediaSession`, timers) without editing the harness.
4. The role's `start` scripts run, prelude first; `frame: 'sub'` drops `mainFrameOnly` scripts.
5. The HTML is placed, then its inline classic `<script>`s run in document order.
6. `readyState` becomes `'interactive'`, `DOMContentLoaded` fires, then the `end` scripts run.
7. `readyState` becomes `'complete'` and `load` fires.

`until: 'start'` stops after step 4; call `page.finishLoading({html})` to continue.

| option | default | |
|---|---|---|
| `role` | `'browse'` | `'browse'` \| `'player'` |
| `url` | `https://m.youtube.com/` | page URL. For `frame: 'sub'` it is the parent's URL; the frame is `about:blank` |
| `html` | empty head/body | page markup placed in step 5 |
| `runInlineScripts` | `true` | |
| `frame` | `'main'` | `'sub'` loads the page in an iframe, so `frame` posts as `'sub'` |
| `scripts` | `'all'` | `'none'`, or an array of manifest files to keep (bridge.js and the prelude are always kept) |
| `debug`, `build` | `false`, `'test'` | prelude config |
| `routes` | `[]` | fetch/XHR routes, below |
| `webkit` | `true` | `false` = no message handler |
| `beforeScripts` | — | `(window, page) => void` |
| `until` | `'complete'` | `'start'` |

**`page` members:** `window`, `document`, `messages` (posted bodies, as Node-realm copies),
`posted(type?)`, `scriptErrors()`, `loaded` (script names in injection order), `requests`,
`unmatched`, `pageErrors` (anything that threw into the page), `console`, `jsdomErrors`,
`route(...routes)`/`fakeFetch(routes)`, `runInline(src, filename?)` (an inline `<script>`; throws
what it throws), `setHTML(markup)`, `finishLoading()`, `cmd(name, args)` (like native `send`:
JSON args, awaits, returns a Node-realm copy), `flush(ms?)`, and `close()` (call it in `t.after`).

**Routes:** `{match: substring | RegExp | (url, {method}) => bool, method?, status = 200,
statusText?, headers?, body: string | object, delayMs = 0, times = Infinity}`. The first match
answers. Bodies always reach the page as **text** (an object becomes JSON text), so the page
parses them in its own realm. `Response.json()` and XHR `responseType: 'json'` use the page's
pristine `JSON.parse`, as on device, and not a wrapped one. `res.url` is kept, also across
`clone()`. An unmatched fetch rejects with a page-realm `TypeError`; an unmatched XHR fires
`error` with status 0. Both are recorded in `page.unmatched`. XHR state (`responseText`,
`response`, `readyState`, `on*`) lives in prototype accessors, as in a browser, so hooks can wrap it.

**Other exports:** `injectionPlan()`, `prelude()`, `configJSON()` (mirroring YTCore),
`loadManifestScripts(page)` (with `scripts: 'none'`), `assertMatchesVector(message)`,
`assertClean(page)` (no scriptError, nothing thrown into the page), `readManifest()`,
`readText()`, `readJSON()`, `fixture(...path)`, the vector readers, `PATHS`, `NAMESPACE`,
`HANDLER`, and `IPHONE_SAFARI_UA` (the page's `navigator.userAgent`).

Not emulated: media playback (jsdom has none; mock it in `beforeScripts`, as
`player-bridge.test.mjs` does), layout, and streaming parse (the DOM is placed whole, then inline
scripts run).

### 5.8 Test vectors (`TestVectors/`, shared, add-only)

`routing.json` accepts appended cases from Module B; existing cases are never edited or deleted.
`bridge/` is a fixed set (§5.3). `commands.json` and `prelude.json` change only with a contract
change.

| file | read by | content |
|---|---|---|
| `bridge/<type>.json` | BridgeTests, `assertMatchesVector` | one per message type plus `unknown.json` (§5.3) |
| `commands.json` | BridgeTests, vectors/player-bridge tests | `{commands: [{swift, name, args, handler}]}` in JSCommand case order (§5.4) |
| `prelude.json` | ScriptsTests, vectors test | `{cases: [{role, debug, build, source}]}`, the exact prelude bytes (§5.1) |
| `routing.json` | RoutingVectorSchemaTests (shape), RoutingTests (B), router.js tests (B) | `{version: 1, normalize: [{url, expect}], decide: [{name, role, trigger, url, expect}]}` |

In `routing.json`, `expect` is one of:
- `{decision: 'allow' | 'cancel'}`
- `{decision: 'openInPlayer', request: {id, kind, startSeconds, playlistID, playlistIndex, watchURL}}`,
  where absent values are `null`
- `{decision: 'openInBrowse' | 'openExternally', url}`

Every case is derived from the §6.2 decision table, and `watchURL` uses the canonical form defined
there. The JS router only needs to know whether `decision !== 'allow'`, but the whole object is
there for both.

## 6. Feature designs

### 6.1 Ad blocking (Module A)

**Layer 1, WKContentRuleList.** Compiled at launch from the two rule files. Each block below runs
at launch:

1. `ContentRules.compile` produces the JSON and an identifier (a hash of the JSON).
2. The app looks up that identifier in `WKContentRuleListStore.default()`.
3. If the lookup misses, it compiles the list and removes stale identifiers.
4. If compiling fails, it falls back to the last good identifier and logs the error (D10).

The app compiles network.txt and cosmetic.txt as **two lists** (each with its own last good
identifier) so Debug › Settings can switch them separately; both are applied to both webviews
before the first page load. Starting network rules:
`||doubleclick.net^`, `||googlesyndication.com^`, `||googleadservices.com^`,
`||youtube.com/pagead/`, `||youtube.com/api/stats/ads`, `||youtube.com/ptracking`,
`||youtube.com/youtubei/v1/player/ad_break`, `||youtube.com/get_midroll_`.

**Never block** `googlevideo.com` media, `/api/stats/{playback,watchtime,qoe}`, or `/youtubei/v1/log_event`.
YouTube uses them for playback and for detecting blockers, and uBO leaves them alone on mweb.

Cosmetic rules start from F7, plus candidates to confirm against DOM fixtures:
`ytm-promoted-sparkles-web-renderer`, `ytm-promoted-video-renderer`,
`ytm-rich-item-renderer:has(> ad-slot-renderer)`, `ytm-mealbar-promo-renderer`,
`ytm-statement-banner-renderer`.

Spike S-B2 checks whether `:has()` works inside `css-display-none` on device. If it doesn't, the
compiler emits `:has()` selectors into an injected stylesheet instead. That switch lives in one
place, the compiler.

**Layer 2, player-response stripping** (`hooks.js` engine plus the `player-ads.js` RULES table).

`hooks.js` installs each interception point once and dispatches to the registered pruners:

- a `JSON.parse` wrapper
- a `fetch` wrapper that re-wraps matching responses in a new `Response` and preserves `url`, `status` and `headers`
- an `XMLHttpRequest` wrapper (`responseText`/`response`)
- accessor traps on `window.ytInitialPlayerResponse`, `ytInitialData` and `ytplayer`, so
  `var ytInitialPlayerResponse = {…}` in an inline script goes through our setter

The path engine implements the uBO `json-prune` subset: `a.b`, `*`, `[]`, `..key`, `[-]` (remove
the containing array element), and `[?.key]`. It also supports text replacement
(`"adPlacements"` → `"no_ads"`), uBO's other strategy. Each RULES entry carries a comment with
the uBO line it came from. Initial RULES are the F6 lines that apply to m.youtube.com.

Last resort: an `ad-showing` watcher on `#movie_player`. If an ad still renders, it mutes, jumps
to the end, clicks Skip, and reports `filterHit('ad-skip-fallback')`. That fallback firing means
pruning failed, which shows up in the Debug log.

**Layer 3, feed ads** (`feed-ads.js`). An `AD_RENDERER_KEYS` table drives a generic walk over
`ytInitialData` and the `/youtubei/v1/{browse,search,next,get_watch,guide,reel/*}` responses. The
walk removes any array element whose own key, or whose `richItemRenderer.content` /
`richSectionRenderer.content` key, is in the table.

Known keys: `adSlotRenderer`, `promotedSparklesWebRenderer`, `promotedVideoRenderer`,
`compactPromotedVideoRenderer`, `searchPyvRenderer`. Candidates to confirm against fixtures:
`promotedSparklesTextSearchRenderer`, `statementBannerRenderer`, `mealbarPromoRenderer`,
`brandVideoShelfRenderer`, `brandVideoSingletonRenderer`. CSS from layer 1 is the backstop.
There is no DOM-based procedural filtering in v1.

**Generic fixture assertions** apply to every player/feed fixture:

1. No known ad key remains anywhere after pruning.
2. Content survives: `videoDetails`, `streamingData`, and the count of non-ad feed items are unchanged.
3. An **unknown-ad-key scan** lists any remaining key that has `ad`/`ads`/`promo(ted)`/`sponsor(ed)`
   as a camelCase word (`AD_KEY_PATTERN` in `js/test/ad-fixtures.mjs`) and isn't in
   `js/fixtures/ad-key-allowlist.json`. (The first draft's case-insensitive regex matched `header`,
   `metadata` and `badges` and missed `playerAds`.) This is how a renamed ad renderer surfaces
   as soon as a fresh fixture lands.

`npm run report` prints hits per rule per fixture, which shows which rule stopped matching new
captures.

### 6.2 Routing and watch-while-browsing (Module B)

Routing has three layers. The JS click handler has to decide synchronously, so JS carries a small
classifier, and both implementations are checked against `TestVectors/routing.json`.

1. **Click capture** (router.js, primary). A capture-phase `click` on `document` finds the
   nearest `a[href]`. If the role/kind pair should leave this view (browse + video, or player +
   non-video page), it calls `preventDefault` and `stopImmediatePropagation`, then posts
   `route{trigger:'click'}`.
2. **History hook** (backstop). Wraps `pushState`/`replaceState` and listens for `popstate`.
   SPA URL changes post `pageChanged` and emit `navigation`. A video URL pushed in the browse
   view (a navigation that slipped past click capture) posts `route{trigger:'history'}`. Native
   then opens the player and calls `history.back()` in browse. `window.open` is hooked the same
   way.
3. **WKNavigationDelegate / WKUIDelegate.** Handles full loads, `target=_blank`, and external
   links. All three layers end up in `Router.decide`.

Decision table (`Router.decide`):

| role | link | decision |
|---|---|---|
| browse | video / short / live / youtu.be | `openInPlayer` |
| browse | YouTube page (home, channel, search, playlist page) | `allow` |
| any | Google sign-in / consent | `allow` |
| player | video (related, playlist next, autoplay) | `allow` (stays in the player) |
| player | YouTube non-video page | `openInBrowse` + `session.collapseForBrowsing()` |
| any | `youtube.com/redirect?q=…` | `openExternally(q)` |
| any | other site | `openExternally` |
| any | `about:` URL (WebViewStore blanks the player with `about:blank`) | `allow` |

**Classification and canonical `watchURL`** (pinned by `TestVectors/routing.json`):

- YouTube hosts are `youtube.com`, `www.`, `m.`, `music.` and `youtu.be`, over http or https.
  `normalize` maps all of them to `https://m.youtube.com` and keeps the path and query, except
  that `youtu.be/ID?q` becomes `/watch?v=ID&q`.
- A video ID is 11 characters of `[A-Za-z0-9_-]`. Kinds: `/watch?v=ID` (wherever `v` falls in
  the query) and `youtu.be/ID` are `video`; `/shorts/ID` is `short`; `/live/ID` is `live`.
- `startSeconds` comes from `t` (`90`, `90s`, `1m30s`, `1h2m3s`), `playlistID` from `list`, and
  `playlistIndex` from `index`.
- `watchURL` for `video` and `live` is `https://m.youtube.com/watch?v=ID`, then `&t=<n>s`,
  `&list=<id>` and `&index=<n>` in that order, each only when present. For `short` it is
  `https://m.youtube.com/shorts/ID`. Every other parameter (`si`, `feature`, `pp`, `app`, …) is
  dropped.
- `openInBrowse` carries the normalized URL. `openExternally` for `/redirect` carries the decoded
  `q`; for any other site it carries the URL unchanged.
- Google sign-in and consent hosts are `accounts.google.com`, `accounts.youtube.com` and
  `consent.youtube.com`. Other Google hosts are external. *Provisional:* sign-in may hop through
  more Google hosts. Spike S-B1 settles the list, and B appends vectors for what it finds.

Opening a video does a full `load` of `VideoRequest.watchURL` in the player view (D15).
`m.youtube.com` and `www.` links are normalized.

**Browse tabs** (user decision 2026-11-25, D2). mweb's bottom-nav tabs (Home, Subscriptions, You)
are SPA pushes that re-render one page, so returning to a tab showed a fresh feed at the top (an
earlier in-page cache of each tab's first page, removed, still re-rendered and lost everything
below it). Now each tab has its own long-lived browse webview (`WebViewStore.browseWebViews`,
`BrowseTab` in YTCore). All are created at launch and sit in the tree permanently; the one on
screen has opacity 1 and takes touches, the others are at opacity 0 with hit testing off. A tab's
view loads its root page (`BrowseTab.url`) the first time it is shown. `browseWebView` is the tab on
screen; content rules go to every view; only the tab on screen sets `scrollsToTop` and the browse
title.

- **Which tab a view owns.** router.js records the tab of the first page the view loaded in
  sessionStorage (`ytadless.tab`, per webview), defaulting to Home.
- **Switching.** router.js (browse) cancels a tap on another tab's pivot-bar item
  (`ytm-pivot-bar-item-renderer`, matched by its `pivot-*` class; see `TABS` in router.js) or on a
  link to another tab's root, and posts `selectTab{tab}`. A tap on the view's own tab is mweb's.
  Backstop: a pushState onto another tab's root posts `selectTab` and goes back. Native also shows
  the tab when the player view routes a tab-root URL to browse (`BrowseTabDecision.forURL`).
- **Shared vectors.** `TestVectors/browseTabs.json`: which paths are which tab's root
  (`BrowseTab.tab(forPath:)` and router.js `tabOfPath`).
- **Tests.** `BrowseTabTests` (Swift), `js/test/tab-switch.test.mjs`.

**Pull to refresh** (user request 2026-12-18). Each browse webview's scroll view has a
`UIRefreshControl` (`Web/BrowseRefreshControl.swift`). Pulling down at the top of the page reloads
the page the tab shows, as the YouTube app does for its feed, and the spinner stops when
`isLoading` turns false (or after 10 s). The player has none, because pulling down there minimizes
the video. Device-only; no unit tests.

**Sign out** (2026-12-26, after a suspended account got stuck at sign-in). Debug › Settings ›
Account calls `WebViewStore.signOutAndClearWebsiteData()`: close the player, blank the browse tabs,
delete all of `WKWebsiteDataStore.default()`, then load each loaded tab's root page. Downloads,
history and settings live outside the data store and stay. Device-only; no unit tests.

Other B work:

- **User agent.** `applicationNameForUserAgent` set to the Safari token
  (`Version/… Mobile/15E148 Safari/604.1`), so Google sign-in and YouTube treat the view as Safari
  (spike S-B1).
- **Debug tooling.** Log viewer (bridge `log`, `scriptError`, `filterHit`), and Capture, which
  calls the JS `capture` command and writes a timestamped folder to Documents. The Phase 0
  Info.plist enables `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`, so captures
  appear in Files and in the Windows Apple Devices app's file sharing.
- **Settings** (Debug panel › Settings tab; `Debug/AppSettings.swift` + `SettingsView.swift`,
  UserDefaults `ytadless.settings.*`, Reset to defaults). Each setting does something real:
  appearance (Dark default / Light / System → window `overrideUserInterfaceStyle`); mini player
  size, corner radius, margin, progress line and drag distance (`PlayerPreferences.tuning` in
  YTCore, clamped and tested, fed to every `PresentationLayout`/`next(after:)` call in
  PlayerLayoutView; defaults = `PresentationTuning.standard`); swipe down on the video to minimize
  (gates `VideoSwipeDown.isActive`); Block ad requests / Hide ad elements (add or remove the
  network / cosmetic rule list on both webviews; open pages need a reload, offered in the UI;
  JSON pruning in the scripts is unaffected); keep the screen awake while playing
  (`isIdleTimerDisabled`); reload either page; reset the Debug button position.

### 6.3 Player UI (Module C)

`PlayerLayoutView` lays out both webviews. Each one lives in a single persistent container that is
**never removed or re-parented** (D2); mode changes only animate frame, offset and scale.

**UI follows the YouTube app (user decisions, 2026-11-24):** dark mode by default (Debug ›
Settings › Appearance sets every window's `overrideUserInterfaceStyle`; no Info.plist key), an app-like expanded watch view, and a floating mini player in the
bottom-right corner above m.youtube.com's own bottom nav (the site's nav is kept; no native tab
bar). The frozen `PlayerPresentation` enum still has `docked` and four mini corners; all of them
render as that mini player, and C only produces `PlayerPresentation.miniPlayer` (= `.mini(.bottomTrailing)`).

| mode | player | browse |
|---|---|---|
| hidden | off-screen; the WKWebView stays in the hierarchy | full screen |
| expanded | under a slim native header (PiP on the left, grabber, then download, Debug, sleep timer, queue; no chevron since 2026-12-12); watch view with the video at the top of the page, scrolling away with it (`layout: page`) | behind |
| mini player (`docked`, `mini(*)`) | the full-width 16:9 player scaled to half the screen's short side (so the page doesn't reflow), floating bottom-right above the site's bottom nav with rounded corners and a shadow; close, play/pause and a progress line on the video; `layout: video` | full screen |

Expanded in landscape becomes a full-screen video (`layout: video`); the landscape orientations
come from Config/Info.plist. Gestures: drag the header or the video down to minimize; tap
the mini player or drag it up to expand; drag it down or fling it sideways to `close()`.

In expanded mode, YouTube's own controls are used; PiP is in the native header.

`layout.js` adds a class plus a stylesheet on `<html>`. Always (player view): the app-like watch
view hides the site's top bar and bottom nav and places the player at `top: 0`, using the same
offsets as YouTube's own `header-in-player` variant. It also un-pins the player: mweb makes
`.player-container.sticky-player` `position: fixed`, and the watch view turns it back into mweb's
non-sticky `position: absolute`, so the video scrolls away with the page like normal content
(YouTube's in-flow 16:9 placeholder in `ytm-app` keeps reserving its space). Swiping down on the
video to minimize (`VideoSwipeDown`) only begins on the video's current on-screen band, so once
it has scrolled away a downward drag scrolls the page. In `video` mode it also hides everything
else and pins the player container to the viewport (an ID selector, so it outranks the watch view).

Pure parts go in `YTCore/Presentation`: the transition rules (`next(after: gesture)`) and the
mini player geometry (frame, scale, velocity projection, progress). They are tested there.

Until B merges, C can open videos through a `#if DEBUG` "Open test video" entry inside its own files.

### 6.4 Background audio, PiP, Now Playing (Module D)

**Audio session.** Set `.playback` with mode `.moviePlayback` at launch, without activating it
(D16). Observers:

- `interruptionNotification` sends `audioInterruption`.
- `routeChangeNotification` with `.oldDeviceUnavailable` (headphones unplugged) sends `pause`
  with native intent.
- Scene phase sends `lifecycle`, starting at `willResignActive` (the earliest point), so JS knows
  before WebKit pauses.

**background.js.** It neutralizes these signals, and the list in the file is the source of truth:

- `Document.prototype.hidden`, `visibilityState`, `webkitHidden`, `webkitVisibilityState`, `onvisibilitychange`
- page listeners for `visibilitychange` and `webkitvisibilitychange` (ours runs first and stops propagation)
- `document.hasFocus()` → `true`
- window `blur`
- `_lact` refresh every few minutes
- `youThereRenderer` ("Are you still watching?"), pruned through `hooks.addPruner`
- YouTube's `webkitpresentationmodechanged` reactions

**Resume policy** runs synchronously in JS (D12) and is table-tested. A pause is *intentional*
when any of these hold:

- a `userIntent` arrived within about 1.5 s (page tap, native button, or remote command)
- the video is in PiP (any PiP pause is the user's)
- an audio interruption is active
- the video `ended`

Any other pause while native lifecycle is `inactive` or `background`, or during the ≤2 s window
before the real `visibilitychange`, is reversed by calling the **original** `HTMLMediaElement.prototype.play`.
There is a cap of 3 automatic resumes per 30 s, then it gives up and logs, so it never loops
against YouTube.

**player-bridge.js.** Tracks the main `<video>` (MutationObserver plus `navigation`) and emits
`playback`, `videoMeta` (from the `playerResponse` event; the DOM is the fallback) and
`presentation`. It implements play/pause/seek/seekBy/pip/state. `pip` calls
`video.webkitSetPresentationMode('picture-in-picture')`, falling back to `requestPictureInPicture()`.

**PiP** (D13). Two entry points: C's button, or WebKit fullscreen followed by swipe home.
*Since 2026-11-25 (pending approval):* YouTube's fullscreen button no longer reaches WebKit's
video full screen. player-bridge.js wraps `video.webkitEnterFullscreen` (and the element/standard
variants on anything holding the video) and posts `fullscreenRequest`; native rotates to the
expanded landscape layout so in-page UI (the SponsorBlock Skip button) stays visible. Cost: the
"fullscreen + swipe home → PiP" entry point is gone; PiP is the button only.
Restoring from PiP (`presentation` inline, still playing) makes MediaCoordinator set
`presentation = .expanded`.

Spike S-D3 checks that a native button calling `callAsyncJavaScript` counts as user activation.
If it doesn't, the fallback injects a PiP button into YouTube's player DOM so the tap happens
inside the page.

**Now Playing** (D11, recommended, needs your approval). `media-session.js` owns
`navigator.mediaSession`:

- It wraps `MediaSession.prototype.setActionHandler` and the `metadata` setter so YouTube's writes are ignored.
- It sets `MediaMetadata` (title, channel, thumbnail) from `videoMeta`.
- It calls `setPositionState` on `loadedmetadata`, `play`, `pause`, `seeked` and `ratechange`.
- Its handlers cover `play`, `pause`, `seekto`, `seekbackward` / `seekforward` (10 s), and
  `previoustrack` / `nexttrack` (playlists). Each handler emits `userIntent{source:'remote'}`
  before acting.

Fallback, only if spike S-D1 shows WebKit doesn't surface Media Session in Control Center:
`Media/NowPlayingController` using `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`, fed from
`PlaybackState` and sending `JSCommand`s.

### 6.5 Sleep timer and SponsorBlock (Module D, added 2026-11-25)

**Sleep timer.** The moon menu in the expanded header (`PlayerChrome.swift`) arms
`SleepTimerController` (Media/), which MediaCoordinator owns because AppServices is frozen. The
decisions are the pure `SleepTimer` (YTCore/Playback, tested). Modes are N minutes or end of video.
It fires the existing `pause` command (native intent, so background.js never resumes it; see
`js/test/sleep-timer-pause.test.mjs`). Checks run from a deadline task, on every player
`playback`/`videoMeta` message, and on foreground. End of video fires on `ended`, and for 60 s
afterwards it pauses the first different video that starts (mweb autoplay). A video the user
opens from browse (a new request id) disarms it instead. There is no volume fade: iOS WebKit
ignores `HTMLMediaElement.volume`, and Web Audio risks breaking background audio and PiP.

**SponsorBlock** (off by default; Debug › Settings › SponsorBlock).
- `SponsorBlockService` (Media/) runs on every player `videoMeta`. It sends only a 4-hex
  sha256(videoId) prefix (CryptoKit, app target) to `sponsor.ajay.app/api/skipSegments/<prefix>`,
  over an ephemeral session.
- `YTCore/SponsorBlock` builds the URL and parses the response, with tests against
  `TestVectors/sponsorblock/`. It keeps only this video's `skip` segments in enabled categories
  and merges overlaps. A 404 means none.
- The service caches results per video and re-sends `sponsorSegments` after every load (D15).
- `sponsorblock.js` skips each segment once per load, with an Undo toast. It never skips during
  `ad-showing`.
- Settings › "Skip automatically" (off by default) picks the mode and travels as `autoSkip`. Off
  means a "Sponsor · Skip" button appears 3 s before a segment starts, and nothing is skipped
  without a tap. The toast is fixed on `<body>` over the player's corner. Inside `#movie_player`
  it sat under mweb's control layer, and a tap opened the controls (device, 2026-11-25).
- Every segment is drawn on YouTube's seek bar in SponsorBlock's colours. The seek bar's
  selectors are unverified on device. If none matches, a 3 px strip along the bottom of the
  player shows them instead, and the log says which one was used.
- The bar is also found by shape. The search covers the whole `#player-container-id`, because
  mweb draws its controls beside `#movie_player`, and it skips faded-out bars. It re-runs every
  second, even while paused. Until a bar has been measured, the strip uses the bar's position
  from a device screenshot (left 6.7%, right 8.5%; 2026-11-25).

**On-device sponsor detection** (off by default; Debug › Settings, under SponsorBlock).
- It runs only when SponsorBlock is off, finds nothing, or fails for a video.
- `SponsorDetectionService` (Media/) sends `captionTracks` and picks an English track
  (`YTCore/SponsorDetection` `Captions`: manual first, then auto-captions). It fetches the signed
  `baseUrl` with `fmt=json3` straight away (anonymous URLSession) and parses it into cues.
- Watch-page caption URLs carry `exp=xpo,xwmhp,xpe`: without a PO token timedtext answers
  HTTP 200 with 0 bytes (verified 2026-11-25; this was the "no transcript" bug). For those, or
  when the page's track comes back empty, native POSTs an anonymous MWEB `/youtubei/v1/player`
  (page's ytcfg `INNERTUBE_CLIENT_VERSION` + `STS` from the `captionTracks` reply's `client`, a
  built-in pair otherwise) and uses its tracks, which have no `exp` and serve json3
  (`YTCore/SponsorDetection/InnertubeCaptions.swift`). If both fail, one log line names each
  failed step ("AI: no transcript — page track needs a PO token (exp=xpe); /player …").
- The cues are cut into windows of about 6,000 characters with 20 s of overlap. A keyword
  prefilter (about 45 commented regexes) passes only windows that look like ad reads.
- `SponsorDetector` sends each passing window to Apple's on-device model (FoundationModels).
  - Each window gets a fresh session and a `DynamicGenerationSchema` answer. `@Generable` is
    not used: its macro plugin is missing on Linux.
  - Answers are validated, snapped to cues and merged in YTCore.
- The result is sent as `suggestedSegments`. These are striped marks with a "Possible sponsor ·
  Skip" prompt. With its own "Skip automatically" setting on (off by default, `autoSkip`), they
  are skipped like SponsorBlock segments, with Undo.
- Results are cached per video. Failures, no transcript from either source and an
  unavailable model are not cached.
- The Debug log shows one "AI: …" summary per video (source `SponsorAI`).

### 6.6 Play queue (Module D, added 2026-12-07)

- **Adding.** Long-press a video link in any webview. WebNavigationDelegate puts "Play next" and
  "Add to queue" above WebKit's own link menu. The queue sheet's + adds the copied link
  (PastedLink). With no video loaded, adding a video just opens it.
- **UI.** The expanded header has a list button next to the moon, with the count when the queue
  isn't empty. It opens an "Up next" sheet where you tap to play now, swipe to remove, use Edit to
  reorder, or Clear. Titles come from YouTube's oEmbed (anonymous, ephemeral session).
- **Logic.** The rules are the pure `PlaybackQueue` (YTCore/Playback, tested). There is one
  entry per id, and the loaded video is never queued. Each `ended` advances once (keyed by the
  ended video's id, so mweb's autoplay is covered), and a replay re-arms it.
- **Advancing.** `QueueController` (Media/, owned by MediaCoordinator) opens the next video with
  a full load (D15) as soon as `ended` arrives, which replaces mweb's autoplay. It holds a
  background task until the new video plays (25 s max).
- **Sleep timer.** The sleep timer wins: nothing advances while it is armed for end of video, or
  during its 60 s autoplay guard (`SleepTimer.holdsNextVideo`).
- **Persistence.** The queue is kept in UserDefaults `ytadless.queue`.
- **Unverified on device.** It isn't known yet whether mweb lets the link callout through, and
  whether a fresh load autoplays while the screen is locked.
- **Not done.** Lock-screen "next" still clicks YouTube's own next button (media-session.js);
  routing it to the queue would need a new bridge message.

### 6.7 Watch history (Debug › History; Module D data, Module B view; added 2026-12-09)

- **What it is.** A browser-style list of every video played in the app, grouped by day (Today,
  Yesterday, then dates), newest first, each with the time it started.
- **Logic.** The rules are the pure `WatchHistory` (YTCore/Playback, tested). A visit starts on
  `playing`/`buffering`. Pauses, resumes and repeated messages are the same visit. Another video
  (a new request, or mweb's autoplay) or a later re-open is a new visit. `videoMeta` fills in the
  title, channel, length and thumbnail, whether it arrives before or after playback starts. At
  most 2,000 visits are kept.
- **Recording.** `WatchHistoryRecorder` (Media/, owned by MediaCoordinator) feeds the model from
  player `playback`/`videoMeta` and `session.request` changes. It saves to Application
  Support/watch-history.json.
- **The tab.** `HistoryView` (Debug/) offers search, tap to play, swipe to delete, a long-press
  menu (Play next, Add to queue, Copy link, Delete), and Clear History, which asks first. It only
  touches the app's list, never the account's YouTube history.
- **Scope.** Only videos played in this app appear. YouTube's own history isn't read.

### 6.8 Downloads (Debug › Downloads; Module D data, Module B view; added 2026-12-12)

- **Entry points.** "Download" in the long-press menu on a video link (WebNavigationDelegate) and
  the download button in the expanded player's header (PlayerChrome).
- **Approach (2026-12-12, after a 403 on device).** It follows yt-dlp 2026.12.06 when no JS
  runtime is available: `/youtubei/v1/player` as the **VISIONOS** client returns plain googlevideo
  URLs, with no signatureCipher, no `n` challenge and no PO token. Verified from WSL on m.youtube.com
  with an anonymous visitorData: the full 720p video and audio of 0e3GPea1Tyg downloaded, and
  its 1080p stream served ranges at the start, past 6 MiB, the middle and the end. On
  www.youtube.com without visitorData the request got "confirm you're not a bot", so visitorData
  is always sent. IOS and ANDROID_VR got 403 after
  6 MiB (PO token enforced), and MWEB gave a 403 on device.
- **Logic.** The pure part is `VideoDownload` (YTCore/Download). It is tested against
  `js/fixtures/player/2026-12-12-player_visionos-0e3GPea1Tyg.json`, a trimmed and scrubbed
  capture. It holds the client table (copied from yt-dlp's `INNERTUBE_CLIENTS['visionos']`),
  `visitorData(fromPage:)`, `playerRequest`, `choose` (H.264 MP4 video ≤ 1080p plus the best AAC
  audio of the default track, never DRC or dubbed copies; progressive MP4 as a fallback),
  `fileName`, and `chunks` (10 MiB, like yt-dlp).
- **Fetching (background since 2026-12-15).** `DownloadController` (Media/, owned by MediaCoordinator):
  - Planning is quick and runs right after the tap, under a UIKit background task. It reads an
    anonymous visitorData from m.youtube.com, cached for 6 h; a LOGIN_REQUIRED answer refreshes it once.
    Then it POSTs `/player`.
  - The plan becomes a `DownloadJob` (YTCore/Download, with tests), saved in the item. **Every** 10 MiB
    range of both streams goes to one background `URLSession` (`BackgroundTransfers`,
    `com.example.YTadless.downloads`) at once, so iOS keeps downloading while the app is suspended or
    gone. A task is tagged `v1|<id>|<kind>|<itag>|<index>|<start>|<end>`. Finished ranges are moved
    into Application Support/downloads-parts/<id>/ inside the delegate callback.
  - The signed-in route's ad hold is the tasks' `earliestBeginDate`.
  - Errors: network errors, 5xx and short replies retry the range. A 403/404/410 re-plans, keeping
    the parts when the itags and sizes match.
  - In-app fallback (device, 2026-12-15: googlevideo answered 403 to every background range, through
    fresh `/player` answers). The first 403 of a background range fetches that same range from the
    app (`ForegroundTransfers`). If it arrives, the video's other ranges download in the app's own
    process too (4 at a time; in the background only as long as iOS allows, then resumed on return).
    If it's refused as well, the links are bad and it re-plans. Every re-plan takes a new visitor.
    Per process: a relaunch tries the background session first.
  - When the last range lands, the parts are joined per stream and muxed with AVFoundation
    passthrough into `Documents/downloads/<title> [<id>].mp4`.
  - `AppDelegate` (`@UIApplicationDelegateAdaptor`, user-approved edit of YTadlessApp.swift, 2026-12-15)
    keeps iOS's background-events handler and calls it once that work is done.
  - On launch, `reconcile` matches the session's live tasks to the saved jobs: it re-queues lost
    ranges and assembles complete jobs.
  - Force-quitting from the app switcher cancels the transfers (an iOS rule). The next launch
    re-queues them.

  The anonymous requests send no cookies. The index lives in Application Support/downloads.json.
- **Age-restricted videos (added 2026-12-12, user decision: use the signed-in account).** When
  the anonymous answer is age-gated (yt-dlp `_is_agegated`), or still a bot check after fresh
  visitors, and Settings › Downloads › "Use my account for age-restricted downloads" is on (the
  default), `SignedInDownloader` (Media/) takes yt-dlp's signed-in route (`tv_downgraded`):
  - It reads the youtube.com cookies of the one login (D2) for this request only, sends them only
    to www.youtube.com, and logs only how many there are.
  - It GETs the www watch page for ytcfg (STS, player id, VISITOR_DATA, LOGGED_IN, session ids).
  - It fetches `player_ias_tcl` for that player id.
  - It POSTs a TVHTML5 `/player` with Cookie and SAPISIDHASH headers (SHA-1 from CryptoKit).
  - The TV formats carry an `n` challenge and often a signatureCipher. yt-dlp's EJS solver
    (`YTAssets/scripts/ejs`, Unlicense, vendored from yt-dlp-ejs 0.9.0, not in the manifest) solves
    them in a JSContext on a 16 MiB-stack thread. Its preprocessed player is cached in Caches/ejs:
    about 3 s per new player under Node `--jitless`, 50 ms from the cache.
  - googlevideo refuses the URLs (403) until the pre-roll ad time has passed (yt-dlp
    `_get_available_at_timestamp`), so the item shows "YouTube holds the links for N s" and waits.

  The pure parts are in `YTCore/Download/SignedInDownload.swift`, with tests: ytcfg parsing, the
  authorization string, the request, age-gate detection, cipher parsing, challenge collection and
  URL rewriting, the wait, and the solver's input and output. Verified from WSL without an account:
  the TV flow end to end for 0e3GPea1Tyg (plain URLs) and dQw4w9WgXcQ (ciphered), with every
  range answered 206 after the wait. The account part can only be checked on the phone. An
  account YouTube hasn't age-verified still gets the age gate; the error says so.
- **When it breaks.** Compare `VideoDownload.Client.visionOS` with yt-dlp's current
  `_base.py`/`_DEFAULT_JSLESS_CLIENTS` first, and `Client.tvDowngraded` with
  `_DEFAULT_AUTHED_CLIENTS`. A solver failure ("challenge solver: …") means a new player script
  broke yt-dlp-ejs too: take both `scripts/ejs` files and their hashes from the next yt-dlp
  release (see `scripts/ejs/README.md`). Made-for-kids videos fail with VISIONOS. yt-dlp falls
  back to `ios_producer` for those, and that fallback isn't built here.
- **Details (added 2026-12-15, user request).** Right after planning, `WatchDetailsFetcher` (Media/)
  saves the watch page's text around the video into Application Support/downloads-meta/<id>/
  (`details.json` plus `img/`):
  - Data: title, counts, the channel, the description with its links and timestamps, and the top 30
    comments with the first 5 replies of each. Also the thumbnail and avatars.
  - Requests: anonymous WEB `/youtubei/v1/next`, two comment pages, then one replies continuation per
    thread.
  - Contract: `WatchDetails` (YTCore/Download/OfflineVideo.swift; sample in
    `TestVectors/watch-details/`). `WatchDetailsParser` is tested against `js/fixtures/next/`.
  - It is best effort and never fails the video. Downloads without details are filled in once per
    launch while the app is active.
  - When it breaks: re-capture `/next` responses and compare their paths with the parser's (data
    sits in `frameworkUpdates…commentEntityPayload`, joined on `commentKey`).
- **Offline player (added 2026-12-15).** A download opens in the **real player webview**:
  `WebViewStore.openDownloaded` loads `ytadless-offline://m.youtube.com/watch?v=ID`.
  - `OfflineSchemeHandler` (Web/) serves the page (`YTAssets/scripts/offline/`), the details, the
    images and the MP4, with Range support from YTCore `ByteRange`, capped at 4 MiB per answer. It is
    registered on the player configuration only.
  - Router allows that URL in the player role only.
  - The page copies mweb's player skeleton, so layout.js modes, player-bridge, background play, PiP
    and the queue work unchanged.
  - It assigns `ytInitialPlayerResponse`, so hooks.js emits `playerResponse` for videoMeta and the
    lock screen.
  - It renders the details as text only. When they weren't saved, it gets a stub with
    `savedAt: ""` and shows a note.
  - **Indicator:** a "Downloaded" badge above the title, plus a "Downloaded" capsule in place of the
    header's download button.
  - `session.request` stays the canonical m.youtube.com request, so history and SponsorBlock see a
    normal id.
- **The tab.** `DownloadsView` (Debug/) shows progress or the failure reason:
  - Tap a saved video to play it in the player; the Debug panel closes. Tap a failed one to retry.
  - Swipe to delete. The long-press menu has Play, Share, Retry, Cancel and Delete.
  - Files › YTadless › downloads shows the same files.

## 7. Testing strategy (details and commands in CLAUDE.md)

| tier | runs where | covers |
|---|---|---|
| 1. `swift test --package-path Core` | Linux/WSL | Router (+TestVectors), bridge decoding (+TestVectors/bridge), JSCommand encoding, ScriptManifest (every file exists; order), RuleCompiler (conversions, WebKit-subset validation, **all shipped rules compile with zero diagnostics**), PlaybackState reducer, presentation state machine and geometry |
| 2. `cd js && npm test` | Linux/WSL, Node + jsdom | every injected script, loaded by the harness in manifest order into a simulated page with a fake bridge, fetch and XHR; fixture-driven ad tests (§6.1); router click and history tests against TestVectors; background resume-policy tables; media-session against a mocked `navigator.mediaSession`; layout.js against a DOM fixture |
| 3. Device checklist | iPhone | WebView, audio, PiP, lock screen, gestures, sign-in. Short list in CLAUDE.md |

`xtool dev build` is the only type check for the app target, and no unit tests run there, so app
code stays thin.

## 8. Build order

### Phase 0: Foundation (one session, sequential). **Must merge before A–D start.**

1. `git init`; commit the scaffold. *(done: `98f82f2`)*
2. Create `Core/` (YTCore, YTAssets, YTCoreTests). The app package depends on it. Both build and test.
3. Write every §5 contract: Swift types with real implementations for Bridge, Scripts,
   PlaybackState and ScriptConfig; signature-only stubs returning safe defaults for Router
   (`.allow`), ContentRules (empty list), and Presentation geometry.
4. `manifest.json` with the 10 file entries (the prelude, #0 in §5.1, is generated and always first); `bridge.js` complete; every other script a stub IIFE
   wrapped in `guard` with an owner header; a minimal `player-bridge.js` (find the video; emit
   `playback`/`videoMeta`; handle play/pause/seek/state); empty rule files with format headers.
5. App: `AppServices` builds `PlayerSession`, `BridgeEventHub`, `WebViewStore` (two webviews,
   shared `WKWebsiteDataStore.default()`, the final config flags from D14, scripts injected from
   the manifest, handler → hub, `send` through `callAsyncJavaScript`, `open`/`close`),
   `MediaCoordinator` stub, `DebugEntryView` stub (B's UI slot), and `PlayerLayoutView` stub
   (browse full screen; the player container is always in the tree and is shown as an overlay
   only when `request != nil`, D2). Add the file-sharing keys to Info.plist.
6. `js/`: `package.json` (`"type":"module"`, `"test": "node --test"`, jsdom), `harness.mjs`
   (§5.7: `createPage({role, url, html?, …})`, `loadManifestScripts`, `runInline(src)`, fake
   `webkit.messageHandlers`, `fakeFetch(routes)`, `FakeXHR`), and `smoke.test.mjs`: every
   script loads in both roles with no `scriptError`, `ready` is posted, and the
   `var ytInitialPlayerResponse = …` trap fires in the harness.
7. `TestVectors/routing.json` (≥25 cases), `TestVectors/bridge/*.json` (one per message type),
   `TestVectors/commands.json` and `TestVectors/prelude.json` (§5.8).
8. Done when `swift test`, `npm test` and `xtool dev build` are green, and m.youtube.com still
   loads and plays inline on the device. Message flow is covered off-device by the smoke test and
   the decode tests; on device it first becomes visible when B's Debug log lands. Then tag `phase0`.
   Expect browse to need a tap on YouTube's play button: D14 sets `.all` for browse, and Router is
   still the `.allow` stub, so videos open in browse rather than the player. That is expected, not
   a regression.

### Phase 1: four parallel modules (separate worktrees from `phase0`)

| module | owns (§4) | delivers | first device spike | done when |
|---|---|---|---|---|
| **A. Ad filtering** | hooks.js, player-ads.js, feed-ads.js, rules/, YTCore/Rules, js/tools, ad fixtures | §6.1 complete; `capture.mjs` (anonymous fixtures via Node fetch with an iPhone Safari UA: watch HTML → `ytInitialPlayerResponse`/`ytInitialData`, innertube `player`/`get_watch`/`browse`/`search`, `reel_watch_sequence`); ≥3 videos with ads, one Short, home and search feeds; `report.mjs` | (after B's rule loader merges) S-B2 `:has()` in `css-display-none` | tests green; on device, no pre-roll or mid-roll on 5 ad-carrying videos; no promoted tiles on home or search; `ad-skip-fallback` stays at 0 |
| **B. WebView, routing, debug** | Web/, Debug/, YTCore/Routing, router.js, debug.js | §6.2: Router, router.js, delegates, content-rule loader with last-good fallback, UA, Debug log and Capture | S-B1 Google sign-in in the webview; S-B2 rule-list compile on device | routing vectors green; on device, every tap path (thumbnail, title, Shorts shelf, search result, notification, shared youtu.be) opens the player and browse stays put |
| **C. Player UI** | Player/, YTCore/Presentation, layout.js | §6.3 | S-C1: a playing WKWebView keeps playing through frame and scale animations and survives mini ↔ expanded with no reload | gestures and modes work on device; no pause or reload on any transition; landscape full screen |
| **D. Media** | Media/, YTCore/Playback (helpers), player-bridge.js, background.js, media-session.js | §6.4 | **S-D1 first** (what WebKit shows in Control Center with and without our Media Session), then S-D2 background and lock, then S-D3 PiP | the checklist's background, lock, PiP and lock-screen items pass, including after 10+ min locked |

Any module that needs a device run builds with `xtool dev build`, then asks you to run
`! xtool dev run`. Every worktree uses the same bundle ID (D20), so installs replace each other and
the login survives.

```bash
# after Phase 0 is committed on main and tagged phase0
git worktree add ../YTadless-A -b module/a-adblock phase0
git worktree add ../YTadless-B -b module/b-web     phase0
git worktree add ../YTadless-C -b module/c-player  phase0
git worktree add ../YTadless-D -b module/d-media   phase0
# then, in each: claude  → "Implement Module X per PLAN.md §8; stay inside your owned paths."
```

### Phase 2: Integration (sequential)

Merge in this order: **B → A → D → C**. B makes the others testable on device: rules applied,
routing, debug log. Paths are disjoint, so merges should be conflict-free; a conflict means an
ownership rule was broken. After each merge, run `swift test`, `npm test` and `xtool dev build`,
then the relevant checklist items. Finish with the full checklist and a CLAUDE.md update for
anything learned.

## 9. Risks and open questions

| risk | likelihood | mitigation |
|---|---|---|
| YouTube's 2026 Premium gating defeats background play in web clients (F10) | **high** | every known countermeasure lives in background.js; check Brave's `brave-video-bg-play*` for new tricks; PiP still works as a fallback |
| Google blocks sign-in inside embedded webviews | medium | Safari UA token (S-B1). If it still blocks, try signing in at `accounts.google.com/ServiceLogin?continue=https://m.youtube.com/` with the full Safari UA. Last resort is undecided |
| YouTube moves ads server-side (SSAI) or adds the attestation and "network machine" checks uBO already fights on www | medium, growing | the ad-skip fallback covers SSAI-ish cases; RULES speak uBO's dialect so fixes port fast; the fixtures show what changed |
| YouTube grabs a pristine `fetch`/`JSON` from a fresh iframe (uBO's `trusted-prevent-dom-bypass` on www) | low on mweb today | hooks.js also patches `HTMLIFrameElement.prototype.contentWindow` if this shows up |
| WebKit Now Playing interplay (F12) | medium | Media Session first; native fallback only after S-D1 |
| A native tap → `callAsyncJavaScript` doesn't count as user activation for PiP | low–medium | in-page PiP button fallback |
| Two webviews in one app: anything playing in browse pauses the player (F13) | medium | D14: browse requires a user action for all media, and every video link routes away |
| Builds on `/mnt/c` are slow (9P filesystem) | low | optional: keep the repo under `~/` in WSL |
| Free Apple ID: app expires after 7 days; App ID limits | if applicable | one bundle ID; re-run `xtool dev run` weekly |

## 10. Sources

- xtool `Sources/PackLib/{PackSchema,Planner,Packer}.swift`: github.com/xtool-org/xtool
- uBO filters: github.com/uBlockOrigin/uAssets `filters/filters.txt`, `filters/quick-fixes.txt`
- EasyList: github.com/easylist/easylist `easylist/easylist_specific_hide.txt`
- WebKit content blockers: `Source/WebCore/contentextensions/ContentExtensionParser.cpp`, `ContentExtensionError.cpp`; `loader/ResourceLoadInfo.cpp`
- Brave: `brave/adblock-resources` `resources/brave-video-bg-play*.js`; `brave/brave-core` `ios/brave-ios/.../Paged/MediaBackgroundingScript.js`
- Apple forums: [PiP on background from inline WKWebView](https://developer.apple.com/forums/thread/819235), [WKWebView background audio](https://developer.apple.com/forums/thread/781787), [hide WKWebView lock-screen controls](https://developer.apple.com/forums/thread/785925)
- [MPNowPlayingInfoCenter not working with WKWebView playback](https://kiwix.lema.org/stackoverflow.com_en_all_2023-11/questions/35208744/mpnowplayinginfocenter-not-working-with-wkwebview-playback)
- [9to5Google: YouTube background playback workarounds not working (2026-02-02)](https://9to5google.com/2026/02/02/youtube-background-playback-workarounds-not-working-third-party-browsers/)
