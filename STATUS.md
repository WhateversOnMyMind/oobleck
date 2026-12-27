# Status

**2026-12-27, error sweep (in v1.2.0):** fixed a premature end of stream counting as "watched" and auto-advancing;
errors that do not stop playback (such as a subtitle file failing) reopening the stream; a download cancelled during
its subtitle fetch coming back as done; synced episodes missing from the saved list; an empty site answer wiping the
saved list; quality changes blocking automatic Korean subtitles; late player callbacks after leaving the player; a
plain message replacing the "Start over" / "Undo" button; held N, F or Esc repeating.

**2026-12-27, v1.2.0:** automatic subtitle sync (`lib/core/subtitles/auto_sync.dart`). A Korean or imported
subtitle is re-timed against the English track using timestamps only; no match (or fewer than 40 lines, as with a
signs-only track) leaves it as it was. Undo is remembered per episode, and the manual offset on a synced track is a
per-episode nudge. Checked with generated subtitles (`test/auto_sync_test.dart`) and through the real player
(`test/player_session_test.dart` with `OOBLECK_PLAYBACK=1`). **Not checked on real fansubs or a phone.**

**2026-12-26, v1.1.2:** reported: anime stopped right after switching from Wi-Fi to mobile data (manga was fine).
Cause found in the player: it reloaded a failed stream three times with no delay, all while the network was still
changing, then gave up. It now spaces up to six reloads over about a minute, keeps the position across failed
reloads, reloads a stream stuck buffering for 20 s, and times out a dead connection after 15 s. Checked with
`OOBLECK_PLAYBACK=1 flutter test test/network_drop_test.dart` (30 s outage against a local server). **Not checked
on a phone or against the live site.** If it still fails on mobile data from a fresh start, the carrier is probably
blocking the video host: note the on-screen message and check Settings, Diagnostics.

**2026-11-29, v1.1.1:** manga sync (library, categories, read marks, reading place, History removals). The sync
worker is redeployed with it; its manga tables are created on first use. Checked by server tests, engine tests and
an end-to-end two-device test against the worker; on the emulator the build runs and the sign-in sheet shows the
new text, but a signed-in sync on a device was not tried yet (needs a real account).

**2026-11-27, v1.1.0:** the manga reader (11toon source, library, history, downloads, paged and long-strip
reading), 2x while the right half of the player is held, and extra-dark brightness on phones. Checked on an Android
15 emulator before release: online chapters load, pages turn, the end card leads to the next chapter, the darkest
brightness works, and holding the right half shows the 2x badge with playback running about twice as fast.

**2026-11-27, v1.0.2:** a review of the sync, localization, resume and gesture work found no crash-level bugs;
the fixes are in v1.0.2 (see RELEASE_NOTES.md). The sync worker code is hardened (per-address login limits,
account and row caps, session expiry) but **the live worker still runs the old code until it is redeployed**:
`cd server && npx wrangler deploy` (the new `attempts` table is created on first use).

Everything in PLAN.md M0 to M7 is implemented. The cloud build sandbox could not reach the live site, so the
first run was built against hand-written `SYNTHETIC` fixtures.

**2026-11-12 (local run):** the live site *is* reachable with plain HTTP from the owner's machine. The source
chain was checked live up to the decrypted stream URL, real responses are saved in `test/fixtures/anikoto/live/`
(see its README), and `test/anikoto_live_fixtures_test.dart` runs the parsers and extractors against them.
- Live chain: search → show page → episode list → server list → embed URL → megaplay embed → `getSources`
  → AES decrypt with the bundled key → `master.m3u8` URL. **All match PLAN.md.**
- Fixed: home cards link to episodes (`/watch/<show>/ep-7`), so every card got the slug `ep-7`. Sections
  collapsed to a few cards, and tapping one opened a non-existent show. Slugs now come from the segment after `/watch/`.
- Fixed: the synopsis included the "[more]" toggle text.
- Added: intro/outro from `skip_data` in `/ajax/server?get=` as a fallback when the extractor gives none.
- Seen live: all four servers (HD-1, HD-2, Vidstream-1, Vidstream-2) are on megaplay.buzz; Vidstream-1 uses a
  `/videojs/` embed with the same `getSources` endpoint. No vidtube.site embed was seen, and Kiwi was not checked.
- **Verified on Windows (owner's PC, CI build of `4c915c2`):** streaming playback from megaplay works, and Anime4K
  runs (the player reads mpv's `vo-passes` after a preset is picked and reports it in a toast).
- Fixed: downloads were 13-second "videos" that ended at once, so auto-next skipped to the following episode.
  Megaplay's CDN puts a 1x1 PNG header before each TS segment; ffmpeg then remuxed the joined file as PNG frames.
  Segments are now unwrapped to the first TS packet and the remux forces MPEG-TS input. Downloads made before
  this fix are broken: delete and re-download them
- Fixed: re-signing an already signed URL left a literal `$1` in the path (`master.m3u8$1?token=`), so every stream
  failed with 404. Found from the in-app log.

## Done (with tests: `flutter test`, all passing)
- **M0** Scaffold, lints, CI (`test`, `windows`, `android`, release on `v*` tags), README
- **M1** Source layer: search / show / episodes / servers / embed; Megaplay (AES, URL signing, key refresh),
  Vidtube, Kiwi; server preference; diagnostics screen. Fixtures in `test/fixtures/anikoto/` (all SYNTHETIC)
- **M2** Home (Continue watching + sections), search, show page (sub/dub, watched ticks, progress bars, filler tags,
  downloaded marks, multi-select and batch download sheet), skeleton loaders and error/empty states
- **M3** Player: custom controls, resume + "Resumed at … · Start over", progress saved every 5 s and on pause/exit/background,
  quality (HLS variants), server, sub/dub, speed, all subtitle tracks, style + sync offset (saved per show),
  aniskip + source intro/outro, auto-next, gestures (Android) and keyboard shortcuts (desktop)
- **M4** Downloads: own HLS downloader (AES-128, retries, re-sign on 403, resumable parts), plain MP4 ranged resume,
  persistent queue, concurrency limit, server fallback, Android foreground service, optional ffmpeg remux.
  **Downloaded tab** (was Library): poster grid, show page with episodes, one tap plays offline, delete, storage used, "Get more".
  Posters are cached to disk and metadata is stored in the database
- **M5** Subtitles: file import, SMI to SRT, CP949 decoding, Anissia finder (endpoints verified live 2026-11-11),
  attachment importer (direct, zip, Tistory-style links, Google Drive), browser + file fallback, OpenSubtitles (optional)
- **M6** Anime4K: bundled shaders, presets A/B/C Fast and HQ (chains verified against the repo)
- **M7** Settings, empty/error states, README
- Player picture mode **Fit / Zoom to fill / Stretch** (button on the control bar, key Z), saved per show, for 4:3 shows such as
  Evangelion (1440x1080). Android subtitles are now sized from the screen height (same rule as mpv on desktop) instead of
  media_kit's sqrt(area/1080p), which made them ~10 dp on phones
- Fixed: resuming showed "Resumed at 13:46" but played from 0:01. mpv's per-file `start` option did not take on
  the site's HLS streams, and a reload during start-up reset to 0:00. The player now seeks once the stream is
  seekable, confirms the position (retrying), and only then shows the toast (`resume_seek.dart`, tested with a fake player)
- Fixed: double tap on phones always skipped forward. The side was read from the single-tap recognizer's `onTapDown`,
  which does not fire when the double tap wins, so a stale position decided. It now comes from `onDoubleTapDown`:
  left 40 % back 10 s, right 40 % forward 10 s, middle play/pause (`tap_zones.dart`, widget-tested)
- **Korean UI**: first launch asks English / 한국어 (pre-selects Korean on a Korean phone), remembered in settings,
  changeable in Settings > Language. Every screen, dialog, toast and player message is translated
  (`lib/app/strings.dart`); Flutter's own widgets follow via `flutter_localizations`. Not translated: the developer
  diagnostics log, the Megaplay key settings, and error text that comes straight from the site
- **iOS**: `ios/` project; CI builds an unsigned IPA on macOS (`oobleck-ios` artifact, first build green
  2026-11-12). Phones draw subtitles in Flutter like Android; downloads go to the app's Documents folder (visible in
  Files). **Not tried on a real iPhone**: install needs sideloading with the owner's Apple ID (see README)
- Library tab renamed **Downloaded**; **Sign in** button at the top right of Home (shows the user ID once signed in)
- **Watch-history sync** (optional): Settings → Sync → Sign in / Create account (user ID + password only). Syncs on launch,
  when the app comes back, after the player closes, every 10 min and on "Sync now"; newest progress per episode wins,
  "Clear watch history" reaches other devices. Server: Cloudflare Worker + D1 in `server/` (tests: `node --test`, and
  `test/sync_test.dart` runs the app against the real Worker code). Deployed 2026-11-12 to the owner's Cloudflare
  account (D1 `oobleck-sync`, APAC); live smoke test passed (register, sync, wrong password 401, delete account).
  Redeploy: `cd server && npx wrangler@4 deploy`. CI builds include the server address from the `OOBLECK_SYNC_URL`
  repository variable, so the sign-in dialog only asks for user ID and password

## Verified automatically (beyond unit tests)
- `playback` CI job (real libmpv): plays a public HLS stream, seeks, changes speed, accepts the subtitle and Anime4K
  mpv properties; and drives the real `PlayerSession` through the **offline path** (downloaded file, sidecar
  subtitles auto-selected, resume at the saved position with the toast, per-show sync offset, progress saved).
  Run locally with `OOBLECK_PLAYBACK=1 flutter test test/playback_smoke_test.dart test/player_session_test.dart`.
- ffmpeg remux test (real ffmpeg); OpenSubtitles request/login/download flow against fixtures shaped like the v1 docs.

Note: the `playback` CI job has not yet completed on a GitHub runner (its apt step could not reach Ubuntu's mirrors
in two attempts). The same tests pass locally with libmpv 0.37 + ffmpeg. The job is non-blocking.

## Still needs a real device or the live site (cannot be automated here)
- Long sessions on the live CDN: playback works on Windows; if a stream ever stops mid-episode with HTTP 403 in the
  log, segments need per-request tokens and the player needs a local re-signing proxy
- Android: foreground service notification, Anime4K with `mediacodec-copy`, Flutter-rendered subtitles
  (libass needs a bundled font on Android, so Android uses Flutter text; ASS styling is desktop-only for now)
- OpenSubtitles with a real API key (the account-login requirement for downloads is unconfirmed)
- Windows fullscreen toggling, and the custom controls' layout/gestures (no UI test drives them yet)

## Manga reader and comfort pass (branch `manga-reader`)
- **Manga tab** (11toon, checked live 2026-11-27): Library (categories, sort, filters, grid/compact/list, multi-select),
  Updates (new chapters of library series, grouped by day), History (swipe to remove, resume), Browse (latest, popular,
  completed, daily picks, 31 genres with multi-select, title and author search)
- **Series page**: add to library with Undo, chapter sort/filter, multi-select (read/unread, bookmark, mark previous read,
  download/delete), per-series reading mode, categories, open in browser, Continue / Start reading button
- **Reader**: webtoon long strip that flows into the next chapter, vertical with gaps, left-to-right, right-to-left;
  Automatic picks strip or pages from the first image. Tap zones (5 layouts, invert), pinch and double-tap zoom, page
  slider, keyboard and volume keys, swipe past the end card for the next chapter, dimming, grayscale, keep screen on,
  fullscreen, incognito, save page as image. Position saved per chapter
- **Site address**: when 11toon does not answer (moved, or blocked on this network), the app looks up the current
  address on Namuwiki's 일일툰 article, checks it and switches to it. Settings > Manga reader shows the address in use
  and has "Find current address"; an address typed there is never replaced automatically. Live check:
  `OOBLECK_LIVE=1 flutter test test/toon11_live_test.dart` (add `OOBLECK_TOON11=http://host:port` to test another address)
- **Error screens** have a Details button with the technical message (DNS, reset, certificate, HTTP code)
- **Page images**: each page and its mirror get one quick try in turn (12 s without data counts as failed), and a
  host that just failed goes last for the next pages, so a blocked image host costs seconds once instead of minutes
  per page. The reader opens after at most 6 s even if the first image is slow; failed pages show Retry and Details.
  Page sizes for the automatic layout are read from the file header (JPEG/PNG/GIF/WebP), so opening a chapter no
  longer goes through the image decoder. Anything that is not an image (an error page served as 200) is rejected
  before decoding, and a page that takes over 20 s to decode shows an error.
  Tests: `test/page_fetch_test.dart`, `test/image_header_test.dart`
- **Online chapters stuck loading (fixed)**: the page cache never returned a downloaded page, because its
  clean-up callback returned the request itself and the request waited on itself. Downloaded chapters were not
  affected. Reproduced on an Android 15 emulator and on desktop; regression test in `test/page_cache_test.dart`
- **Brightness, much darker than the phone allows**: the player's left-side swipe and a Brightness slider in the
  reader's settings (phones) go past the backlight minimum: the backlight stays at its lowest and a black layer takes
  over, down to 1 % (a tenth of the picture still shows, never black). The reader's setting is remembered, "Use
  phone's" hands brightness back, and leaving the reader restores the phone's own. Checked on an Android 15 emulator;
  tests in `test/dimming_test.dart`
- **Downloads**: queue with pause/resume, resumes at launch, offline reading, "delete read chapters"
- **Upscaling**: GPU FSR 1.0 based upscale + sharpen, on by default, strength in reader settings
- **Comfort pass (whole app)**: Esc / mouse back closes pages; hover rings and full-title tooltips on cards; right click
  works like long press; Home rows drag with the mouse and keep their position; Search keeps its query, has recent
  searches and `/` or Ctrl+F; show page with sticky Play bar on phones, sort and jump to episode, range selection
  (long press then long press, or Shift+click), watched marks with Undo; Downloaded sort and storage summary; Settings
  hints; player screen lock on phones and 48 dp bar buttons; destructive confirms are red and never confirmed by Enter
- Fixed in review before merge: chapter read marks and new chapters not refreshing on screen, the reader throwing on exit
  (wake lock and fullscreen stayed on), mouse wheel zooming the strip on Windows, a failed next chapter cascading
  through the rest, downloads not resuming after restart, pause/delete during a download being overwritten,
  half-written pages after a crash, stale Browse pages after a reload
- **Not yet tried on a device**: the reader and upscaler on a real GPU (Android GLES could show the upscaled page
  upside down; turning upscaling off is the workaround), the phone player lock. Unit and widget tests cover the
  logic, storage, 11toon parsing (fixtures + live test) and the main screens

## How to test each feature
- Manga: Manga tab > Browse, open a series, tap the heart (Library), tap Start reading. In the reader tap the
  middle for the menu (mode, upscale, settings), the edges to turn pages. Long strips continue into the next
  chapter. Library > refresh checks every saved series; new chapters appear in Updates
- Manga offline: series screen > download icon (next 5 / unread / all) or a chapter's download button; Manga >
  download icon shows the queue. Pages are saved under Pictures/Oobleck Manga
- Upscaling: reader menu > Sharpen and upscale (on by default). Visible on small-resolution pages shown on a big screen
- 11toon live check: `OOBLECK_LIVE=1 flutter test test/toon11_live_test.dart`
- Library: download an episode from a show page (download icon), open the Downloaded tab, tap the poster, tap the episode, turn Wi-Fi off
- Double tap (phone): left side goes back 10 s, right side forward 10 s, middle pauses
- Resume: watch a minute, back out, reopen: toast "Resumed at …"; Home shows it under Continue watching
- Korean subs: automatic. Open an episode and a Korean fansub is found, saved and turned on ("Korean subtitles · <fansubber>"); downloads save it next to the video. Manual fallback: CC > Search Korean subs manually. Live check: `OOBLECK_LIVE=1 flutter test test/korean_auto_live_test.dart`
- Subtitle sync: CC > Style & timing, in ms (G / H keys, Shift for 1 s). Saved per season, applied to Korean/imported subtitles only
- Anime4K: CC bar sparkle icon

## Blocked / TODO
- `TODO(blocked)`: Kiwi not checked live; OpenSubtitles needs a user key
- Android signing: add the `ANDROID_KEYSTORE_BASE64` and `ANDROID_KEYSTORE_PASSWORD` repository secrets (see README); until then CI warns and uses a throwaway key
- CI is pinned to Flutter 3.47.9. Flutter 3.50 (stable since 2026-11-11) broke `analyze` (material.dart
  deprecated in favour of `material_ui`) and the Android build (needs AGP 9.1.1+); upgrading is a separate task
- Local dev: Flutter 3.47.9 is installed at `C:\Users\PC\flutter` (analyze + test work). A local Windows build
  also needs Visual Studio with "Desktop development with C++" and Windows Developer Mode (plugin symlinks);
  CI builds the Windows and Android artifacts
