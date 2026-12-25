# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Releases are cut by pushing a `vX.Y.Z` tag (see `.github/workflows/release.yml`);
each release's notes also appear on GitHub Releases. New work lands under
`## [Unreleased]` and is moved under a version heading when the tag is cut.

## [Unreleased]

## [1.0.12] - 2026-12-25

### Added

- **Movies and Series load their category list first.** Switching to a VOD tab no longer downloads
  the whole catalogue before the category picker is usable: a cold tab fetches and caches the
  provider's categories, shows a "Choose a category to load movies/series" prompt, and downloads only
  the category the viewer selects. A cached catalogue still opens immediately and an explicit "All
  categories" choice keeps the old full-catalogue behaviour.

### Fixed

- **VOD categories appear as soon as the tab opens, even on a warm catalogue whose
  category cache was empty.** A cached movie/series catalogue with no stored category rows used to keep the
  picker stuck on "All categories" until the user pressed Refresh; a warm load now repairs the empty
  category list from the provider (without re-downloading the items) and caches it for the next start.

- **The previously cached guide stays on screen while a startup guide refresh runs.** When the EPG
  was due at launch, the live list loaded but its cached programme lines stayed blank until the
  refresh finished, because the now/next read was sent only after `LibraryRepository.load`
  scheduled the refresh and queued behind the guide's single-connection write transaction. The
  cached guide is now requested before the load starts, so it appears with the channel list and
  is replaced when the new guide lands.

- **Android HLS channels no longer get stuck in a reconnect loop.** When a live reload on the
  current ExoPlayer stayed in buffering (notably on HLS, including a channel that never rendered
  after a zap), retrying the same engine kept stalling while leaving and re-entering playback
  started at once. From the second consecutive reconnect attempt the Android player now builds a
  fresh engine with the re-resolved locator and current settings (replacing an adopted preview
  engine in place), matching the fresh open that already worked.

- **VOD tabs no longer freeze the TV into an ANR while saving a catalogue, and categories stay
  usable during a guide refresh.** Saving a whole VOD catalogue (tens of thousands of rows) used
  to be sent as one sqflite batch — one giant platform-channel message encoded on the UI thread
  and decoded on Android's main thread, which froze input for over five seconds and got the
  process killed — and the background EPG replace held the single database connection for the
  whole ingest, so opening Movies/Series during a guide refresh waited on it too. Bulk media,
  channel and outbox writes now flush in bounded 500-row batches, and guide refreshes stage rows
  under a fresh generation in short transactions before flipping the active generation atomically
  (schema v20), so reads keep serving the previous guide and never queue behind a long write.

- **Android TV no longer hangs on a black screen when the app is reopened from a cached process.**
  Android's `sqflite` keeps native database connections in a process-wide map, so the next
  `FlutterActivity`/`FlutterEngine` in the same process reuses the old connection. When the
  previous isolate was killed mid-transaction (page read, watch-outbox write, background
  backfill), release builds left that connection inside `BEGIN`, and every statement of the new
  isolate queued behind it forever — `main()` never reached `runApp`. `AppDatabase.open` now
  opens with `rollbackActiveTransactionOnOpen: true`, rolling a stale transaction back before
  the first query, so the launch spinner appears immediately and the library loads normally.

- **Android TV player focus and toggle states are independent.** Every focused control (icon
  buttons, text chips, volume chip) now carries the white 2 dp focus ring over a lifted neutral
  chip; the horizontal volume slider/scrubber keeps its own focus marker. Random-zapping and
  auto-switch (bolt) show the enabled state separately with the filled `accentFill` background and
  a white glyph, so their on/off state stays readable whether or not the remote is resting on the
  button.

- **Windows VOD no longer hangs on the list's resolving bar when the first clip is opened.** The
  player launch awaited the saved-position query and two keychain preferences without a bound, so a
  background guide/catalog write holding the single SQLite connection (or a stalled keychain read)
  kept the resolving line running and the player never opened until the app was restarted. Those
  side reads now run in parallel and are capped at 1.5 s, the route opens immediately with defaults,
  a late resume lookup is applied once it lands on the shared player, and the stream-proxy lookup
  has its own 3 s cap.

- **Android TV: Down from the top-row actions (Help/Refresh/Sources) follows the normal content
  order again.** The AppBar's Down handler focused the live tab's search cell unconditionally; in
  VOD/Series that node is not mounted, so Down was swallowed until focus was moved to the profile
  avatar. Now Down lands on the Live/Movies/Series tab row when it is drawn, and only falls through
  to the search row when that row is hidden; the Movies/Series search cell gained its own focus
  node for that fallback and returns Up to the tab (or AppBar when hidden).

## [1.0.11] - 2026-12-15

### Added

- **Localization scaffold and a Language setting (System / English / Русский).** The UI now has a
  real translation layer — `flutter_localizations` + generated `AppLocalizations` from
  `lib/l10n/app_en.arb` (template) and `lib/l10n/app_ru.arb`, configured in `l10n.yaml`. The language
  is a device preference (`app_language`, default *System* = follow the device locale, English
  fallback): Settings has a **Language** tile that cycles System → English → Русский and switches the
  whole UI at once through the `appLanguage` notifier the root `MaterialApp` listens to; boot reads
  it before the first frame. **Settings, Help & about, the profile picker (with the avatar menu) and
  the update flow are localized** — every Settings tile, its subtitle, the trailing values (On/Off,
  enum labels, the seek-step seconds, the "n of m" player-controls count via ICU placeholders) and
  the Proxy server dialog; Help & about (intro/fork paragraphs, every link card and its semantics
  label, the update track/pick-update/return-to-release cards); the profile picker ("Who's
  watching?", hints, manage mode, create/delete/switch dialogs with ICU plural, PIN menu) and the
  avatar menu's items; the profile PIN dialog (`pin_entry.dart` — prompts, errors, cooldown, keypad
  accessibility labels); the Sources screen (`sources_screen.dart` — card badges and capability
  chips, delete dialog, add/edit source form with its field specs and validation errors, and the
  Metadata settings screen); the per-source settings screen (`source_settings_screen.dart` — sections
  and categories with bulk buttons, catch-up overrides and their validation, buffer/dwell/refresh
  tiles with localized enum labels mapped in the screen, EPG guides editor, M3U→Xtream upgrade
  offer, Xtream stream format/direct link tiles); Cloud sync (`cloud_sync_screen.dart` — server
  row/schema banners, server setup form, pairing/pairing-code UI, profile picker, E2EE status
  lines, push/pull/forget/restart dialogs and the generic/cloud error messages via
  `friendlyCloudError(..., l10n: ...)`), the authorise-another-device screen
  (`connect_device_screen.dart`), Diagnostics (`diagnostics_screen.dart`), the EPG grid
  (`epg_grid_screen.dart` — app bar, jump-to-now, no-guide detail bar, programme details dialog,
  cell semantics), the first-run empty state in `home_shell.dart`, and the channel-list chrome
  (`channel_list_chrome.dart` — content tabs, category dropdowns, the multi-category sheet and
  the media sort dropdown), the live tab (`live_tab_view.dart` — programme labels, preview
  hints/badges, catch-up sheet, phone preview sheet, channel-row semantics) and the media tab
  (`media_tab_view.dart` — Continue watching rail, movies/series empty/error states, details
  sheet with metadata status and seasons/episodes browser), the channel list screen
  (`channel_list_screen.dart` — AppBar actions/tooltips, Favorites/multi-select category titles,
  live/media status lines, Back-to-exit and playback error snackbars, search hints, toolbar
  tooltips, zap quick-list categories), the embedded player overlay
  (`player_overlay.dart` — control tooltips/semantics, stream information card, track/speed/aspect
  menus, EPG lines, reconnect chip, playback-error actions, LIVE badge), the live zap controller
  (banner messages, quick-list empty labels and badges, auto-switch chip, default range label —
  English defaults kept when no `AppLocalizations` is supplied) and `SourceErrorView`; native
  surfaces follow the OS locale: the Android Compose player/mini-player reads
  `values/strings.xml` + `values-ru/strings.xml` (`PlayerControls.kt`, `ListMenu.kt`,
  `InfoPanel.kt`), and the Windows GDI overlay loads Russian strings in
  `windows/runner/flutter_window.cpp` when the Windows display language is Russian (menus, stream
  info, EPG next line, loading/empty states, playback-error panel, reconnect/LIVE badges, aspect
  label, go-to-live, tray menu). The iOS player plugin remains English;
  plus every update
  prompt/dialog/snackbar (`update_flow.dart`,
  `developmentReleaseDialogText` takes the `AppLocalizations`). The remaining
  screens, the Android Compose player and the Windows overlay follow in the same branch.

- **Player controls screen localized.** Settings → Player controls (its app-bar title, Transport /
  Buttons headings, every row title and description, the seek-step row and the On/Off trailing
  values, and the footer note) now follows the app language; `playerControlTitle` keeps its English
  strings for unit tests and the screen maps the labels itself.

### Fixed

- **Russian labels fit and the native Windows player matches the list's buttons.** The VOD sort
  dropdown widened from 150 px to 200 px so «Сначала старые» / «Как у провайдера» no longer
  ellipsize. The Windows GDI overlay now honours Settings → Player controls (`hiddenControls` sent
  on `setControlState`): before, a channel opened from the EPG (which uses the native HWND surface)
  still drew the Volume bar and Stream info that were switched Off, while the player opened from
  the channel list (embedded Flutter overlay) hid them. Exiting the Windows native player now
  releases any capture held by a native child window, hides the surface and returns
  foreground/keyboard focus to the Flutter view, and the channel list retries focus restoration
  briefly across the route-pop frame so profile/menu shortcuts work again without opening another
  screen first. The GDI overlay's Random / auto-switch buttons now draw the same filled Material
  shuffle/bolt glyphs and pressed/focus colours as the embedded Flutter overlay (bundled
  `MaterialIcons-Regular.otf` loaded privately, MDL2 fallback), so the two Windows player surfaces
  look identical for the same channel. Exiting the native player releases any capture held anywhere in
  the native child chain and hides the surface, and the runner applies `setAlwaysOnTop` via a posted
  message instead of calling `SetWindowPos` synchronously from the platform-channel callback (the UI
  thread could deadlock in `NtUserSetWindowPos`). The profile avatar is now an `IconButton` like the
  AppBar actions and opens the menu through the same `showProfileMenu` path as MENU/F10 (avoiding a
  stale `PopupMenuButton` position cache after the player route closes), with diagnostics logged for
  avatar pointer/tap events and menu open/close.

- **The Windows native player (EPG path) matches the embedded overlay and no longer loses mouse or
  keyboard input.** The bottom bar's EPG/identity geometry and fonts now follow the Flutter overlay's
  pointer metrics and scale with the display DPI; the programme range is measured instead of clipped
  in a fixed 110 px slot, and the cursor identity row is pushed when the native surface opens, so the
  bottom bar looks the same from the first frame. The channel position (`1/37`) and the red transient
  mode message sit near the middle like the Flutter `Expanded`/`Flexible` row, and the Random /
  auto-switch status chip (shuffle marker, autorenew + countdown) stays on screen both with the
  chrome hidden and while the channel info is shown, drawn with antialiased corners over the bar.
  The Reconnecting indicator is a centred chip at the top instead of a badge in the top-right info
  cluster. Ctrl+R / Ctrl+Z reach the native surface, the fullscreen back button resolves on mouse-up
  (no stray avatar-menu click on the release), and `setAlwaysOnTop` is applied from a posted message.

### Changed

- **Linux is out of the build entirely.** No CI job builds, tests or packages it any more: the
  `Build Linux AppImage` job is gone, the required `Analyze & test` gate now runs on **Windows** (the
  platform this fork ships) instead of ubuntu, and the Lua OSD layout check that only existed for the
  Linux overlay went with it — that overlay had no build to test. The `linux/` code and
  `tool/package_linux_appimage.sh` stay in the tree for a local build; nothing Linux is published and
  `update.json` carries no `linux` key, exactly as `release.yml` already documented.

### Fixed

- **An in-app Windows update no longer ends with the old version still running.** Two things broke
  it: Windows Installer replaces a packaged file by version and keeps an unversioned one that looks
  newer, so a 1.0.10 MSI replaced `iptvs.exe` and left `data\app.so` at 1.0.9 — the packaging script
  now emits `<RemoveFile On="install">` for every file without a version resource, verified against
  a real upgrade; and the updater treated the intermediate elevation wrapper as success even when
  the UAC prompt was declined, so the app said "the app will restart", closed, and installed
  nothing — the helper now writes a started marker as its first act, the app waits for it, and on a
  refused elevation it stays open and says the update needs administrator approval.

- **On a TV the update prompt keeps the D-pad at startup.** The channel list autofocused with a
  plain `Focus(autofocus: true)`, which fires whenever the widget attaches — and the boot-time check
  opens the "Update available" dialog while the live catalogue is still loading, so the list built
  *under* the dialog and pulled focus off it onto the rows behind. `RouteAutofocus` takes focus only
  while its route is current and hands it back when the covering dialog closes.

## [1.0.10] - 2026-12-14

### Fixed

- **The live list stays ordered by channel number after a catalogue refresh.** A cached start reads
  `ORDER BY number, name`, while a fresh load returned the provider's own order — and a panel that
  serves channels category by category numbers each category separately, so "All channels" ran
  `… 5039, 5040, 5041, 3000, 3001 …` until the next restart. The fetched catalogue is now sorted with
  the same rule (`compareChannelsForListing`) before it is returned or stored, so a refresh looks
  exactly like a restart, and the category filter can only hide rows, never reorder them.

- **The profile-PIN keypad no longer highlights a digit on a phone.** The pad exists because a
  television's `TextField` would open an alphabetic IME that traps D-pad focus, and `1` was
  autofocused so the remote had somewhere to start — which put the focus ring on `1` on a handset too,
  where nothing is moved with arrows and the user still has to tap the digit (reported as the
  highlighted digit at PIN entry). The cursor now follows `isTelevision`: a TV keeps it, a phone's
  keypad starts unfocused, and the dialog's own focus node still carries a hardware keyboard's digits.

- **The library screen no longer crashes on startup for a source with several live categories
  selected.** `LateInitializationError: Field '_live' has not been initialized` — `initState` restored
  the remembered live category *before* it built the repository controllers, and restoring a
  multi-category selection asks the hidden-category allowlist to resolve the provider's current
  category ids, which reads the live catalogue off the controller. The controllers are now built
  first; pinned by a widget test that pumps the screen with a two-category selection.

- **PiP (and the fullscreen frame) use the picture's real shape, not the coded one.** A 16:9 channel
  coded 720×576 — anamorphic SD, which most providers still send — states its shape only in the
  stream's pixel aspect ratio, so dividing the coded size gave 1.25: the PiP window came up in that
  shape and letterboxed the 16:9 picture inside it (reported as "on Android PiP is shown in 4:3"),
  and the fullscreen frame was squashed the same way until Fill's crop hid part of it. The SAR from
  media3 now multiplies the coded size into a display aspect that both the frame and the PiP window
  read; mpv needs nothing (`dwidth`/`dheight` are already display-sized).

## [1.0.9] - 2026-12-11

### Fixed

- **A resumed VOD title draws its known length instead of `2:00 / 0:00`.** Opening a film with a saved
  position applied that position immediately, but the native chrome had no total until the incoming
  stream reported one — and a provider stream that never reports a duration left the whole session
  without it, with the scrubber showing the resume point against `0:00`. The store already knows the
  length, so it now rides along with the resume point (`PlaybackContext.resumeDuration` on the open
  payload as `EXTRA_DURATION_MS`, and `durationMs` in the `zapTo` step payload): the scrubber, its
  labels and the times pill draw the engine's own duration the moment it arrives and the stored one
  until then, and `playerPosition` reports the same value so a position/duration pair is still saved
  when the provider never exposes a duration.

- **A VOD step keeps the playback speed and restores the next title's position.** Moving to the next
  or previous film/episode — the transport pair, auto-advance, or a double tap — reloads the stream
  inside the same viewing session, and both "belongs to the session" facts were being dropped:
  the chosen speed fell back to 1× (`HdrPlayerActivity.applyZap` resets catch-up speed for a live zap
  and used to do the same for a title; the embedded/Windows reopen had the same gap), and the incoming
  title started at 0:00 instead of its saved position (Android's `zapTo` never carried one).
  The speed now survives on all three surfaces, and the position is decided by the pure
  `vodStepResumePosition`: a **forward** step follows the "Next video already watched" policy, a
  **backward** step restores that title's own position (Previous still stays a literal move — it just
  no longer forgets where you were), and a finished title is never resumed into its own end.

- **Double tap = Previous / Next steps a VOD title that was opened outside the grid.** The step
  session's siblings came from the tab's loaded catalogue snapshot, so a film opened from **Continue
  watching** or from a **search result** had no list to walk — Next and a right-half double tap did
  nothing at all, reported as "double tap - next does not move to the next clip on VOD". The
  neighbours now come from the list the viewer is actually looking at (current category, All, search
  or favourites, with "hide watched" applied), and only fall back to the snapshot when the item is not
  in it. Android's native player also reports its own end-of-title (`vodEnded`), so the same advance
  now starts the sibling there instead of leaving the finished frame on screen.

- **A category the provider adds later stays hidden once the user hides categories.** A single hidden-id
  set cannot hide a category it has never seen, so a new Xtream category appeared next to the ones
  the user kept. Hiding a category now also records the **visible** category ids for that kind
  (`settings['visibleCategories']`); any current id outside that allowlist reads as hidden, and the
  allowlist is refreshed on every Show/Hide (showing everything clears it, so later categories are
  visible again). Existing hidden-category configurations get an allowlist on the first loaded
  catalog, in Source settings or the channel list; a category that was already synced before that
  migration is visible until hidden once.

- **The player's live control cluster fits one row in phone portrait.** Six 44 dp buttons plus the
  aspect chip already filled the body; the live cluster's extra shuffle/bolt buttons pushed the
  bolt (auto-switch) onto a row of its own, which read as an afterthought. The compact branch now
  uses 40 dp buttons and 6 dp gaps (a 10 dp text-chip padding) so the seven controls share one row;
  landscape and television keep the 44 dp / 8 dp geometry.

- **The VOD tab no longer stops at its first 240 titles on a phone, and no longer needs a nudge to
  keep scrolling.** Two mistakes compounded. The touch auto-load path asked only for the next
  *provider* page, while the default release-date order fetches the catalogue up front and pages
  through cached windows (`kMediaWindow` = 240 rows), so it loaded the first window and never asked
  for the next ("shows 240, the server has 2000+"). Then, revealing that window one screenful per
  scroll event meant the user hit the bottom of the *display* window with the next one already
  loaded behind it, and only scrolling back up and down produced another event. Touch and desktop
  now browse the loaded window directly (`kAllMediaPages`) and fetch the next window/page only when
  the scroll position reaches its real end — one fetch per ~240 rows consumed, no per-swipe fetch
  and no nudge. Television keeps the screen-sized display window, because its paging gesture is the
  D-pad.

- **The Sources screen keeps its D-pad cursor after a fullscreen return.** After watching a channel
  fullscreen and backing out, opening Sources could leave the screen drawn with its focus still on
  the hidden channel list underneath, so Left/Right moved nothing visible — the "restart fixes it"
  shape. The first source card now re-claims focus once its data is loaded and again on resume while
  Sources is the current route, and Right falls back to ordinary traversal when the primary focus is
  not one of the card's action nodes.

- **A preview cannot keep the fullscreen level on an Android TV.** Reported as the live preview
  playing with sound on every start (first OK, returning from fullscreen, app launch) and going
  quiet after a restart — a **stuck** volume rather than a missing mute. The shared engine now applies
  the preview's zero *before* the stream loads (a reused engine can no longer play its first buffer
  at the last fullscreen level), re-applies it when the preview surface (re)attaches, and re-asserts
  it whenever the channel list comes back to the foreground; an engine still marked adopted with no
  player Activity behind it is handed back through the normal detach leg. Preview audio decisions are
  now in the exportable log (`preview mute start`, `audio open/detach/set/reassert volume`,
  `preview return mute`), so a recurrence can be diagnosed instead of guessed.

- **The Windows updater says when it is done.** The app closed, the helper installed the MSI and
  started the app again with no word on whether the update worked — and no way to tell when it was
  safe to open the app. The helper now ends with a message box naming the installed version and
  asking "Start it now?" (Yes starts it, No leaves it closed), and a failed install gets its own
  "IPTVS update failed" box with the transcript path. A session with no desktop to show a box on
  falls back to starting the app immediately.

## [1.0.8] - 2026-12-02

### Added

- **Settings → "Keep running in the background" (Android).** Asks the system for the
  battery-optimisation exemption (a plain "Allow … to run in the background?" dialog, with the
  exemption list as the fallback when a device has no handler for it) and shows the current state.
  Once the app is exempt, tapping the tile opens that system list instead — the request dialog has
  nothing left to ask, and a tile that does nothing reads as broken.
  Minimized apps are otherwise killed at will, and a restored player then loses every control that
  comes from the app (next/previous, random zapping, the pace menu); the tile also names Samsung's
  Device care lists, which the standard exemption does not cover.

- **The "hide watched" button remembers its state.** It was session-only, so every restart (and
  every profile switch that rebuilt the tab) showed the finished titles again. The choice is now
  stored per source and kind, next to the remembered category, and restored synchronously on the
  tab's first build — no flash of already-watched cards.

### Changed

- **Player diagnostics no longer disappear when the Flutter host is gone.** `logNative` writes to
  logcat (`iptvs.hdr`) in that case instead of dropping the line, and the native zap wire logs every
  outgoing command (`sendZap …`) plus the Dart-side rejection (`native zap … declined (zap=… live=…)`).
  The failure mode those lines describe — the player still running while the Flutter route that owns
  every Dart-driven control (next/previous, random, the pace menu) is gone — used to be silent.

### Fixed

- **A player restored after the app was killed no longer runs with half its controls dead.** When
  Android kills the backgrounded app and the user later returns to the player's task, the system
  recreates the top `HdrPlayerActivity` alone — the Flutter host that owns every Dart-driven control
  (next/previous, random zapping, the pace menu, the resume point) is gone. Play/pause (local) kept
  working, which is exactly the reported "часть кнопок не работает". The Activity now checks for the
  host on create and, without it, relaunches the app and finishes instead: a working app beats a
  player whose chrome cannot act.

- **Returning from Android picture-in-picture no longer drops back to the channel list.** Expanding
  the PiP window scheduled a 500 ms "was it dismissed?" check that finished the player unless the
  Activity was already `RESUMED`; on a slow expand the check won, paused the engine and finished the
  screen — reported as "returning from PiP shows the main screen". The check now runs at 800 ms,
  only finishes an Activity that never left `CREATED` (a genuinely dismissed window), and `onStart`/
  `onResume` cancel it the moment the Activity really comes back.

## [1.0.7] - 2026-12-01

### Added

- **The picture-in-picture window shows how far the film is, at a glance.** A three-pixel
  watched-progress line (dark track, accent fill, no numbers) is pinned to the bottom edge in
  VOD/series playback — drawn natively on the Windows surface and by the Flutter mini overlay on
  the embedded one — so progress is readable after the mini bar has auto-hidden. Live has no
  timeline, so the line is absent there, and it stays hidden until a duration is known; it never
  takes the drag gesture.

- **A failed title can be marked "ignore" and stepped over.** The player's error panel now offers
  **Ignore** next to Retry (VOD/series only): the title is counted as done locally — its card draws
  complete, the unwatched filter and "jump to first unwatched" skip it, and Next/auto-advance step
  over it — and the player moves on to the next playable sibling (or closes when nothing follows).
  The mark is **device-local, not synced**: a 404 here is usually this device's route to the
  provider, and a successful playback clears it again. Schema v19 (`ignored_media`).

- **An "Extra large" buffer preset.** A fourth depth (`max`, mpv `cache-secs=60`, ExoPlayer 60 s
  min / 120 s max, iOS 60 s) for a link that still stalls on "Large". It is the only preset that
  also caps the buffer in bytes on ExoPlayer (64 MiB), because with time-over-size prioritisation a
  two-minute ceiling is bounded only by duration × bitrate — hundreds of megabytes on a 2 GiB box.
  Every earlier preset is byte-for-byte unchanged.

- **One iptvs per Windows session.** A second launch brings the running window to the front and
  exits instead of opening the same SQLite file and image-cache index again — the reported shape was
  "database is locked" at boot and the cache-index rename failing. The updater's relaunch wins: a
  launch that finds the old process still tearing down waits for the mutex.

### Fixed

- **Double click toggles fullscreen in VOD too.** The native Windows video surface is a child HWND
  that covers the Flutter view, and it had no double-click handler at all: the gesture worked for
  live (usually played on the embedded surface, where the Flutter overlay owns it) but did nothing
  in a film, which opens natively. The surface now answers `WM_LBUTTONDBLCLK` (class carries
  `CS_DBLCLKS`) with the same `fullscreen` command the GDI button sends; the mini-player is
  excluded because a press there picks the window up.

- **The name pill's text is no longer flush against its left edge.** The pill is sized
  `text + 18 px` and the title was drawn with `DT_LEFT` against the pill itself, so the whole
  padding sat on the right and the text touched the rounded corner — reported as "the text inside
  the black box is shifted left". The text now has a symmetric 9 px inset, matching the Flutter
  pill's padding.

- **Re-entering the mini-player lands exactly where it was left.** `miniPlacementChanged` saves a
  **window** rect (`GetWindowRect`), but entry sizes the window from **client** numbers and grows
  them by `AdjustWindowRectEx`, so the saved frame was treated as a client size and its origin was
  off by the sizing border. Worse, the conversion **subtracted** the border deltas, which are
  negative, so every entry moved the whole window one border down and right — a corner-snapped PiP
  drifted until it sat over the taskbar. The frame is converted to client coordinates once (adding
  the deltas back), and the work-area clamp now applies to the **frame**, so it cannot hang past the
  edge by a border.

- **The player's Next button honours "Next video already watched".** Manual forward steps walked to
  the literal neighbour and played it from the top, so a finished episode was replayed and a
  partly-watched one restarted — the setting only applied to auto-play, which is exactly useless
  when a title fails to open and Next is the only way forward (reported). Forward steps now run the
  same `firstVodStepIndex` walk as auto-advance: finished siblings are stepped over and
  partly-watched ones resume. Previous stays a literal move.

- **A live stream that ends cleanly is retried even when the rate limit suppressed the first
  attempt.** The `completed` event was edge-triggered while the reconnect gap was not, so an EOF
  arriving inside the window — exactly what a provider cutting the link on a timer produces — was
  dropped and never reconsidered: the poll only read `buffering`, which is false at EOF, and the
  stream stayed dead with no indicator. The EOF is now a level (`_endedPending`) retried by the
  poll at threshold 0, and the reconnect line logs `kind=` plus how much was buffered ahead.

- **Diagnostics redact every URL in a line, not only the first.** A message quoting both the
  requested and the redirected address kept the second one's query string
  (`username=…&password=…`) and its `/live/<user>/<pass>/` path in an export shared for support.

- **An offline device no longer throws from `activeProfileId`.** `HomeShell` asks fire-and-forget
  on every load; a DNS/connection failure is now logged once and answered from the cached profile id
  (a server that *answered* with an error is still rethrown).

- **A failed continue-watching read no longer escapes as an unhandled async error.** The rail is a
  display nicety: it keeps what is on screen, is silent after dispose, and is logged otherwise.

- **Favorites are per profile and per source.** A star pressed in one profile used to reappear in
  another whenever both profiles held a source with the same id (a cloned profile, or the same
  provider added to both) — a locked profile leaked what the other profile had starred. The local
  `favorites` and `favorites_outbox` tables now carry the profile in their key (schema v18:
  `(profile_id, source_id, kind, item_id)`), the active profile is bound on every load, and the
  cloud pull/push name their profile explicitly. Existing favorites are adopted by the first profile
  that binds, so an upgrade does not look like every star was cleared.

## [1.0.6] - 2026-11-30

### Fixed

- **Re-installing the same version works ("A newer version … already installed" is gone).** Every
  build carries a fresh `ProductCode`, so a same-version MSI was read as a downgrade and refused —
  which is exactly what an iteration build does over and over, and what a machine with 1.0.6 in its
  registry but 1.0.5 files hit. `AllowSameVersionUpgrades="yes"` lets a same-version package replace
  the installed one; older packages are still refused with that message.

- **The mini-player matches the picture's shape, not the window's.** The compact window inherited the
  *window* ratio on entry, so opening PiP from a fullscreen window on an ultrawide display pillarboxed a
  16:9 channel — and since resizing preserves that ratio, the bars stayed. It now takes a **fixed**
  aspect when the setting (or a per-channel pin) is `16:9` or `4:3`, else the stream's own shape, and
  only falls back to the window ratio when neither is known; a PiP frame saved by an older build is
  reshaped on the way in.

- **The mini-player can be dragged again, and a hold on its picture no longer opens the guide.** In
  the Windows picture-in-picture window the video *is* the window's drag handle, so the long press
  that opens the TV guide fought the drag and, mid-gesture, handed the session to the guide and closed
  the player. The gesture is now disabled while the mini-player is active (both the Flutter overlay's
  `onLongPress` and the native surface's long-OK branch); the mini bar has no guide button, so
  restoring the player is the way back to it. The native drag request also had a **colliding window
  message id** — it shared `WM_APP + 0x50` with the tray-icon callback, which is handled first, so
  every drag started from the picture on the native surface was swallowed; it has its own id now.

- **Windows updates actually install now, and a manual MSI no longer fails with error 2803.** Two
  separate causes, both in the installer package: `CloseApplication` was configured with
  `CloseMessage="yes"`, which tries to show a modal box from a custom action that cannot be displayed
  when the install is elevated or silent (the in-app updater runs `msiexec /qn`, a manual run
  elevates); and with the player running, `InstallValidate` started Restart Manager and asked for the
  system `MsiRMFilesInUse` dialog, which this package does not carry — a dialog the engine names but
  the package lacks aborts with the same 2803 and the installer hangs until it is killed. The close
  action is now silent, `MSIRESTARTMANAGERCONTROL=Disable` skips the Restart Manager step, and the
  running player is closed by the package itself before files are copied.

- **A profile switch now reloads the catalogue instead of keeping the old profile's sources.** The
  picker rewrote the store correctly, but the running shell kept the repository it already had — so
  the channels (and the source label) stayed on the previous profile until the app was restarted.
  `_changeProfile` now drops the loaded source, repository and metadata providers before reloading,
  and closes them so nothing leaks.

- **The player overlay re-reads its zap state after the app returns from the background.** "Random
  zapping", the auto-switch mode and the pace ladder are seeded once from the open Intent and were
  never refreshed, so the switch could show a value the session no longer had. The Activity now asks
  Dart for them on resume (`nativeResync` → the same pushes a mode change sends), and a zap command
  that cannot reach Dart any more is logged instead of vanishing.

- **The category sheet now ticks the category that is actually active.** A single selected category is
  stored in `selectedCategoryId` while the sheet read its ticks only from the union set
  (`selectedCategoryIds`), so opening it with one category filtered showed **no checkmark at all**.
  It also means a long press now *adds* to the active category instead of silently replacing it.

- **The empty Movies/Series page printed garbage instead of a dash.** Its message carried a
  corrupted character (`This source has no movies �?" try Reload…`); the string is clean UTF-8 now.
  A source really having no films is normal — hide the section in Source settings → Sections, or
  reload from the toolbar if the provider does have them.

- **Watching a channel from the TV guide now leaves the guide.** Choosing a channel pushed the player
  on top of the grid, so Back from the player returned to the guide instead of the channel list; the
  grid now closes on the way in, and the resume-on-exit rule no longer starts the same channel a
  second time.

- **The player's channel-list button names the guide's category, not "All channels".** A channel
  opened from the guide carried a range with no category, so the quick list's heading defaulted to
  "All channels" even though the guide — and the list — were filtered to a category. The range now
  carries the guide's own category id and title (union included), which also fixes the categories
  mode's pre-selection.

- **Up from "Search channels" reaches the AppBar when only one section is visible.** The tab row is
  not drawn at all in that case, and Up from the search box did nothing at all — reported as a dead
  key on a box whose other sections are hidden. It now moves to the AppBar's action row, and Down
  comes back to the search box so the row is not a trap.

- **A profile switch no longer leaves a filtered channel playing in the preview.** The preview keeps
  the stream it was started on while the catalogue reloads for the new profile, so a channel whose
  category the new profile hides stayed visible (and audible — a deliberate Android preview carries
  sound). It is stopped when the new config no longer offers it; the next OK starts it again.

- **Back from the native Android player silences the channel immediately.** A session that owns its
  engine was released only in `onDestroy`, which a finishing Activity defers until the next one is
  idle — seconds on a busy TV box, with the channel's audio still playing over the channel list.
  `finish()` now pauses that engine; an engine adopted by the preview is handed back untouched and
  keeps its own (silent) state.

### Changed

- **On TV, OK on a category switches to it; holding OK adds it to a multi-category filter.** The
  sidebar used to toggle the category into the union on a single press, so "watch Sports" became
  "All + Sports", and building a union threw the D-pad into the channel list after every pick. Now a
  tap switches (exclusive, and enters the list as before), a held OK (½ s) toggles the category in
  the union and keeps the focus in the sidebar, and the row's checkbox stays the indicator rather
  than a separate focus stop. The phone's sheet keeps tap/hold with the same meanings.

- **Live / Movies / Series visibility is a per-source setting now** (Source settings → Sections),
  not a device-wide one. A provider that carries no films no longer forces an empty Movies tab on
  every other source, and a profile switch brings its own sections with its own sources — the three
  sources of one profile are configured independently. The list offered is what the source *can*
  provide: an **M3U playlist gets Live and Movies** (our parser never builds a series catalogue from
  one), while Xtream and Stalker get all three. The old device-wide tiles are gone from the global
  Settings screen, and the retired `app_visible_content_tabs` key is deleted at boot without being
  copied onto the sources (copying would have put the same choice on all of them).

- **Iteration builds now carry the next patch version (`1.0.6`), so they no longer offer a return to
  the `1.0.5` release they replace.** Right after a release the patch is bumped once and every
  side-loaded build uses it; the release is cut at that same version later. A build that is ahead of
  the published release has nothing to "return" to, which is what the boot prompt used to suggest.

- **Entering the TV guide from playback scrolls to the channel you were watching.** The grid used to
  jump (or, on a long list, appear to ignore the handover). It now lands one viewport above the
  playing channel and eases the last screenful in, so the hand-over is a visible scroll; the ordinary
  D-pad row reveal keeps its short animation.

- **The TV guide draws every channel as a full-width row, and a guide-less row is tappable all the
  way across.** Only the programme cells used to be painted, so the track before the first
  programme, the gaps between them and the whole stretch after a channel's last entry showed the page
  background — a hole in the grid, worst on channels with no guide data. Each row now has its own
  band (accent-tinted when it is the selected row) with a hairline between rows, and tapping anywhere
  on a row whose channel has no guide data tunes to it, not just its name cell.

- **Choosing a live category on a phone is one tap again; combining several is a long press.** The
  category sheet used to toggle a checkbox on every tap, so the rows tapped after the first looked
  like they "joined the selection immediately" and the list only changed after Apply. Now a tap
  switches to that category straight away, a long press adds it to (or removes it from) a union and
  keeps the sheet open, and the rows draw a checkmark instead of a checkbox. The multi-select union
  is still there — please try it before the release.

- **Every player button's visibility is now set in one place: Settings → "Player controls".** The
  TV-guide button, added in 1.0.5 with a switch of its own, is now one of the rows there (next to
  "Channel list"), so the player's buttons are no longer split across two settings screens. A
  choice made with the 1.0.5 switch is carried over — the old key is folded into the control set on
  first launch and deleted, so the button does not quietly come back.

- **Android downloads are one third the size: the release now ships per-ABI APKs.** `release.yml`
  builds `flutter build apk --split-per-abi` (arm64-v8a, armeabi-v7a, x86_64 — ~55–60 MB each) and
  `update.json` gains `android_arm64_v8a` / `android_armeabi_v7a` / `android_x86_64` entries; the
  updater picks the one matching `Abi.current()` (`ReleaseManifest.androidArtifact`) and verifies its
  size and SHA-256 exactly as before. The flat `android` entry still names a universal APK for one
  release, so installs that predate this change keep getting offered updates; a device whose ABI the
  release does not cover also falls back to it. Every split is built with
  `-Pforce-version-code-ignoring-abi=true`, so all artifacts of a version share one `versionCode`
  (`1_000_00X`) and a split upgrades the universal install it replaces — the ABI offset Flutter adds
  by default would have broken that chain.

- **The "Back / forward N s" row prints the step you actually configured.** It always said "10 s", even
  with the VOD seek step set to 30 s — the player's own buttons and the setting both said 30 s, and
  only this label disagreed. The number now follows Settings → "VOD seek step" (and updates as soon as
  it changes).

## [1.0.5] - 2026-11-29

### Added

- **The player's TV-guide button can be hidden, and leaving the guide returns to the channel.** A new
  Settings switch ("TV guide button in the player") removes the calendar button from the live control
  row — the long press on the picture still opens the guide, so the row can be shortened without
  losing anything. And when the guide was opened from playback, backing out of it now re-opens the
  channel that was being watched (or the last one started from the grid) instead of dropping the
  viewer on the channel list.

- **An iteration build still checks for the release, and offers the way back — including at the same
  version.** The boot-time update check was gated on the direct-updater channel, which a
  development/iteration build does not have, so side-loading an iteration APK quietly switched update
  checking off. It now runs for developer builds too: the published release is offered when it is the
  same version or newer, the usual throttle applies, and dismissing it records that version so it
  does not ask again (Help & about's "Return to release" remains the manual route).

- **The Android player has a TV-guide button.** A long press on the picture opens the guide, but a
  gesture nobody discovers is not an entry point: the live control row now carries a calendar button
  that runs the same handover (the player closes, the channel list opens the guide on the channel
  being watched).

- **The remote's MENU key (or F10) opens the profile/settings menu from the channel list.** The
  avatar sits in the AppBar, and on a television reaching it meant scrolling the channel list to the
  top first; the shortcut opens the same menu — Change profile / Settings / Cloud sync — from
  anywhere in the screen and in every section, anchored under the avatar. Entries are shared with the
  avatar, so the two cannot disagree.

- **A long press on the picture, while watching live, opens the TV guide on the channel you are on.**
  With the chrome hidden a hold on OK (a touch long-press on the picture, on every surface) hands the
  viewer to the guide with that channel's row selected and its current programme under the cursor —
  the guide is a Flutter route, so on a TV this is a handover (the player closes, the list opens the
  guide) rather than an overlay. A short OK/ tap still just reveals the controls, and the long press
  never fires from a control: the gesture layer sits behind the bars.

- **Live, Movies and Series can each be hidden from the channel list.** Three switches in Settings
  ("Live section", "Movies section", "Series section") store one device-wide preference; **at least
  one section always stays** — the last switch refuses to turn off and says so. With a single
  section left the whole tab row is not drawn and the list opens straight into it; with Live
  hidden the live catalogue, its EPG refreshers and the preview pane are skipped entirely, so a
  viewer who only watches films costs nothing on the live side. The choice is read before the first
  frame, so the tabs never flash and then collapse.

- **A television pages the VOD and series lists with Down on the last row.** Pressing Down on the last
  available row asks for the next screenful, shows it, and moves the cursor one row down **without
  changing the column** — the panel no longer has a "Next page" button to walk to at the bottom-right
  corner. Every other row keeps its ordinary Down. The list's tail is a non-focusable progress note
  while a page is in flight; on desktop and touch the window still reveals itself on scroll, and the
  explicit page gesture is TV-only.

- **Windows: the auto-switch pace can be changed while watching, from the control bar.** A 500 ms
  press on the bolt opens the pace menu ("Auto-switch every 5 s … 60 s") above the button, with the
  checkmark on the current period; a click still toggles the mode. A held OK on the focused bolt
  opens the same menu on release, and Up/Down in an open pace menu step the value and apply it live
  (`zap:dwell:<seconds>`), so a remote alone can reach the setting. The ladder is still Dart's
  `ChannelDwell`, pushed on `setZapModes`; the chosen pace persists on the channel's own source,
  exactly as before.

### Fixed

- **The TV guide's short press watches, the long press opens the details.** A tap or OK now plays the
  selected programme (catch-up for a past one on an archive channel, the channel live otherwise)
  instead of always opening a dialog; holding OK — or a touch long-press — still opens that dialog.
  A **channel with no guide data** is no longer unreachable: its row can be selected, its strip says
  `no guide data · OK to watch`, and tapping the channel name plays it.

- **The in-player channel list opens on the channel that is playing, without scrolling to it.** The
  list's state was created at the top and then animated down to the cursor, so every open showed
  channel 1 first and scrolled through the range. It is now created at the cursor's row (two above
  it, the same placement the follow-up scroll uses), and that follow-up jumps instead of animating
  while nothing is laid out or when the panel switches rung (channels → schedule).

- **Switching profiles is instant: the profile changes first, the cloud data after it.** A cloud
  switch used to run the `set_device_profile` call and all four pulls *before* handing over, so the
  sources were already the new profile's while the app still called itself the old one — minutes on
  a slow link, behind a spinner. The picker now writes the new identity locally (`setProfileLocal` +
  `setActive`), restores that profile's own snapshot and leaves immediately; `HomeShell` then runs
  the server call and the pulls in the background and reloads when they land. The restored snapshot
  is a complete profile, so an offline switch still works.

- **The live preview draws in the channel's own aspect mode.** The preview panel ignored the framing
  entirely — the native preview's frame always took the picture's ratio and the embedded one kept the
  default fit — so a channel set (or pinned) to Fill played boxed in the list, unlike the same channel
  fullscreen. `LivePreviewController.start` now carries the label into both paths, the Android shared
  engine applies it to its `AspectRatioFrameLayout` (crop for Fill, distort for Stretch, forced ratio
  for 16:9/4:3) and the embedded surface applies `BoxFit` plus the mpv options before the first
  frame; a change made in the fullscreen player reaches the still-running preview immediately.

- **The Android TV player remembers the button you were on — VOD no longer jumps back to pause.**
  Hiding the chrome removes its controls (and their `FocusRequester`s) from composition, so the
  remembered requester could not be re-attached and the bar reopened on play/pause every time.
  `PlayerFocusMemory` is keyed now: each control registers its current requester under a stable key
  when composed and reports the key when focused, so the reopened bar finds the live control —
  including the VOD scrubber and the volume chip — and only falls back to play/pause when that
  control is genuinely gone.

- **"Return to release" no longer claims the release is a separate app when it is the same one.**
  The developer-build confirmation said the published APK always installs beside the running app as
  a second `.direct` package. That is true only for a `.dev` build: the `githubDirect` iteration
  build — the one the button exists for — carries the same application id and is replaced in place.
  The dialog now reads the running build's package id and states the outcome it will actually get
  (in place, or beside, or nothing when the id is unknown).

## [1.0.4] - 2026-11-28

### Added

- **The app's preferences are backed up per physical device.** Every `app_*` setting plus the
  profile-picker choice syncs to `device_settings`, keyed by a SHA-256 of Android `ANDROID_ID` / a
  Windows file id, so reinstalling the app and pairing again restores player settings, seek step,
  clock, auto-play, volume, proxy, window placement and the rest. The raw hardware id never leaves
  the device; `cloud_server_*` (the connection itself) and local-profile data are excluded.
- **The cloud schema is versioned, and the app says when it is behind.** `app_schema.version` is
  raised by every migration and read through the public `get_schema_version()` RPC; the app compares
  it with `CloudSchema.currentVersion`, disables features that need a newer server (device settings
  today), and shows the server version/mismatch on the Cloud sync screen. Migrations are applied by
  `db-migrate.yml` with the `SUPABASE_DB_URL` secret — a release tag does not apply them.
- **The cloud server is now a per-device setting.** A build no longer has to be compiled against
  one Supabase project: the Cloud sync screen offers a "Connect a cloud server" form (domain with
  a `.well-known/iptvs-cloud.json` lookup, or URL and publishable key by hand), and the chosen
  server is stored in the OS keychain, so installing the next GitHub release over the app keeps it.
  With no server configured the app starts no Supabase client and creates no anonymous user; a
  build that still carries `SUPABASE_*` defines seeds the keychain with them once. Changing or
  forgetting the server clears only the cloud session and its caches — local sources, favorites and
  watch progress stay. The panel build now also publishes `/.well-known/iptvs-cloud.json` from the
  same values, so entering just the panel's domain discovers the server and its key. Release and CI
  artifacts are built **without** the endpoint or a panel default: a downloaded build shows the
  connect form, the pairing QR is generated only from the server you connected, and the repository
  variables are used only by the panel deploy.
- **A right-to-left swipe on the picture goes back to the previous channel** (Android, live).
  The phone's control row has no previous-channel button — its previous/next pair steps through
  the list, which is a different move — so the gesture every touch screen teaches for "back" now
  returns to the channel that was playing before the current one, the touch equivalent of a
  remote's Last channel key. It fires **on release** and only after 56 dp of travel, so a shaky
  swipe or a short flick changes nothing; a gesture that is clearly vertical still changes the
  volume or brightness instead, and the opposite direction is deliberately left to Android's own
  edge-Back gesture.

### Fixed

- **"Only All categories" no longer appears in the category picker, and the live list no longer
  goes blank.** An empty category id had been saved as "All channels" and then filtered the list
  down to nothing on every launch. An empty id is now read as All when restoring, is never
  remembered as a single category, and is dropped when a selection is applied, so the list starts
  with channels visible again.
- **Holding OK on the auto-switch (bolt) button opens the pace menu from a remote.** The menu was
  touch-only, and on a television a hold just re-fired the button on every key repeat. It now opens
  on the key's **release**, and a selection within 400 ms of opening is ignored, so the release
  that opened the menu cannot also choose a row and close it.
- **A tap outside an open list menu now closes it.** The pace menu (the auto-switch times) and the
  track/speed/aspect menus close when the picture outside the panel is tapped; the pace menu keeps
  the same 400 ms guard, so the hold that opened it cannot immediately dismiss it.
- **The control bar's focus comes back after an in-player panel closes.** Opening and closing the
  quick list could leave the chrome visible with no control focused, sending the next OK to the
  first button; a visible bar with nothing focused now restores play/pause after one frame.
- **MSI upgrades no longer risk deleting the files they just installed.** Each file's component
  GUID is derived from its install path instead of being generated per build: with the old
  "remove the previous product after installing the new one" order, a random GUID let that removal
  delete the new executables — the failure where the Start Menu shortcut survived but
  `C:\Program Files\IPTVS` had no `iptvs.exe`. A build produced before this change should be
  uninstalled rather than upgraded over once.
- **The MSI now creates the Flutter asset directory tree correctly.** The directory emitter sorted
  by depth instead of by path, so a deep directory was nested under whatever directory of the
  previous level came last alphabetically (for example
  `data\flutter_assets\packages\app` landed under `shaders`), and several assets were installed to
  the wrong folders. The tree is now emitted in path order with a parent-aware stack.

### Changed

- **The MSI closes a running player before it replaces the files.** Before copying, the installer
  sends `iptvs.exe` a `WM_CLOSE`, waits three seconds and then terminates what is left — the
  force-kill is what makes it work, because the app defaults to closing into the tray. The wizard's
  "files in use" prompt is gone (it ran before the close action and asked the user to do this by
  hand), and nothing is relaunched afterwards. The in-app updater is unchanged: it exits the app
  itself and launches the new version when it is done.

## [1.0.3] - 2026-11-27

### Fixed

- **A Windows update no longer deletes the shortcuts to recreate them.** The installer now removes
  the previous version *after* installing the new one (`RemoveExistingProducts` scheduled
  `afterInstallExecute`) and the shortcut components carry the permanent GUIDs every earlier release
  already used, so an upgrade overwrites the `.lnk` in place instead of removing it first — desktop
  and Start Menu shortcuts (including pinned or moved ones) no longer blink or lose their place.
- **The player's control bar restores focus when it reappears**, instead of coming back with no
  control highlighted and sending the next OK to the first button: the request used to race the
  fade-in and silently fail.
- **The auto-switch pace menu opens with its current row focused, and hands focus back to the
  zapping button when it closes** (both on choosing a period and on Back).
- **A tap no longer hides the chrome — and with it every open menu — while a panel is up.** The
  pointer-up of the long press that opened the pace menu used to land on the tap layer, which closed
  the menu it had just opened (the list of periods flashed and vanished).
- **The aspect-ratio chip is reachable by the D-pad again.** It was the one chip drawn through a raw
  pointer detector plus a hand-applied `focusable()`, which is not a focus stop the remote can walk
  onto; it now uses `combinedClickable` like every other control.
- `CH+`/`CH−` are also accepted as `MEDIA_NEXT`/`MEDIA_PREVIOUS` (player and channel list), which is
  what some remotes send. Boxes that swallow the channel keys before any app sees them need an
  external key remapper — documented in `docs/tv-navigation.md`.
- **The release pipeline is pinned to Flutter `3.47.5`** instead of `3.44.5`: the older engine
  repainted the UI incompletely on a 32-bit Android TV box (parts of the interface flickering while
  moving with the remote), which the newer engine does not.

### Changed

- **Linux is no longer published.** The fork ships and supports Windows and Android only, so
  `release.yml` builds no AppImage and `update.json` carries no `linux` key; the packaging script
  stays for a local build. Publishing a target nobody tests made every release claim support it did
  not have.
- **Developer builds show "Return to release"** in Help & about (with
  `--dart-define=IPTVS_DEV_BUILD=true`): they are signed with the release key and carry the release
  package id, so the published release installs over them — including at the same version number.
  The release pipeline never sets that define.

## [1.0.2] - 2026-11-27

### Changed

- **The update controls moved from Sources to Help & about.** "Check for updates" and the GitHub
  update track now sit at the top of the Help page — where a user looks to ask "is my app current" —
  instead of being buried under the provider accounts on the Sources screen. The gate is unchanged:
  only GitHub-direct builds show them.
- **A developer build can now return to the published release from inside the app.** Iteration
  builds (`--dart-define=IPTVS_DEV_BUILD=true`) and `.dev` builds show **"Return to release"** on the
  Help page instead of "Check for updates"; the release version is checked against the running build
  **before** anything is downloaded (`release >= current`, so the release cut from the very build
  being tested installs even at the same version), and an older release is refused instead of
  silently downgrading.
- **Settings only offer what the device can do.** The double-tap gesture is hidden on a television
  (remote only) and on desktop (where a double *click* still toggles fullscreen and the setting is
  never read); the volume/brightness swipes stay Android-phone only; and the picture-in-picture
  toggle is gone wherever nothing draws it — Android TV, Linux and iOS — while Windows (mini-player)
  and Android phones keep it.

### Fixed

- **Cloud sync is back in the published builds.** The 1.0.1 artifacts were compiled without the
  Supabase URL and anon key — the release pipeline reads them from repository variables that did not
  exist yet — so cloud profiles, cross-device favourites and watch state fell back to local-only
  without any error. The variables are configured now and every build gets them.

## [1.0.1] - 2026-11-26

### Added

- Player: **random zapping and auto-switch ("zapping") are now buttons** on every overlay — a
  shuffle and a bolt next to the channel-list opener, accent-tinted while on. The shared Flutter
  overlay (Windows SDR, Linux, iOS) used to only report both modes, and the Windows GDI overlay had
  no random mode at all; both read the state back from Dart (`ZapBannerState` / `setZapModes`) and
  send `zap:random` / `zap:auto`, and the GDI pair is also on its keyboard focus ring.
- Cloud: **authorise another device from this one** — a paired phone scans the TV's pairing QR
  (or types its code) and claims it against the same account, without a panel login on the phone.
  New `claim_pairing_as_device` RPC (a paired-device counterpart of `claim_pairing`), the
  `Authorise another device` screen with camera scanning on Android/iOS, and `pairingCodeFromScan`
  (accepts the `?code=` panel link or a bare code). Camera hardware stays optional at install time.
- Live TV: in-player channel zapping — Page Up/Down for the next/previous channel,
  a previous-channel key, and typed channel numbers — on every player surface.
- Live TV: a quick list (`GUIDE`, `G`, or Left with the controls hidden) to browse
  categories, channels and today's schedule, operable by remote, mouse wheel and click.
- Live TV: resume on the last watched channel at launch, with its preview.
- Live TV: an auto-switch countdown and random zapping, with a per-source dwell time.
- Windows: a system tray icon with hide-to-tray, a boss key (F12), and global playback
  settings (close-to-tray, always-on-top in fullscreen, random zapping).
- VOD/series: Windows playback of movies, catch-up and preview-less live on the native
  player surface.
- VOD/series: a "Continue watching" rail, saved resume positions, and watched-progress
  indicators on cards.
- VOD/series: release-date grid ordering (newest first by default, with name and
  provider-order alternatives).
- VOD/series: a configurable "VOD seek step" (5/10/15/30/60 s) with a selectable
  scrubber on the Windows player.
- VOD/series: a synopsis in the player chrome, falling back to the provider's own
  details when metadata is missing.
- VOD/series: hide watched movies and jump to the first unwatched one from the
  toolbar; the toolbar also fits narrow windows without overflowing.
- Auto-play the next film or episode, with a resume/skip/start-over policy.
- Sources: several XMLTV guides per source (merged per channel), an optional Xtream
  direct live URL, and automatic M3U→Xtream upgrade.
- Sources: a per-source catalogue refresh interval (startup / 6 / 12 / 24 / 48 h).
- Zapping modes skip a dead channel automatically when its HLS manifest carries
  `serve_not_available`, instead of retrying it forever.
- Windows: a centred "Loading…" indicator while a stream is opening or buffering
  (the native video surface previously showed a plain black screen with no progress).
- HTTP proxy support (Settings → Proxy): **System** (the Android Wi-Fi proxy with its
  bypass list, the Windows Internet-options proxy, or the `https_proxy` family),
  **Custom** (host and port), or **Off**. LAN addresses — dotless names, `.local`,
  `localhost` and the private ranges — always go direct, so a provider panel on the
  local network keeps working while only internet traffic uses the proxy.
- Poster artwork **and XMLTV guides** are fetched **direct first and through the proxy only if that
  fails**, with a short connect timeout and a per-host memory shared between the two, so a LAN image
  or guide server is never sent to the proxy and a blocked CDN still loads. Provider API traffic keeps
  following the proxy setting outright.
- Settings → **Player controls**: ten optional buttons — previous/next, ±seek, mute,
  the volume bar, channel list, favorite, subtitles, aspect, picture-in-picture and
  stream info — each can be hidden; play/pause always stays.
- **Double tap on the picture** (touch): the left half goes back/previous, the right
  half forward/next. The action is a setting — Previous/Next (default) or Seek by the
  configured VOD step; live channels always step, because they cannot be seeked.
- Android: a player **orientation button** — follow the device, or pin landscape with the
  sensor deciding which side is up, so the picture and text stay upright when the phone is
  turned over. Hidden on devices without an accelerometer (TVs). The choice is remembered
  across launches and applies only while a player is on screen.
- Live TV: the last browsed **category is remembered per source**, and a service that renamed
  or dropped it falls back to "All channels" instead of opening on an empty list. The
  last-channel resume now runs **after** that restore, and switching category keeps the
  selected channel when the new view lists it too.
- Android player: a tap **outside** the channel list closes it, a **long press** on the
  channel-list button opens the list on its categories (current one selected), and a long
  press on the zapping button opens the **auto-switch pace** menu with the current value
  checked — the chosen pace is stored per source.
- Android player: **volume by a vertical swipe** anywhere on the picture — up is louder, a
  full height is the whole range up to 100 % — with a level panel on the left edge that
  follows the current level. The swipe never mutes (its floor is 1 %): silence is the mute
  button's alone.
- Android player: the **other half of the picture adjusts the brightness** the same way (a
  per-window override, so the rest of the system keeps its own), with Settings → "Volume and
  brightness swipes" choosing which side does what.
- Android player: a swipe now has to be **clearly vertical** (1.5× its horizontal travel) before
  it changes a level — a horizontal swipe with a little vertical wobble no longer raises the
  volume or the brightness, and is left for the system's own gestures.
- Android player: **holding "Go to live"** plays at double speed to catch up with the stream
  (resuming it first if paused); releasing restores normal speed, and a tap still reloads to the
  edge.
- VOD/series: "hide watched" followed by **jump to the first unwatched** no longer draws the focus
  ring on several tiles — a pending jump is the only autofocus candidate, and a card paints its ring
  from its node's current focus instead of the last focus event.
- Windows: the picture-in-picture window's restore button shows where it returns to
  (fullscreen or a normal window), with the same icon pair the full bar uses.
- Cloud sync: VOD/series **watch progress and watched marks** now follow the paired
  profile. Progress is sent per title on a 30-second ticket (moved one second later for
  each further update while playback continues) and flushed when the player closes,
  steps to a sibling, finishes a title, or the app is backgrounded; a pull applies the
  other devices' state, and the upgrade queues the existing local history so it cannot
  be erased by the first sync. Each row carries the title, year and artwork (poster +
  backdrop) the device knows, so the panel's new **History** tab shows a real list with
  landscape (16:9) thumbnails — Continue watching with a progress bar, then Watched —
  without needing the (unsynchronised) catalogue.
- Settings → **Ask for a profile at startup**: off boots straight into the last used
  profile (a profile with a PIN still asks for it); on shows the picker whenever there
  is a real choice. Replaces the cycle row that lived at the top of the Sources screen.
- Settings → Proxy: **per-content-kind stream proxying** — the Live / Movies / Series
  switches send the player's own video stream (ExoPlayer, mpv, the shared preview
  engine and the Linux-native process) through the configured proxy, instead of only
  API and artwork traffic. Off by default.

### Changed

- **Windows ships an MSI instead of MSIX.** Built with WiX v4
  (`tool/package_windows_msi.ps1` + `windows/packaging/Product.wxs.in`), it installs per machine
  into `C:\Program Files\IPTVS`, registers in *Apps & features* and upgrades itself through
  `msiexec /i … /qn` — no certificate to trust, no package identity to keep stable. Start Menu
  **and desktop** shortcuts are created; `msiexec /i iptvs-<ver>.msi IPTVS_DESKTOPSHORTCUT=0`
  leaves the desktop one out. The in-app updater downloads the `.msi`, verifies size and SHA-256
  and hands it to an elevated `msiexec` helper that relaunches the installed exe.
- **The Windows data folder left the old owner.** `path_provider` derives
  `%APPDATA%\<company>\<product>` from the executable's VERSIONINFO, so the fork's company rename
  moves it to `%APPDATA%\SNBogdanov\iptvs`; `migrateLegacyWindowsData` copies an existing
  `%APPDATA%\GCHOfficial\iptvs` over once, keeping settings, history and secure-storage entries.
- **Debug builds carry the release signature and the release's `versionCode`.** `buildTypes.debug`
  uses the release signing config when a keystore is configured (falling back to the committed
  debug key only when it is not, so PR CI keeps working), and `versionCode` is now derived from the
  version name (`versionCodeFromName`: `1.0.2` → `1_000_002`) instead of Flutter's `--build-number`.
  One consequence is the point of the change: `flutter build apk --debug --flavor githubDirect`
  installs **over** the release build on a phone — same package, same signer, same code — so only
  one copy of the app exists while iterating. The other is that a release always upgrades every
  earlier install; `--split-per-abi` is never used for anything installed on a device, because its
  ABI offset moves the code.
- **The release pipeline publishes `update.json` and a signed MSIX.** `release.yml` no longer
  builds a Windows zip or an Ed25519-signed manifest: it signs the MSIX with the fork's certificate
  (`WINDOWS_MSIX_PFX_BASE64`/`_PASSWORD` release secrets), exports the matching `.cer`, and writes
  the unsigned `update.json` the client reads (one URL + size + SHA-256 per platform, the Windows
  entry naming the certificate). `--dart-define=UPDATE_MANIFEST_PUBLIC_KEY` is gone from every build,
  and the `package_windows_msix.ps1` verifier now pins this fork's identity instead of upstream's
  Partner Center one (parameters still take a Store account's values).
- **Unmuting with the volume slider no longer disables the volume swipe.** The slider (and the
  swipe itself) set a level through `onSetVolume`, which now also clears `mutedByButton`: raising
  the level is an unmute, and the flag that gates the swipe used to be cleared only by the mute
  button, so a slider unmute left the gesture inert until the player was reopened.
- **Help & about now says this build is a fork** and links both repositories: this fork
  (`github.com/SNBogdanov/iptvs`, where issues belong) and the original upstream project
  (`github.com/GCHOfficial/iptvs`, credited separately). Previously both the source link and the
  issue channel pointed at upstream.
- **Updates are discovered from an `update.json` asset on the latest GitHub release** (the
  `tremotesf` model) instead of a GitHub API call plus an Ed25519-signed manifest: version, and one
  URL + size + SHA-256 per platform (Windows/Android/Linux), read over HTTPS with the same
  host/redirect allowlist. The manifest is not signed — the per-file hash is the check. **Windows
  now installs the signed MSIX** (self-signed, certificate imported into `TrustedPeople` once, then
  `Add-AppxPackage` and a relaunch by package family name) instead of swapping a portable folder.
- **The fork has its own identities.** Android applicationId is now
  `io.github.snbogdanov.iptvs` (flavours `.dev` / `.direct`, `googlePlay` without a suffix) and the
  Windows MSIX identity is `SNBogdanov.IPTVSPlayer` with publisher `CN=SNBogdanov`. Both are
  *different apps* from upstream's: installs do not update across the two, so state comes back
  through cloud pairing. The `parallel` flavour (a side-by-side local release) is removed — the
  uploader no longer needs a third local identity.
- **Android TV / phones: Back now exits in two presses.** Back on the channel list is "leave":
  one press shows "Press Back again to exit", the next exits. It no longer peels the list to its
  first row, hops into the search box or climbs the tabs, so leaving the app from the player takes
  hide-panel → close-player → confirm instead of four or five presses; arrows still move between
  the sidebar, search and tabs, and a text field still owns Back while it is being edited.
- **Android TV: the aspect-ratio chip is back in the cursor path.** A chip with a hold action used a
  raw pointer detector instead of `clickable`, and a pointer detector does not make a node
  focusable — so the remote skipped the aspect button (and "Go to live"). It is focusable again,
  with Enter/Center mapped to its tap.
- **Android TV: Left/Right on the progress bar scrubs instead of jumping to the next button.** The
  slider no longer needs an "OK to edit" mode before the arrows change the value — while it holds
  focus they are the seek step (and the volume step on the volume slider), and Up/Down leaves the
  row. Matches the Windows GDI overlay's scrubber row.
- **Android TV: bringing the control bar back returns focus to the button it was hidden on**,
  instead of always landing on play/pause; controls that are no longer offered fall back to it.
- **Live channel rows are sized per row**, not per list: a channel with a programme takes the
  tall row (now/next/progress), one without it the compact row — a portal whose guide covers a
  handful of channels no longer draws every other card with an empty EPG band. While the guide is
  still downloading a row stays tall only if it can still be matched (it carries an epg id, or the
  guide matches by name), so a catalog without epg ids opens compact immediately. The selection
  model now scrolls by the same per-row geometry it renders (`LiveRowLayout`), keeping the D-pad
  reveal exact.
- **Live TV: the category filter can select several categories at once** (union), with checkbox
  semantics in the wide sidebar and in the phone sheet; a long press (or the sheet's
  `Only <previous>`) returns to a single category in one gesture.
- **The in-player quick list shows the current union as its own category row** (titled like the
  zap banner, e.g. `Sports + News`) instead of opening on "All channels" with no row for the
  several categories the session is walking; picking it re-ranges to exactly those categories, and
  Back restores the union on the tab.
- **Random zapping now walks the whole range without repeats**: it draws from a shuffle bag, so a
  cycle shows every channel of the current range once before anything repeats, refilling when
  exhausted; turning random off or leaving the player starts a fresh cycle.
- **A VOD tab refreshes itself when its cached catalogue is older than the source's refresh
  interval** (startup / 6 / 12 / 24 / 48 h), silently in the background; previously Movies/Series
  kept the first-visit catalogue until Reload, because the scheduled refresh only covered tabs that
  were already open when it ran.
- **Xtream's Username field is no longer masked after switching the source type**: the field's mask
  now follows the field rather than the cell's position in the form (it used to inherit the MAC
  field's mask, showing dots with no reveal toggle).
- **A mute or level chosen in the Android player no longer falls off after an engine rebuild or the
  ExoPlayer→mpv fallback** (a cross-source zap, a buffer-preset change, a stream that needs mpv —
  the case that read as "mute falls off when I switch source"), and unmuting after such a rebuild
  restores the audible level rather than 10 %: every engine is seeded from the live state (mpv's own
  mute flag included), the mute button sets an explicit level, and the mute is reported to the
  session immediately instead of only on close.
- **A downward pull from the top edge no longer changes the brightness** while opening the
  notification shade; that strip belongs to the system.
- **The aspect mode is device-wide** instead of per source; **holding the aspect button** opens a
  menu that pins a different mode to the current channel (or "Use global" to drop the pin), and a
  pinned channel draws the aspect chip in the accent colour with a border. The old per-source value
  is read only as a fallback, and a pin is stored with the source's settings so it follows the
  profile.
- **The guide cache is bounded.** Programmes more than 36 hours back or a week ahead are
  pruned, deleting a source now also deletes its cached channels/guide/catalogue (it used
  to leave them unreachable in the file forever), and the write-ahead log is capped at
  64 MiB and checkpointed on pause and after a guide write. A phone database that had
  grown to 792 MiB (69% of it a duplicated, 15-day guide) settled at 188 MiB.
- Player chrome: the clock, VOD time readout and channel name are device-wide
  preferences; the name persists as a top-left HUD pill while the controls are hidden.
- Playback volume and mute are a device-wide session, preserved across every player
  surface and reconnect.
- Dates throughout the app follow the OS's short-date format.
- **Portrait player chrome fills two rows instead of three** where it can: mute rides
  the transport row, and the volume slider shares a wrapping row with the contextual
  buttons. Hiding the slider no longer leaves mute alone on a strip of its own.
- The ±seek buttons and the seek double tap use the same **VOD seek step**, instead of
  a hard-coded ten seconds.
- The VOD card-shape preference also applies to the list thumbnail a phone shows
  instead of the poster grid, in width only (its height sets the paging row count).
- The media status line only prints `pages N/M` where pages are actually paged; a
  touch surface infinite-scrolls, so the readout is omitted there.
- On a phone the EPG/sort action sits beside the category picker on the same row
  instead of alone on its own.
- The in-player channel list scrolls through the whole range on touch (a 40-row
  window used to stop at its edge) and gained a close button.
- Player chrome: picture-in-picture draws Material's `picture_in_picture_alt` instead of
  a "PiP" text chip (Android, the shared overlay and the drawn Windows GDI button), and
  Android's live overflow menu became two toggle buttons — **Shuffle** for random zapping
  and a **bolt** for auto-switch — tinted with the accent while on. The channel-list
  opener keeps its list glyph on every surface.
- The player keeps a clock, a VOD position readout and the channel/title name in the corners
  while the chrome is hidden, on Android as well as in the shared overlay — each gated by its own
  Settings preference (the Android name pill and top-bar title follow "Channel name in the player").

### Removed

- **Store publishing.** The Microsoft Store and Google Play pipelines (`microsoft-store.yml`,
  `google-play.yml`), the `googlePlay` Gradle flavour, the store listing assets
  (`assets/store/`), the Play upload-key helper and the Play AAB verifier, and
  `docs/store-publishing.md` / `docs/google-play-submission.md` are gone. So are the
  `googlePlay` and `microsoftStore` distribution channels and `isStoreManaged`; an unknown channel
  still parses as `development`, which means "no self-update" — exactly what those builds did.
  This fork ships from GitHub Releases only: APK (`githubDirect`), signed MSIX, AppImage, and the
  README, KB install guide and landing page point there instead of at store listings.

### Fixed

- **Previews are silent, on every platform.** Android's deliberate preview used to start at the
  session volume, and the shared engine kept fullscreen's level on the way back, so a preview — or a
  preview *returned to* from fullscreen — was audible. It now starts muted and re-applies its own
  mute on resume; the preview panel's mute button is the only way up.
- **`CH+`/`CH−` on a TV remote now change the channel from the channel list too**, not only inside
  the player: the key walks the list (next channel down, wrapping), starts the silent preview on a
  TV and opens the player on a phone, exactly as OK on that row would.
- **A channel change no longer shows the previous channel for a second.** The Android player covers
  the video surface with black while the new stream loads and lifts it on that stream's first
  rendered frame.
- Leaving the sources screen no longer re-ingests the whole catalogue.
- A source-identity collision can no longer stop the app from starting.
- One XMLTV guide entry now covers every channel sharing its id or normalised name.
- Channel/category logos are letterboxed instead of cropped.
- Windows: fixed the green bottom band and a renderer crash on resize/teardown.
- FFmpeg's own diagnostics are filtered out of mpv's log.
- Preview playback keeps running and starts promptly on Windows, restarts correctly
  after a quick-list zap, and recovers from a frozen return.
- Windows: the first live preview or channel open now renders video immediately;
  previously it stayed blank until another channel was selected.
- Live: a clean EOF on a non-HLS stream is absorbed by ffmpeg instead of forcing
  a full reopen; HLS keeps the existing reconnect path.
- Opening a VOD card no longer re-sorts it out from under the cursor; the HUD name
  pill leads with the channel number.
- Hiding the window to the tray now stops a live stream and reopens it at the live
  edge on restore (instead of pausing it) — no background retries against a dead
  channel, and no stale-buffer glitch when the picture comes back.
- Switching a live channel no longer flashes the previous channel's picture after
  the black screen: the embedded texture's stale frame is masked until the new
  stream's first frames arrive.
- Watched-progress bars no longer vanish when the last in-progress title finishes
  (e.g. an auto-advance whose next-title fetch fails): the empty Continue-watching
  read cleared the `watched_media` bars until another title was played.
- VOD/series: with the Continue watching rail on screen, the first **Next page**
  control no longer lands a row below the fold - page one (and only page one) is
  measured against the space the rail leaves above the grid.
- Android: a touch layout no longer shortens page one by the rail (that window fits
  the viewport on a phone, which left nothing to scroll and made the catalogue
  unreachable); when a window is shorter than the viewport the next one is now
  revealed from the window report, not only from a scroll event.
- VOD/series: the catalogue is read **lazily**, a window at a time, with the grid's
  order applied in SQL (`media_items.sort_date`); a 29k-item catalogue used to be
  read in one query whose 162 MB platform-channel message killed the app on Android
  when a tab opened on "All categories".
- Android: Page Up/Down page the open quick list by a windowful again instead of
  stepping one row.
- VOD/series: a full catalogue refresh now also drops the per-category page caches,
  so a category shows the titles the refresh brought without its own manual refresh.
- Android: a player opened with a **saved mute** keeps the volume swipe inert — the
  restore counts as the mute button's, so the gesture cannot unmute it.
- Live TV: the remembered category is no longer abandoned seconds after launch — the
  last-channel resume applies only **inside** that category, instead of re-ranging the
  whole tab to "All channels" to reach a channel the category does not list.
- Live TV: Back from a session whose in-player channel list switched groups now returns to
  **that** group with the watched channel selected, instead of the group the tab had before
  the player opened.
- Windows: a failed VOD open now shows a native "Playback error" panel with Retry
  (and OK/Enter/Space) instead of a black screen — the Flutter error overlay was
  behind the native video surface.
- Android: the live player no longer mixes modes — a VOD session's title, synopsis and
  scrubber could be repainted over a live channel when the previous overlay's state
  outlived its route.
- Android: a channel change used to reset the aspect ratio the viewer had just picked;
  the player's own choice now outranks the launch value carried by a zap.
- Android: the auto-switch countdown no longer reopened the channel banner every
  second (the name blinked), and the Random zapping checkmark is correct at launch.
- Android: a double tap on live did nothing when "Seek" was selected; live always
  steps a channel now.
- Android: stepping to the next film or episode saves the outgoing title's position,
  so "Continue watching" resumes the one that was left behind.
- Android: a provider panel on the local network was unreachable whenever a proxy was
  configured (the proxy closed the LAN request); local addresses bypass it now.
- Windows: returning from the picture-in-picture window could restore a PiP-sized
  window, and the fullscreen button could show the wrong state after a PiP or VOD
  session — the window's real style is read at paint time now.
- Windows: the fullscreen and PiP buttons no longer take their glyph from Segoe MDL2,
  where `E740` is a single two-headed arrow and `E73F` is two arrows pointing at each
  other — both states are drawn as the same four corner brackets the Flutter overlay
  uses (outward to enter, inward to leave), in the full bar and the PiP mini bar.
- Windows: saved window placement restores the window to its monitor, including a
  maximized window and a window hidden to the tray across a display sleep/wake.
- Windows: Back/Escape can close playback while "Reconnecting..." is shown.

[Unreleased]: https://github.com/SNBogdanov/iptvs/compare/v1.0.12...main
[1.0.12]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.12
[1.0.11]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.11
[1.0.10]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.10
[1.0.9]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.9
[1.0.8]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.8
[1.0.7]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.7
[1.0.6]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.6
[1.0.5]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.5
[1.0.4]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.4
[1.0.3]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.3
[1.0.2]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.2
[1.0.1]: https://github.com/SNBogdanov/iptvs/releases/tag/v1.0.1
