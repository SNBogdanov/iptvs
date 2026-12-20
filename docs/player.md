# Player — full detail

`lib/player/player_screen.dart` coordinates a resolved `StreamInfo`, media_kit lifecycle, and two
platform-specific native-HDR paths. `lib/player/player_overlay.dart` contains the embedded
media_kit controls plus reconnect/error presentation. The compact rules live in CLAUDE.md; read
this before changing playback, preview, or overlay code.

## Android

Hands off to a native HDR player via the `iptvs/native_hdr_player` MethodChannel (`open`); falls
back to the embedded `media_kit` surface if unavailable. The native player is a self-contained
`ComponentActivity` (`android/app/src/main/kotlin/.../HdrPlayerActivity.kt`) that hosts a
**pluggable `PlaybackEngine`** (`.../player/`) behind a **Jetpack Compose overlay**, and uses
**two engines**:

- **`ExoPlayerEngine` (default)** — ExoPlayer/Media3 + MediaCodec hardware decode into a
  `PlayerView` (SurfaceView-backed). This is what gives **true HDR** (HDR10/HDR10+/HLG/DV-P8) on
  capable devices/displays, because the hardware decoder's HDR metadata reaches the compositor
  directly.
- **`MpvEngine` (fallback)** — wraps libmpv (`dev.jdtech.mpv:libmpv`, gpu-next/libplacebo,
  `MpvController.kt`) in a `SurfaceView`. Used **only** when ExoPlayer can't decode the video
  track (`ExoPlayerEngine.detectUnsupportedVideo`/decoder error → `onUnsupportedVideo` →
  `HdrPlayerActivity.fallbackToMpv()`) — chiefly **Dolby Vision Profile 5** (single-layer, no
  HDR10 base) on non-DV hardware (e.g. Samsung Galaxy), which mpv software-reshapes (`hwdec=no`)
  and **tone-maps to SDR** (mpv's GL render path can't signal HDR to an Android surface). The
  fallback is device-aware: on DV-capable hardware ExoPlayer handles DV in hardware and it never
  fires. **DV P5 reshaping needs a libplacebo built with `libdovi`** (the stock
  `dev.jdtech.mpv:libmpv` lacks it → green/magenta), so the app vendors a **libdovi-enabled AAR**
  at `android/app/libs/libmpv-dovi.aar` (`implementation(files(...))`, committed via Git LFS,
  ~48 MB) — built from the fork
  [`GCHOfficial/libmpv-android@libdovi`](https://github.com/GCHOfficial/libmpv-android/tree/libdovi)
  (the source of truth; forked off the v1.0.0 tag for `MPVLib` API parity). Recipe + rebuild in
  [`android/app/libs/README.md`](../android/app/libs/README.md) + `android/app/libs/fork/`.
  `jniLibs.pickFirsts` keeps this `libmpv.so` over media_kit's (verify it has
  `pl_dovi_metadata`).

**The stream's route is a Settings choice, per content kind.** `Settings -> Proxy` ends with
"Streams through the proxy: Live / Movies / Series" (an episode counts as series,
`lib/data/stream_kind.dart`), resolved once per route by `streamProxyEndpointFor` and sent to the
player as `proxyHost`/`proxyPort`/`proxyType`. Both Android engines honour it, and they honour it
the same way because both read `StreamRoute` (`player/StreamRoute.kt`): ExoPlayer's stock
`DefaultHttpDataSource` sits on `HttpURLConnection`, which has no proxy hook, so a proxied stream is
fetched through **`OkHttpDataSource`** with a `java.net.Proxy`; mpv gets `http-proxy` with the scheme
spelled out (`http://` or `socks5://`). The shared preview engine takes the same route and includes
it in its engine-reuse key, so toggling the switch cannot leave the next preview on the old path.
Every switch defaults **off** — a player never used Dart's `HttpOverrides`, so before this setting
existed every stream went direct. Detail: docs/sources.md "The HTTP proxy".

**Buffer policy (time-to-first-frame).** `ExoPlayerEngine` builds its `ExoPlayer` with an explicit
`DefaultLoadControl` fed from the pure `ExoBufferPolicy` object (same file, pinned by
`ExoBufferPolicyTest`). Without it media3's defaults apply, and
`DEFAULT_BUFFER_FOR_PLAYBACK_MS = 2500` means **2.5s of black on every Android open** — zap,
EPG-grid play, *and* preview start, since `SharedEngine.openPreview` runs the same engine — plus
5s after every rebuffer. The tuned values are 1000 ms to start, 2000 ms to resume after an
underrun, a 15s/50s sustained window, and `prioritizeTimeOverSizeThresholds = true` (IPTV bitrates
vary too much between providers for a byte-based threshold to give a predictable startup budget).
The start/resume thresholds are a **floor, not a target**: a stream that can't reach the resume
threshold sits in `STATE_BUFFERING`, and 8s of that (`ReconnectPolicy.STALL_RECONNECT_MS`) makes
the Activity's watchdog reload the source — so pushing them toward the stall threshold would turn
ordinary underruns into a reconnect loop. The ≥4x margin between them is what the JUnit test pins,
along with the ordering `DefaultLoadControl.Builder` asserts at build time.

**The Dart embedded media_kit surface is a fallback only on Android.** `MainActivity`'s
`iptvs/native_hdr_player` `open` handler always replies `true` — engine selection, including the
mpv fallback, happens *inside* `HdrPlayerActivity` — so `_tryOpenNativeHdrPlayer` returns false
only when the channel itself fails (`MissingPluginException`, the 10s timeout, a
`PlatformException`). `PlayerScreen._nativePlaybackLaunched` therefore starts **true on Android as
well as Windows**, and `_playbackSurface` checks it *before* touching `_controller`: on the happy
path the `VideoController` and the `Video` widget tree are never built at all. That matters
because constructing an `AndroidVideoController` costs an `Utils.IsEmulator` channel round-trip, a
decoder query, a SurfaceTexture/ANativeWindow allocation and ~10 mpv property sets, all on the
main isolate during exactly the frames that decide time-to-first-frame. `_controller` is `late`
for this reason — **reading it is what constructs it** — so nothing may read it before the
fallback is genuinely taking over. The fallback branch in `_open` calls `_ensureEmbeddedController()`
(forcing the lazy build *before* `_configureNativePlayer` applies the embedded mpv options, since
`VideoController` creation sets `vo`/`hwdec` itself) and then flips the flag to false. The
media_kit `Player` itself stays eager (it's what `initState` wires every stream listener to) and
so its `ResourceCounters.mediaKitPlayers` accounting is unchanged.

Both engines drive the same engine-agnostic `PlayerUiState` and respond to the same
`PlayerCallbacks`; the overlay (`PlayerControls`, `ListMenu`, `InfoPanel`, `PlayerTheme`,
`PlayerUiState`) is at parity with the Windows overlay — play/pause, ±10s, mute/volume, scrubber,
audio/subtitle/speed list-menus, aspect cycle, info panel, contextual hiding, a **live-channel
favorite star** (see below), and **D-pad nav** (single-press Back peels menu→info→hide→exit;
sliders are custom controls, not Material `Slider`, so the D-pad isn't trapped: while the scrubber
or the volume slider holds focus, Left/Right *is* the seek/volume step and Up/Down leaves the row).

**Back has one Activity-owned policy — and live zapping's key map sits at the same boundary, ahead
of it.** `HdrPlayerActivity.dispatchKeyEvent` consults `ZapKeyPolicy` first (`dispatchZapKey`, live
zapping's pure key policy — see "Android native input + banner (Phase 2)" under "Live zapping"
below) and returns before the Back check runs whenever a zap key claims the press, for the same
reason Back itself is decided here rather than in Compose: one physical press must not be read
twice. It then consumes hardware and remote Back on both key-down and key-up before a focused
Compose control can eat it; key repeat is ignored so a held button peels only one rung. Gesture
navigation reaches the Activity's lifecycle-aware `onBackPressedDispatcher` callback; Compose does
not register a second Back handler.
`PlayerBackGuard` rejects duplicate key/dispatcher callbacks within 120ms on TV images that route
one physical press through both paths. `handleSystemBack` then applies
`nextPlayerBackAction`: close menu → close info → hide controls → exit. Keeping the state change at
the Activity boundary prevents one physical press from being handled once by the Compose key path
and again by Android's Back dispatcher. The visible overlay Back arrow remains an explicit Exit
command rather than a system-Back gesture.

**Immersive fullscreen + display cutout.** `hideSystemUi()` uses
`WindowInsetsControllerCompat` with `BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE` (the supported
equivalent of the old `SYSTEM_UI_FLAG_IMMERSIVE_STICKY`). The pre-API-30 `systemUiVisibility` flag
set was removed: under edge-to-edge enforcement (targetSdk 35+) its `LAYOUT_*` half is meaningless,
because `setDecorFitsSystemWindows` is disabled and the window is already edge-to-edge.
`WindowCompat.setDecorFitsSystemWindows(window, false)` is still called — it is what produces
edge-to-edge layout on API 26–34, and is the no-op on 35+, not the reverse.

The Activity sets `LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES` (API 28+) so video reaches the
physical edge of a notched phone instead of being letterboxed away from the cutout — the DEFAULT
mode letterboxes in landscape, which is the orientation a player is actually used in. That is safe
**only because the overlay insets itself**: `ControlsOverlay` keeps its scrim full-bleed but wraps
its control `Column` in `safeDrawingPadding()`, and the menus/info layer is wrapped as one group the
same way. So only video extends under the cutout, and a transient swipe-revealed system bar never
covers a control. When changing the overlay layout, keep new chrome inside one of those two inset
groups rather than aligning it against the raw window edge.

**The surface behind the picture is pure black, not the app's `Ink`.** `Ink` is a dark blue-grey
(`0xFF0E0F13`), which is right for the app's own pages and wrong in a letterbox: a portraited
16:9 stream showed wide grey bands and read as "the player has a grey background" rather than as a
cinema screen. The Compose root paints `Color.Black`; the window background was already black.

**On a TV that is not enough**, because `safeDrawingPadding()` reports zero insets on essentially
every Android TV while the panel may still crop. `PlayerDimens.TvEdgePadding` (40 dp) and
`TvEdgeExtraVertical` (+14 dp on the outer edge only) carry that job, selected through
`edgePadding(isTv)`/`edgeExtraVertical(isTv)` so phone and tablet geometry is byte-identical. The
numbers are derived, not chosen: a 1080p TV is a 960×540 dp layout, so the 5% guideline safe area
is 48/27 dp while the legacy worst-case crop is ~2.5% per side — **24 dp**, exactly where
`EdgePadding` already sat, i.e. the chrome was resting precisely on the crop line with no margin
at all. 40 dp is that 24 dp of crop coverage plus 16 dp of genuinely visible margin. The vertical
extra lands on the outer edge only so the bars don't grow taller on a 540 dp-tall layout. Two
bar-clearance offsets must track it — the info panel's `top` and `ListMenu`'s `bottom` — or on TV
the panel opens inside the taller top bar and the menu hides under the taller bottom bar. Still
**needs on-device confirmation**, ideally on one set with overscan deliberately enabled and one
modern set (to check it doesn't merely look wasteful).

**Live favorite star** (`PlayerUiState.canFavorite`/`isFavorite`, shown only for live channels):
the Dart host owns the favorites store, so it seeds the initial state via an Intent extra
(`EXTRA_CAN_FAVORITE`/`EXTRA_IS_FAVORITE`) and reads the final state back on exit
(`RESULT_FAVORITE`, relayed by `MainActivity` in the `nativeClosed` args) — the Activity toggles
its own `uiState.isFavorite` locally. **Since Phase 2 it also reports live**, over the zap channel
(`nativeZap "favorite:0"`/`"favorite:1"`), because a session that has zapped away from the launch
channel needs the toggle applied to whichever channel is actually current, not the one
`RESULT_FAVORITE` will describe at close. Both reports are absolute (never a toggle), so they can
never disagree, and `RESULT_FAVORITE` stays as the one report guaranteed to survive a kill. Dart
applies either through the same `FavoritesController.toggle` the channel list uses, so an in-player
toggle shows up in the list on return.

**An aspect chosen in the player is the channel's state, and every zap payload carries it.** Each
`zapTo` re-states the framing of the channel it is moving to — its own pin or the device-wide mode,
rebuilt by Dart from `ZapCatalog.aspectLabelFor`/`aspectPinnedFor` on every settle — so the Activity
applies the payload unconditionally. It used to keep the locally cycled value for the rest of the
session (`aspectChosenLocally`), which meant unpinning on one channel and zapping back to a pinned
one rendered the pinned channel in the previous channel's mode. Dart is kept in step by
`reportAspect` (`nativeAspect`, each cycle) and by RESULT_ASPECT at exit. The embedded media_kit overlay carries the same star,
toggling the store directly. **Every surface draws it in the same slot** — the control row,
immediately right of "Go to live" — at that row's ordinary button size: Kotlin `RightCluster`,
iOS `clusterStack`, the Windows GDI `BottomLayout::favorite`, the shared Flutter `cluster`, and the
Linux Lua OSD (pinned by `overlay_layout_test.lua`, which asserts the star shares a row with the
aspect chip and is nowhere near the top bar).
Top-right **badges**: resolution, HDR, FPS, source name, and a clock (clock on TV only —
`UiModeManager`). **Live extras**: an EPG now/next + programme-progress strip where the VOD
scrubber sits, and a **"Go to live"** control (shown once behind the edge) that reloads the source
to the live edge; the LIVE badge greys when behind. Most control logic lives in Kotlin, but the
Dart `open` call passes `title`/`sourceName`/`isLive`/EPG now-next/headers/subtitles, and
`MainActivity` calls back `nativeClosed` so the Dart route pops on exit.

The transport row draws **previous/next** beside play/pause when Dart sends
`stepEnabled` (live zapping or VOD stepping; fails closed). They send the shared
`zap:down`/`zap:up`, so the route decides between channel and entry. On live, the
right cluster carries **two toggle buttons** — a shuffle glyph for random zapping
(`zap:random`) and a bolt for auto-switch (`zap:auto`), each tinted
with the accent while it is on. They replaced a three-dot overflow menu: a remote
had to open a menu to reach either, and the state only showed as a checkmark
inside it. Both remain Dart-owned toggles acknowledged by the zap banner, so the
buttons carry no state copy that could disagree with the session.

**A player restored without its Flutter host reopens the app instead of pretending to work.**
Android can kill the backgrounded app and later recreate only the task's top `HdrPlayerActivity`;
the Dart route that owns every one of those commands — next/previous, random, auto-switch, the pace
menu, the resume report — is then gone, while play/pause and the menus, being local, still respond.
That was reported as "half the buttons don't work" after returning from Recents (`logcat` showed
`native (no Flutter host)` every five seconds). `onCreate` now checks `MainActivity.instance` and,
without a host, starts `MainActivity` (`NEW_TASK | CLEAR_TOP`) and finishes — a cold app start, with
its profile PIN gate, beats a player whose chrome cannot act. `logNative` correspondingly falls back
to `logcat` (`iptvs.hdr`) when the host is gone: the exportable diagnostics log needs Dart, so the
one line that explained this outage used to disappear with it. **Settings → "Keep running in the
background"** asks for the system's battery-optimisation exemption (`android_background.dart`), which
makes the kill far less likely in the first place; the tile names Samsung's own Device care lists
("Background usage limits", "Auto-launch"), because the standard exemption does not cover them.

**Two of those buttons also answer a long press**, on touch and on a remote: the **channel list**
opens the quick list one rung higher, on its *categories* mode with the current category selected
(`zap:categories`), and the **bolt** opens the auto-switch **pace** menu (`zap:dwell:<seconds>`).
Both exist because a phone has no Left key and no overflow menu: without them the categories were
one invisible Back-rung away and the pace lived only in Settings. The pace menu is the same
`ListMenu` primitive as the track menus, with the checkmark on the current value; the ladder comes
from Dart (`dwellOptions` on `setZapModes`), so the native side draws it and never decides what
"10 s" means. A tap still does the old thing — open the list, toggle the mode — and the long press
adds the second meaning rather than an extra control.

**On Windows the same hold is wired into the native GDI bar.** A 500 ms press on the
bolt opens `NativeMenuKind::kZapPace` above the button — the pointer equivalent of the touch hold —
while a click still toggles the mode; a held OK on the focused bolt opens it on **release**, exactly
as it does on Android. The rows and the checkmark come from the same `dwellOptions`/`dwellSeconds`
push on `setZapModes`, so there is no second ladder. Because the panel's rows are hit-tested with
the pointer, an open pace menu is also **steppable from the keyboard**: Up/Down move one rung and
send `zap:dwell:<seconds>` immediately (Dart persists it and the check follows), Enter/Space close
it, Escape peels it like any other menu. Without that the keyboard route would open a panel it
could not operate.

**A hold also works from a D-pad, and the menu opens on release.** A remote sends no long-press
event, so the focused button counts OK's key repeats as a hold and fires on the key **up**: firing
while it was still down moved focus into the menu, and the remaining repeats then activated the row
under the cursor and closed it again — a held OK used to toggle the mode several times a second
instead. Touch holds have the mirror problem, because a hold can deliver its click at the release
point, which is exactly where the panel has just appeared; the pace menu therefore ignores a row
selection for 400 ms after it opens (`PlayerUiState.dwellMenuOpenedAtMs`), so the gesture that
opened it cannot also choose a period.

**A tap outside an open list menu dismisses it**, the same rule the quick list follows and the first
gesture a touch user tries on a panel with no Back key under their thumb. A full-size backdrop is
drawn *before* the panel — a row still gets its own tap — and *above* the control bar, so the tap
that dismisses the menu never also presses a button hidden underneath: one gesture, one action. The
backdrop also guards the panel's **own opening gesture**, since a hold fires while the finger is
still down (the pace menu on its release, the aspect menu on its long-press start) and its tail
would otherwise read as "a tap outside": a tap is ignored for 400 ms after the panel appears,
counted from the panel's own composition and restarted when another menu replaces it. Back still
peels the menu on a remote.

The PiP and channel-list controls use their Material pictures everywhere:`picture_in_picture_alt` (the frame with the inset screen; Android, the shared
Flutter overlay and a hand-drawn glyph in the Windows GDI bar, since Segoe MDL2
has no PiP codepoint) and a **list** for the channel list (Material
`format_list_bulleted` on Android, the shared overlay and the Lua OSD; MDL2
`E8FD` in the GDI bar). **Zapping's own toggles** are the two Android buttons:
Shuffle for random, a **bolt** for auto-switch — the bolt is the "zap" picture
and belongs to the mode, not to the list. The PiP button used to be a "PiP" text
chip on Windows and in the shared overlay.

**Orientation (Android).** The right cluster carries a rotation button between the aspect chip
and PiP: `Icons.screen_rotation` follows the device (`fullSensor`, all four sides), and
`Icons.stay_current_landscape` pins landscape. The lock asks for
`SCREEN_ORIENTATION_SENSOR_LANDSCAPE`, **not** `LANDSCAPE`: both landscape sides stay available
and the **sensor** picks which one is up, so turning the phone the other way keeps the picture
and the text upright instead of showing them upside down. The button is tinted while locked, and
it is hidden on devices without an accelerometer (TVs), where it could not change anything.
Android 16 ignores orientation requests on large screens for apps targeting API 36; phones are
unaffected.

**The lock lasts exactly as long as a player window.** The choice is stored in the player's own
native preferences (`iptvs_player` / `orientation_locked`, written when the button is pressed) and
read in `onCreate`, so it survives a channel change, a process death and a full app restart. It is
applied with `requestedOrientation` **on `HdrPlayerActivity` only** — the channel list, Settings
and every other screen are separate Activities and keep following the device, so leaving the
player ends the effect without any reset call. `PlayerOrientation.requestedFor` holds the mapping
and a JVM test (`PlayerOrientationTest`, `./gradlew :app:testDevelopmentDebugUnitTest`) pins it,
including the stored key names: swapping `SENSOR_LANDSCAPE` for `LANDSCAPE`, or renaming a key,
would otherwise be invisible without a phone in hand.

**In portrait the bottom bar is two rows, or three only when the volume slider really needs
its own.** A 360 dp phone leaves ~312 dp inside the edge padding, and VOD is the widest case:
play, Prev/Next, ±10 s and mute is ~304 dp, so a fixed-width volume slider after them pushed the
mute button and the track off the right edge (reported as "mute and the volume bar don't fit").
`BottomBar`'s `compact` branch therefore draws the transport **with mute on it** in one `FlowRow`,
then the slider and the contextual cluster in a second `FlowRow` that wraps only when they do not
fit together. Volume hidden, or a live cluster small enough to sit beside a 120 dp slider, gives
two rows; a VOD cluster plus the slider gives three. This replaced a fixed three-row layout in which
hiding the slider left mute alone on a row of its own — "a whole strip of picture for one button".
`VolumeSlider` is the track alone; landscape draws it inline after the transport at the same 120 dp.
The compact breakpoint is unchanged at 560 dp (`PlayerDimens.compactWidth`).

**The live cluster's seventh control fits the row in portrait.** Six 44 dp buttons plus the aspect
chip already fill a 384 dp phone body inside the edge padding; the live cluster also carries the
shuffle and bolt buttons, so the bolt wrapped onto a row of its own (the reported "last button
alone"). The compact branch now provides `PlayerDimens.CompactButtonSize` (40 dp) and
`PlayerDimens.CompactGap` (6 dp) through `LocalControlSize`/`LocalControlTextPad`, which the icon
and text controls read; 7 × 40 + 6 × 6 = 316 dp fits the ~336 dp body, and the text chips get a
10 dp horizontal padding instead of 14. Landscape and television keep 44 dp / 8 dp.

**Holding "Go to live" catches up at double speed (Android).** A tap keeps the shipped behaviour —
reload to the edge. A hold **resumes** the stream if it is paused (a raised speed on a paused player
would move nothing), plays at `CATCH_UP_SPEED` (2×) while the finger stays down, and restores 1× on
release; the chip's label becomes `Catching up ×2` for as long as the speed is raised, so the state
is visible. The hold is the tap detector's `onLongPress` plus a passive pointer loop that only waits
for the press to end (`detectTapGestures` has no "long press ended" callback, and the speed must not
stay raised after the user lets go). A zap or a "Go to live" tap calls `stopCatchUp()`, so no new
stream ever inherits the rate. At the edge the extra speed simply buys nothing — the source cannot be
outrun — and the button disappears once the session is live again.

**The chrome stays up while the hold is in progress.** `PlayerUiState.pinned` includes `catchingUp`,
because a catch-up lasts as long as it takes and the normal 4.5 s auto-hide fired *under the finger*
— the button left the screen mid-hold, which is exactly what a held control must never do. The
handlers are read through `rememberUpdatedState`, so the recomposition that changes the label to
`Catching up ×2` cannot restart the pointer detectors: keying them on fresh lambdas restarted the
gesture mid-hold and dropped the release callback, leaving the speed raised after the finger lifted.

**"Go to live" re-resolves through the same single-flight gate the reconnect watchdog uses**
(`ResolveGate` in `android/.../player/LiveResolve.kt`, `HdrPlayerActivity.withFreshLiveLocator`):
the currently-held locator may already be spent (a Stalker `play_token` the portal killed), and
two concurrent `create_link` calls would exceed a single-connection account, so whichever of "Go
to live" or the watchdog gets there first owns the round trip and the other bails. This makes
`pollLiveReconnect`'s early-return necessary, not just tidy: while a resolve is in flight, both
`ended` and `isBuffering` read `false` (the engine sits in its terminal state with no further
transition callback, and `reconnectLive` already cleared `ended` before the round trip started),
which the 500ms progress ticker would otherwise read as "healthy" and use to clear the
reconnecting chip and reset the backoff counter every single tick of the wait — so the ticker
checks `resolveGate.inFlight` and returns immediately whenever a re-resolve already owns the next
reload.

**The live EPG strip is one layout, shared by every overlay that draws its own chrome.** Where the
VOD scrubber sits, a live channel gets three stacked rows: the current programme's title with its
`HH:mm – HH:mm` range right-aligned opposite it, a thin elapsed-progress bar, then
`Next · HH:mm – HH:mm · title`. That is Kotlin `LiveEpgStrip`, iOS `epgStrip`, the Windows GDI
`epg_title`/`epg_time`/`epg_progress`/`epg_next` rects, and — since the Windows SDR/HDR parity fix —
Dart `EmbeddedPlayerControlsState._liveEpgStrip`. The **LIVE pill is a top-bar badge** in all of
them, and the badge cluster reads source, LIVE, resolution, HDR, fps, clock left to right. No guide
for the channel → the strip is dropped entirely (a bar frozen at 0.0 reads as "still loading"), and
only the pill remains.

The shared Flutter overlay used to do neither: it compacted now/next into one ellipsized line under
the *title* and put a `LIVE ▸ progress ▸ title` row where the strip belongs, so the two Windows
surfaces — which show the same channel to the same user, chosen only by whether the stream is HDR —
looked visibly different. The Windows GDI cluster was also the only one ordering its badges
fps/resolution/LIVE and writing `Next: title (HH:mm - HH:mm)`; both now match everything else.
Pinned by the "live EPG strip (parity with the native overlays)" group in
`test/player_overlay_test.dart`.

**The volume slider is a chip, so its focus is visible.** It is the one focus stop in the Compose
overlay that isn't a button, and its focused state used to be a 2 dp ring on a 14 dp thumb — walking
onto it with a D-pad read as "focus disappeared", the same symptom as the "Go to live" stranding
below but harmless. `SlimSlider(chip = true)` gives it the same rounded fill and focus colour as its
neighbours in the transport row. Opt-in, because the VOD scrubber spans the bar and stays a bare
track. One catch worth keeping: `ButtonBgFocused` **is** `Accent`, the slider's own fill colour, so a
focused chip draws its track and thumb in white instead — otherwise the value vanishes into its own
background.

**"Go to live" hands focus to play/pause before it disappears.** It is the only control in any
overlay that *removes itself while you are standing on it*: pressing it reloads to the live edge,
`liveSynced` flips true and the button leaves the tree. On Android TV that took the D-pad with it —
Compose had no focused node left inside the overlay, so no arrow key did anything until Back tore
the whole player down. `RightCluster` now moves focus to play/pause on the press, and again from an
`onDispose` if the button vanishes while focused for any *other* reason (the reconnect watchdog
reaching the live edge by itself). The Windows GDI keyboard ring had the same shape in a quieter
form — the ring is rebuilt every paint and the stale index silently pointed at whichever control
slid into that slot — so it parks `g_native_focus_index` on play/pause for the same command.
Verified on the TV emulator: pause → focus the chip → OK → the chip goes, the stream returns to the
live edge, and focus is on play/pause with the D-pad still walking the row.

**"Go to live" is labelled with the action, everywhere.** The control that jumps to the live edge
(shown only once playback is behind it) read **"LIVE"** on Android, iOS and Windows and
**"Go to live"** on Linux and the shared Flutter overlay, while *all five* already declared
"Go to live" as its accessible name. "LIVE" was the wrong half of that split: the top bar carries a
LIVE **status** badge that greys at the very moment this button appears, so the screen showed the
same word twice for two different things, and the one that was actionable said nothing about what
pressing it does. Every surface now renders a plain text chip reading `Go to live` — no icon, which
is what the other text buttons in that row (speed, aspect) already do; the Windows chip widened
54→92 px to fit. The shared overlay still collapses to an icon below `kCompactControlsWidth`, a
width no native surface reaches. Confirmed on the TV emulator by pausing a live stream (LIVE badge
greys, `Go to live` appears leftmost in the right cluster).

**Badge *labels* are one contract too**, not just their order: `4K`/`1440p`/`1080p`/`720p`/`SD` on
deliberately loose thresholds (a 1088-tall stream is 1080p), a compact `DV`/`HDR10+`/`HDR10`/`HLG`/
`HDR` — **nothing at all for SDR** — `50fps`/`23.976fps` with no space, a source name truncated at
20, and a dated clock on the pointer/TV surfaces — the machine's own regional **long date + short
time** on Windows (see "The clock badge's regional format"), and the hand-rolled English
`Sat 8 Aug · 16:02` (unpadded day) with nothing resolved — with bare `HH:mm` under `touch`,
matching the iOS controller. (Before the regional format landed, the GDI overlay earned the
unpadded day from MSVC's `%#d` and the Dart badge hand-rolled the same shape, while the Lua one
builds it from `os.date('*t')` because `os.date`'s `%a`/`%b` are locale-dependent.) Kotlin `PlayerUiState`, Swift `BadgeFormatting`, the GDI
`ResolutionBadge`/`HdrBadge`/`FpsBadge` and Dart's top-level `resolutionBadgeLabel`/`hdrBadgeLabel`/
`fpsBadgeLabel`/`sourceBadgeLabel`/`playerClockLabel` (`player_overlay.dart`, pure and directly
tested) all implement it. The shared overlay previously printed `3840×2160`, `50.00 FPS`, the *full*
dynamic-range label and a bare `SDR` badge no other surface shows; the GDI overlay had drifted to an
exact `h >= 1080` tier test (calling a 1088-tall stream 720p), `25 fps`, and a 22-character source
truncation. `FormatFps` keeps its spaced form for the info panel's "Frame rate" **row** — the
natives split badge and reading form the same way.

**The Linux Lua OSD is on the same layout** (`linux/mpv/iptvs_overlay.lua`, the Wayland-HDR window):
the programme line under the title is gone, the LIVE pill moved into the top-bar badge run
(`live_pill_badge`, right-anchored to match `badge`'s contract), the badges use the shared compact
labels (`resolution_badge`/`hdr_badge`/`fps_badge`/`source_badge`/`clock_badge` — `dynamic_range()`
still returns the *full* label for the info panel), and the bottom bar draws the three-row strip.
`bottom_h` grows by `px(34)` **only** for live-with-guide, which keeps the old gap between the strip
and the transport row; the scrim takes `bottom_h` and the list menu already anchors to `by`, so both
follow for free. Everything is in `px()`/`fs()`, which scale with window height, so the info panel
can't collide with the taller bar at any size.

**It is also the first Linux OSD change with a test.** `linux/mpv/overlay_layout_test.lua` stubs the
three mpv modules the script requires, renders a frame per scenario and asserts on the emitted ASS
events — row order, the badge order, the strip clearing the transport row, no raw `1920×1080` or
`50.00 FPS`, VOD keeping its scrubber. `lua linux/mpv/overlay_layout_test.lua` runs anywhere Lua 5.1
does (mpv's own dialect). **CI no longer runs it** — Linux left the build entirely (no Linux job, and
the `Analyze & test` gate runs on Windows), so this harness is now a local check only; run it by hand
after touching `linux/mpv/*`. It proves the geometry is *ordered and clear*, not that it *looks right*
— the Wayland+HDR session check is still outstanding.

**FPS** comes from `Format.frameRate` when present (container-declared, authoritative); otherwise
it's derived **once** from a short burst of real frame-presentation timestamps
(`ExoPlayer.setVideoFrameMetadataListener`, `ExoPlayerEngine.onVideoFrameMetadata` — median of
`FRAME_SAMPLE_TARGET` consecutive intervals, snapped to a standard rate), then frozen — not a
continuously re-measured/live-jittery number. Falls back further to the older
rendered-frame-counter/wall-clock heuristic (`measureFps`) only if the frame-timestamp method
never converges for a given device/stream.

**Dynamic range** (the info-panel "Dynamic range" + HDR badge) is read from the **decoder's
output `MediaFormat`** via a custom `HdrRenderersFactory`/`MediaCodecVideoRenderer`
(`player/HdrRenderersFactory.kt`, `onOutputFormatChanged` →
`KEY_COLOR_TRANSFER`/`KEY_COLOR_STANDARD`/`KEY_HDR10_PLUS_INFO`), **not** from `Format.colorInfo`
— for HEVC-over-MPEG-TS the HDR signalling is in the in-band VUI/SEI the TS extractor drops, so
`colorInfo` reads SDR while the decoder/HDMI go HDR. The decoder value is authoritative (matches a
system HDMI-InfoFrame overlay) and is the only source that distinguishes **HDR10+** (per-frame
`KEY_HDR10_PLUS_INFO`) from HDR10; `Format.colorInfo` remains the fallback until the decoder
reports. `PlayerTheme` mirrors `lib/theme.dart` tokens; Inter is bundled in `res/font`.

Note: both media_kit and the libmpv AAR ship `libmpv.so` — `app/build.gradle.kts`
`packaging.jniLibs.pickFirsts` keeps the libplacebo one; minSdk is raised to 26 (libmpv
requirement).

## iOS

**Status: implemented; on-device validation pending — see docs/ios.md for the full design,
decision record, and on-device test protocol.** Its overlay tracks Android's control set with two
deliberate differences: it carries an **`AVRoutePickerView`** (the only control in the app with no
Android counterpart — AirPlay is an AVFoundation capability no other platform here has), and its
"a pinned overlay never auto-hides" rule has an iOS-only third rung, the route sheet, because
AVKit presents that itself and nothing inside it reaches `pokeControls`. Its clock badge is
deliberately not TV-gated the way Android's is. Details and the on-device checklist are in
docs/ios.md. iOS gets a native surface too, the same shape as Android and Windows:
`IptvsPlayerViewController` (`packages/iptvs_ios_player/`) is a **presented** `UIViewController`
owning an `AVPlayerLayer` — `.overFullScreen`, not `.fullScreen` (the latter delivers a Flutter
`AppLifecycleState` transition to the preview-stop observer, the update flow, and the
cloud-sync timers, none of which should fire just because the player opened),
`isModalInPresentation = true` (exit is always explicit — see docs/tv-navigation.md), and its
own chrome built for parity with the Android Compose overlay and the Windows GDI overlay rather
than the stock `AVPlayerViewController` controls (rejected — the Back ladder, control-visibility
observability, and custom-control layering all needed a seam the stock class doesn't expose; see
docs/ios.md "Why not `AVPlayerViewController`").

- **Two engines, chosen in Dart.** `selectIosEngine` (`lib/player/ios_engine.dart`) is a pure
  function of the resolved URL — the trigger is the container, which Dart already knows from the
  resolved locator — mirrored defensively in Swift (`EngineSelection.swift`'s `selectEngine`,
  which only rejects an impossible scheme and never overrides Dart's choice). **AVPlayer**
  (default) plays HLS and MP4/fMP4 and is the only path to real HDR10/HLG/Dolby Vision, PiP,
  AirPlay, and lock-screen controls. **libmpv via media_kit** (fallback) plays everything else —
  raw MPEG-TS, MKV, non-HTTP schemes — always tone-mapped SDR on iOS (`libmpv-darwin-build`
  forces 10-bit VideoToolbox output down to 8-bit BGRA under `TARGET_OS_IPHONE`; no PiP). An
  extension-less locator (Stalker/MAG `create_link`) routes to mpv by default, so a Stalker
  portal gets HDR only when `create_link` happens to return an `.m3u8` URL — see docs/ios.md for
  the full routing table and the coverage-asymmetry argument behind the extension-less default.
  Every `PlayerScreen` open passes a stable `iosEngineKey` (`channel_list_screen.dart`:
  `channel.id` for live, `item.id` for VOD, `'catchup:${channel.id}'` for catch-up), which
  `_handleIosEngineFailed` feeds into `IosEngineMemo.markMpvOnly` on an AVPlayer failure —
  deliberately scoped per call site so an archive-container failure can never downgrade the live
  channel to mpv, or vice versa; a null key is a documented opt-out, never a wildcard.
- **`iosManageAudioSession: false` is set at both `PlayerConfiguration` sites** —
  [player_screen.dart:291](../lib/player/player_screen.dart#L291) and
  [live_preview_controller.dart:113](../lib/screens/live_preview_controller.dart#L113) — done, not
  pending: the option defaults to `true`, and mpv's `ao_audiounit` driver unconditionally calls
  `AVAudioSession.setActive:` on init/dispose otherwise, clobbering AVPlayer's session state
  (background audio, lock-screen controls) on every mpv engine teardown. `media_kit` is
  git-pinned to the merge commit carrying the option (media-kit/media-kit PR #1419, unreleased on
  pub.dev — docs/ios.md Constraint 1). Both sites construct a `PlayerConfiguration`
  independently — the option is inert off iOS, so this is a one-line invariant to preserve at
  each site, not a runtime-configurable thing to get wrong once and fix everywhere.
- **`engineFailed` is a cross-language handoff, not an in-process swap — and its reopen is gated,
  not immediate.** Android's `HdrPlayerActivity.fallbackToMpv()` switches `PlaybackEngine`
  implementations inside the same Activity, because both engines are reachable from Kotlin. On iOS
  libmpv is only reachable from Dart, so a Swift-detected AVPlayer failure (hard failure,
  never-started-within-10s, or started-but-never-showed-a-picture) tears down
  `IptvsPlayerViewController` and
  dismisses it; Dart re-resolves first for live (the failed AVPlayer attempt already burned the
  single-use Stalker `play_token`) and then reopens the same content on the embedded media_kit
  surface — but only once `decideIosFallbackAction` (`lib/player/player_screen.dart`) says
  something of this route is actually visible. The gate vetoes on any of three opinions (native
  PiP state, native app-active state, Flutter's own lifecycle — a `null` opinion is an absence,
  never a veto) and **cannot dead-end**: it re-evaluates on every Flutter lifecycle edge, on every
  native `hostVisibility` event, on a 1 Hz poll while pending, and after `kIosFallbackSurfaceAfter`
  (10s) it surfaces the error/Retry overlay while still waiting — a tap is the strongest visibility
  proof there is, since an off-screen route can't be tapped. One visible black beat on the happy
  path, on a route the routing rules already keep rare; see docs/ios.md "What routes to which
  engine" for the full gate design.
- **`resolveAgain` round-trips on reconnect and "Go to live"**, single-flight with each other via
  Swift's own gate — the same shape Android's watchdog now shares (see "Android" and "Live
  auto-reconnect" below); iOS was designed with the round trip from the start rather than
  retrofitted.
- No hardware Back: the Back ladder is expressed through gesture + an explicit exit control — see
  the iOS paragraph in docs/tv-navigation.md's Back-ladder section.
- **`setControlState` is no longer Windows-only** — `_drivesNativeControlState`
  (`lib/player/player_screen.dart`) is true for Windows (once its HWND exists) *and* iOS (once
  `IptvsPlayerViewController` owns playback), and the payload Dart pushes is split in two:
  `_presentationControlState()` — title, source name, EPG now/next, `isLive`/`liveSynced`,
  favorite state, `reconnecting` — is sent to **both** platforms, while the transport half
  (`playing`, `positionMs`/`durationMs`, volume, track lists, speed, aspect, `_streamInfoPayload()`)
  is appended **only for Windows**. iOS receives presentation fields exclusively because the
  presented controller's own `AvPlayerEngine` is the transport-truth authority there — the
  embedded `_player` sits idle reporting zeros while AVPlayer owns playback (the same reason
  `_persistPlaybackPosition` is a no-op on that path), so pushing Dart's transport state would
  overwrite the lock screen and chrome with a stopped player's numbers. On Windows the native HWND
  renders *this* `_player` (mpv via a `vo` swap), so Dart genuinely is the transport authority
  there and the full payload applies.
- **PiP** needs `UIBackgroundModes = [audio]` (already required just to background audio at all —
  docs/ios.md) and the same lifecycle discipline as the Android shared-preview handoff: the
  app-pause observer must stop the **preview** engine, never the fullscreen one, or a muted
  preview keeps decoding — and holding a provider connection — behind the launcher.
- **Cross-engine fullscreen handoff is implemented.** `decideFullscreenHandoff`
  (`lib/screens/channel_list_screen.dart`) takes a `crossEngineFullscreen` flag — the iOS
  analogue of Linux's Wayland-HDR case, collapsed into the same `FullscreenHandoff.stopResolveFresh`
  outcome — computed from `selectIosEngine` on the running preview's URL. An AVPlayer-routed
  channel stops the embedded preview outright (never paused, to avoid holding a second provider
  connection) and re-resolves fresh before the presented controller opens — structurally the same
  shape as Linux's Wayland-HDR "Preview→fullscreen handoff (HDR-escalation only)" below. See
  docs/ios.md "Known parity gaps" for the residual non-seamless beat and the benign
  preview-vs-fresh-URL race that follows from deciding it ahead of the final resolve.
- **The mpv path renders the shared Flutter overlay, in touch mode.** `PlayerVideoSurface`
  (`player_overlay.dart`) builds `EmbeddedPlayerControls` on **iOS as well as Linux/Windows**, with
  `touch: true`. This is not a cosmetic upgrade of a rare fallback: `selectIosEngine` rule 4 routes
  every extension-less `create_link` locator to mpv, so for a Stalker/MAG portal the embedded
  surface *is* the player, and it used to fall through to media_kit's stock `MaterialVideoControls`
  — which ignore `StreamInfo.isLive` and expose the HLS live window as a scrubbable
  `00:04 / 00:30`, breaking CLAUDE.md's "Live = no seek bar", on top of shipping none of the app's
  chrome (EPG, badges, go-to-live, favorite, track menus). **Android deliberately stays on the
  stock controls**: there the embedded surface really is a launch-failure fallback, and it has to
  survive an Android TV D-pad, which this overlay's Material sliders/`PopupMenuButton`s are not
  built for. The `touch` flag (default false, so Linux/Windows are unchanged) carries seven
  gated differences, each chosen to agree with the native `IptvsPlayerViewController` the same
  device reaches on AVPlayer-routed channels:
  - **Tap is the Back ladder**, the Dart twin of Swift's `playerTapAction`: peel info → hide
    visible chrome → reveal it. The pointer path keeps "a tap only ever shows" (hover already
    reveals; hiding under a cursor is wrong). The list menus are modal `PopupMenuButton` routes
    whose own barrier eats the outside tap, so they self-close on one press just like the native
    `closeMenu` rung. The bars **absorb** taps that miss a control under `touch` — a Flutter
    `Container` doesn't hit-test itself, and without that a press on bare gradient would fall to
    the background layer and hide the chrome the user was reaching for (UIKit views absorb by
    default). The explicit control still exits outright, skipping the ladder, and wears the native
    controller's **X** rather than a back arrow.
  - **No fullscreen affordance** — the Flutter route is already fullscreen, media_kit's
    `toggleFullscreen` would push a second `Video` route above the one `PlayerScreen` owns, and the
    native controller has no fullscreen button either. Dropping the double-tap recognizer also
    makes the show/hide tap resolve on the next frame instead of after `kDoubleTapTimeout`.
  - **≥44pt hit targets** in both axes, replacing chip sizes that are deliberately shorter than
    they are wide for a cursor. 44 is a floor, not a target: the roomy metrics below sit at 48pt
    and the dense ones sit exactly on 44, never lower.
  - **Two-row reflow at `kTouchReflowWidth` (560), not `kCompactControlsWidth` (720)** — badges move
    under the title, the button cluster under the transport, mirroring the native overlay's
    `applyCompactLayout` reparenting. This used to trigger off `kCompactControlsWidth`, the
    *pointer* feature-collapse threshold (see "Windows" below) — a real bug, not just a shared
    constant: a 667×375 landscape phone (iPhone SE/8 class) stayed one row on native
    (`PlayerDimens.compactWidth` is also 560) and went two-row here, and stacking rows is exactly
    the wrong answer on the shortest surface the app targets. `kTouchReflowWidth` now owns that
    trigger alone; `kCompactControlsWidth` keeps its 720 and its original pointer-only job. Above
    the reflow width the touch transport is wrapped in an `Expanded` rather than split off with a
    `Spacer`, so free space lands after the transport and the cluster stays hard right.
  - **Dense vertical metrics below `kShortOverlayHeight` (500pt tall)** — a phone in landscape is
    320–440pt tall, and the roomy desktop-sized paddings this overlay otherwise uses left almost no
    picture: measured before the fix, **49pt of visible video on live and 23pt on VOD**, out of a
    375pt-tall screen. Below the threshold, padding and badge gaps shrink and buttons drop from
    48pt to 44pt (the HIG floor above, never lower); the control set doesn't change and the VOD
    seek bar — the one real drag target — keeps its size. The fix restores a genuine video band on
    the shortest surface the app targets; the exact restored height is a test-suite assertion
    (`test/player_overlay_touch_test.dart`), not a number worth hand-carrying here.
  - **The info panel is banded between the two bars, not pinned at a hard-coded offset.** The
    pointer path still opens the card 76px below the top bar — a literal guess that only holds
    because the pointer overlay never reflows. Under touch the card is banded between the real
    top and bottom bars (mirroring the native `infoPanel.top == topBar.bottom + 12` /
    `bottom <= bottomBar.top - 12` constraints) and scrolls if it doesn't fit, instead of opening
    inside the top bar or running through the bottom one — the two failure modes the 76px literal
    produced the moment the badges reflowed onto their own row. Deliberate divergence from native,
    recorded so it isn't "fixed" later: UIKit resolves the same squeeze by lowering constraint
    priority, because it has no scroll fallback; scrolling is the better answer on a 375pt-tall
    screen.
  - **Dynamic Type is clamped to `kTouchMaxTextScale` (1.3).** The native controller sizes every
    label with a fixed `UIFont.systemFont(ofSize:)` — no `UIFontMetrics`, no `preferredFont` — so
    it ignores Dynamic Type outright; an unclamped Flutter overlay diverged from the controller the
    same user reaches on AVPlayer-routed channels for the same content. It was also a layout bug:
    at 2× the two bars alone exceed a 375–393pt-tall landscape phone, and the touch chrome
    *column* overflows where the old independently-`Positioned` bars silently overlapped instead.
    1.3 keeps some of the accessibility benefit rather than copying native's total refusal to
    scale — it is the largest bound at which the worst real surface (667×375, VOD, full control
    set) still fits. Pointer platforms are deliberately unclamped.
  All of the above (reflow, density, button sizing) resolves once per build into a public
  `EmbeddedOverlayMetrics` value class rather than being read off ad hoc —
  `EmbeddedOverlayMetrics.of(anySize, touch: false)` returns one fixed token set at every size,
  which is what keeps the pointer path (Linux/Windows) size-invariant **by construction**: a
  touch-only metric leaking into the pointer path is a failing pure test, not something a reviewer
  has to catch by eye.
  Aspect cycling stays at the full five mpv modes here (Fit/Fill/Stretch/16:9/4:3) rather than
  being cut to the native controller's three: that limit is an `AVPlayerLayer`/`videoGravity`
  constraint (docs/ios.md "Known parity gaps"), not a design choice, and mpv genuinely does all
  five.
  Auto-hide stays flat 4s, between the native 3.5s (VOD) and 4.5s (live). Nothing sets
  `SystemChrome.setEnabledSystemUIMode`, so the iOS status bar really does sit over this surface —
  `_barInsets` (`MediaQuery.paddingOf`) is what keeps the chrome clear of it and of the home
  indicator. Pinned by `test/player_overlay_touch_test.dart` (the pointer behavior stays in
  `test/player_overlay_test.dart`, which is untouched).
- **Top/bottom scrims self-size against the bar each backs**, the native-Swift counterpart of the
  reflow above: `topScrim.bottom == topBar.bottom + scrimFade` / `bottomScrim.top == bottomBar.top
  - scrimFade` (`scrimFade = 24`), rather than the old fixed `topScrimHeight = 180` /
  `bottomScrimHeight = 220` pair, which summed to more than a 375–440pt landscape phone's height —
  the two gradients met in the middle and dimmed the whole picture instead of leaving a clear band
  between them. A scrim now follows the bar it backs, including the live bottom bar's taller EPG
  strip pushing its scrim's inner edge down with it.
- **Parity gaps** (docs/ios.md "Known parity gaps"): no HDR10+, ever (AVFoundation exposes no
  per-scene ST2094-40 metadata, unlike the Android/Windows/Linux decoder-level reads); and no
  *seamless* preview→fullscreen handoff for AVPlayer-routed channels — the handoff itself is
  implemented (above), but every AVPlayer open is still a fresh resolve with one black beat,
  unlike Android's `SharedEngine` adoption or Windows' embedded hot-swap, because AVPlayer cannot
  adopt a running mpv session. An `IosSharedEngine` analogue that could close this gap is recorded
  as a deferred idea, not designed.

Read docs/ios.md before touching anything under `packages/iptvs_ios_player/` or
`lib/player/ios_engine.dart` — it carries the full engine-selection rule table, the fallback
engine's capability research (codec floor, the two open media_kit constraints), and the
on-device test protocol.

## Aspect modes, and why Fill and Stretch are both there

The aspect button cycles **Fit → Fill → Stretch → 16:9 → 4:3**, the same labels in the same order
on every surface. `Fill` and `Stretch` are not two words for one thing, and conflating them is the
easy mistake:

- **Fill** crops to fill the screen and *keeps the picture's shape*
  (`RESIZE_MODE_ZOOM`, mpv `panscan=1.0`, `videoGravity = .resizeAspectFill`, `BoxFit.cover`).
- **Stretch** distorts to fill and *keeps every pixel*
  (`RESIZE_MODE_FILL`, mpv `keepaspect=no`, `videoGravity = .resize`, `BoxFit.fill`).

Neither is strictly better. On a 20:9 handset, `Fill` costs 16:9 content about a fifth of its
width and 4:3 content a great deal more — so a viewer who wants the whole frame edge to edge asks
for stretch, and a zoom does not serve them. The app shipped only the zoom for a long time, which
is what prompted a user to write in asking for "stretch to allow full-screen viewing".

**The cycle is one shared list.** It lived in `_PlayerScreenState` as a private `_AspectMode` and
`_aspectModes`, which meant the Kotlin and Swift copies were pinned by their own tests and the
Dart one — the original — was not. It is now `lib/player/aspect_mode.dart`, and
`test/aspect_mode_test.dart` covers it.

**The mode is device-wide, and a channel can be pinned.** The choice used to live in the owning
source's settings, so opening a second provider re-framed the picture for no reason the viewer
could see — and because the channel list kept its own immutable `SourceConfig` snapshot, a change
made in the player was not even seen by the next open until the app restarted ("it keeps resetting
to Stretch"). Now:

- `AppSettingsStore.playerAspectMode()` holds one label for the whole device
  (`playerAspectLabel` is the synchronous mirror the routes read); a short press on the aspect
  button cycles it and saves it there.
- **Holding** the aspect button opens a menu with every mode plus **"Use global"**. Choosing a
  mode stores a **pin for that item** — a channel id, or a media item id for VOD — in the owning
  source's `settings['aspectPins']`, so it rides the existing cloud row; "Use global" clears it.
  The pin key is the item id, not the channel number a provider may reuse.
- Cycling on a pinned channel moves **its pin**, not the global mode: the button has to change the
  picture the viewer is looking at. Zapping to a channel resolves pin → global through
  `ZapCatalog.aspectLabelFor`/`aspectPinnedFor`, so the framing follows the channel.
- **A pinned channel shows it on the control**: the aspect chip is drawn with the accent border and
  accent label (Flutter `_textButton(active:)`, Compose `TextControlButton(active = …)`), so the
  viewer can tell whose framing is an exception without opening the menu. The menu's checkmark
  follows the same state — the current mode when pinned, "Use global" when not.
- The menu exists in the Flutter overlay (`_aspectButton` long press) and in Android's native
  Compose overlay (`PlayerMenu.Aspect` in `ListMenu.kt`, the same dark panel as the track/speed
  menus — a Material `DropdownMenu` drew the only white surface in the player). The Windows **GDI**
  overlay and the iOS native controller cycle only — their long press/right click is not wired yet,
  so on those surfaces a pin has to be set from a Flutter surface (or, on Windows, the embedded
  one).

**The live preview draws with the same framing.** The channel list's preview panel used to ignore
the mode entirely: the native preview's `AspectRatioFrameLayout` always took the picture's own
ratio, and the embedded one kept media_kit's default fit — so a channel pinned (or globally set) to
Fill played boxed in the list, and the panel and the fullscreen player disagreed about the same
channel. `LivePreviewController.start` now carries the label (`aspectLabel`, **required** like the
buffer preset, because a restart that forgot it would silently fall back to the default). Both paths
honour it: the Android shared engine applies it to `previewAspectFrame` under the same rules as
`ExoPlayerEngine.applyAspect` (ZOOM for Fill, FILL for Stretch, a forced ratio for 16:9/4:3, FIT
otherwise), and the embedded surface gets the mode's `BoxFit` plus mpv
`panscan`/`video-aspect-override`/`keepaspect` before the first frame. A change made in the
fullscreen player reaches the preview that is still running underneath through
`ChannelListScreen._syncPreviewAspect`, which the persist paths call.

**The picture's shape is the SAR-corrected one, everywhere.** `PlayerUiState.videoAspectRatio`
multiplies the coded size by the stream's **pixel aspect ratio** (media3's
`VideoSize.pixelWidthHeightRatio` / `Format.pixelWidthHeightRatio`), and both the fullscreen frame
(`ExoPlayerEngine.applyAspect`) and the **PiP window** (`HdrPlayerActivity.pipParams`) read it instead
of dividing `videoWidth / videoHeight`. Anamorphic SD is why: a 16:9 channel is commonly coded 720×576
with SAR 16:11, so the coded ratio is 1.25 — the PiP window came up in that shape and letterboxed the
16:9 picture inside it, reported as "on Android PiP is shown in 4:3", and the fullscreen frame was
squashed the same way until Fill's crop hid part of it. The shared preview gets the SAR folded into the
size it is handed (`onVideoSizeChanged`), and mpv needs none of it — `dwidth`/`dheight` are already
display-sized. `videoWidth`/`videoHeight` stay **coded** for the info panel's "W × H" readout.

**The default is chosen by the shape of the container, not by taste.** `defaultAspectModeIndex()`
returns **Fill on a television**, **Fit on a desktop**, and on a **handset or tablet** whichever
the window's own shape asks for. A TV is a fixed 16:9 panel that never rotates and usually matches
the content, so on 16:9 material — most viewing — Fill and Fit render identically; they differ only
on 4:3, where filling the screen is what a television viewer expects and where the black pillars
are what they complain about. A desktop window is whatever shape the user dragged it to, so the
same Fill crops continuously, by an amount that changes every time the window is resized, and
nothing on screen explains why.

**A handset was originally lumped in with the television, and that was wrong: it rotates.**
Nothing pins the player to landscape, so "a fixed shape that usually matches the content" only
described half of a phone's life. In portrait the window is roughly 9:20 and Fill opened on a
vertical sliver of the middle of the frame — a football pitch with no ball and no players, which
is exactly how it was reported. The window's aspect is therefore the input, tested against
`kFillMinContainerAspect` (4:3): landscape still opens Fill as intended, portrait opens Fit, and a
near-square foldable — where Fill would take 40% of a 16:9 frame — falls on the Fit side with it.
4:3 is the line because it is the narrowest shape television material was ever authored for; above
it Fill trims, below it Fill discards.

The container is read from `PlatformDispatcher`'s view rather than a `MediaQuery`, so the lookup
stays legal from the `late` field initialiser where `_PlayerScreenState` resolves its mode —
before the route's first build, and before its first `didChangeDependencies`. Physical pixels,
since the device pixel ratio divides out of a ratio. **An unreadable window falls to Fit**, the
mode that shows every pixel: being wrong there costs black bars, being wrong the other way costs
picture.

The stored choice still wins over all of it — someone who picked Fill on a phone keeps Fill in
portrait, because that is their answer rather than a guess.

It keys off `isTelevision`, `Platform` and the window, and deliberately **not** off which rendering
surface is in use. On Windows the native and embedded surfaces are selected purely by whether the
stream is HDR; a default read from the surface would frame the same channel differently on the same
machine depending on its dynamic range.

The Kotlin and Swift chrome types still initialise to `Fill`, and that is **not** a second copy of
this decision — every native open carries `aspect` on its payload, so their compiled-in value is
only what they hold before Dart tells them. It is kept identical between the two so the two native
surfaces cannot differ from each other when neither was told; Dart owns the actual rule.

This reverses an earlier decision to start every surface on Fit, and the reasoning that produced
it still holds where it applied. Fit was chosen because the Windows native surface was configured
with `panscan=1.0` while the embedded surfaces never applied panscan at all — so they rendered
letterboxed while the overlay's chip said "Fill". The bug was the *disagreement*, not the value.
The initial `panscan`, `keepaspect` **and `video-aspect-override`** sent to the native surface are
now **derived from the resolved index** rather than written out separately, so they cannot drift
apart again whatever the default is. All three, not just panscan: the index is restored from the
user's stored choice, so the surface can open on `16:9` or `4:3`, and only `video-aspect-override`
expresses those.

**The choice persists, per source.** It is stored on `SourceConfig.settings['aspectMode']` as the
mode's label (`SourceConfig.aspectModeLabel`), the same broad — not secret — blob the buffer
preset rides into the cloud on. Per source rather than globally because a user with an SD-heavy
provider and an HD one may reasonably want different framing for each, and because that blob
already exists. `channel_list_screen._persistAspectMode` writes it against the **owning** config,
so a cross-source favorite stores against its own provider like every other per-source lever, and
a label this build does not recognise is dropped rather than stored — it could only have come from
a newer build, and keeping it would hand this one a mode it cannot select.

It round-trips through the native players as well: Android receives `EXTRA_ASPECT` on the open
payload so `HdrPlayerActivity` starts on the mode the rest of the app is in, and returns the mode
the user left in as `RESULT_ASPECT`, relayed through `nativeClosed`. A change made in the native
overlay therefore persists identically to one made on the Flutter side, and the two surfaces
cannot end up remembering different modes for one source.

`RESULT_ASPECT` is reported for **VOD as well as live**, unlike `RESULT_FAVORITE` beside it, which
only a live channel has: framing is a property of the source, and a mode chosen while watching a
film is exactly as deliberate as one chosen on a channel.

Without persistence the mode reset on every open, so anyone who preferred the non-default pressed
the button again for every channel they started — which is the same complaint that produced the
Stretch mode in the first place, one layer up.

**`keepaspect` is restored by every mode, not just set by Stretch.** The modes are cycled, so
leaving Stretch has to undo it on the very next press; a branch that only sets what it needs
leaves the picture distorted in `Fit`.

**The embedded surface is framed by Flutter, not by mpv.** `media_kit`'s `Video` draws the texture
with a `BoxFit`, so the mpv properties that frame the native surfaces never reach it — which is
why `_AspectMode` carries both a `BoxFit` and the mpv properties on one object. The two surfaces
swap on the same machine depending only on whether the stream is HDR, and a framing that changed
with a stream's dynamic range would be a bug.

## The display cutout

**The chip's width is measured on Linux and hand-set on Windows.** The Lua OSD sizes it with
`text_button_width`; the Windows GDI layout runs without a device context, so it carries
`kNativeAspectChipWidth`, sized for the longest label in the cycle. `DrawTextButton` draws with
`DT_SINGLELINE` and no `DT_NOCLIP`, so a chip too narrow for its label *clips* rather than
overflowing visibly — adding a longer label than "Stretch" means revisiting that constant.
Android and iOS size to content and need nothing. Pinned on the Lua side by
`overlay_layout_test.lua`, which renders the shortest and longest labels and asserts the chip's
edge actually moves.

`HdrPlayerTheme` sets `android:windowLayoutInDisplayCutoutMode = shortEdges`. Without it the
default mode letterboxes the whole window away from the camera notch **in landscape** — a black
band down one edge, in the one orientation video is watched in, which reads as "the app won't use
my whole screen" and is easy to mistake for an aspect-ratio problem.

It is safe precisely because the Compose overlay insets itself with `safeDrawingPadding()`, whose
`safeDrawing` set already includes the cutout: the picture extends behind the notch, the controls
stay clear of it. API 35+ enforces edge-to-edge and handles this itself; the attribute is what
covers API 26–34, which is most phones in use.

## Buffer presets

Buffering depth is a per-source choice (`SourceConfig.settings['bufferPreset']`:
`low`/`normal`/`high`/`max`, absent meaning normal), edited in **Source settings → Playback
buffer**. It exists because the right depth is a property of the *link*, not of the app: a clean
wired connection wants short buffers and instant zapping, a flaky or throttled one wants depth, and
one default cannot serve both.

A small set of presets rather than raw millisecond fields, deliberately. Four interacting durations
is a knob people copy out of forum posts, and an invalid combination — a resume threshold above the
stall watchdog's patience — is a reconnect loop we would then have to explain. The preset is also
the only unit both engines can agree on: ExoPlayer takes four `LoadControl` durations, mpv takes
cache seconds and a byte cap, and neither maps onto the other's numbers.

`max` ("Extra large") is the deepest cushion and the **only** preset that also bounds the buffer in
bytes on ExoPlayer (`Durations.targetBufferBytes`, 64 MiB): with `prioritizeTimeOverSizeThresholds`
left on, a two-minute ceiling is bounded only by duration × bitrate — ~300 MB on a 20 Mbps channel,
on a 2 GiB TV box. Its byte cap makes the loader stop at whichever limit binds first, exactly as
the mpv side is bounded by media_kit's `demuxer-max-bytes`. Every earlier preset is byte-for-byte
unchanged (`C.LENGTH_UNSET`), pinned by `ExoBufferPolicyTest` for any future preset too.

### Only the sustained cushion moves

This is the design, not an oversight. What absorbs network variance once playing is
`minBufferMs`/`maxBufferMs`; the start gates (`bufferForPlaybackMs`,
`bufferForPlaybackAfterRebufferMs`) decide how long a zap stares at black. Raising the gates to
"buffer more" would cost the thing users notice while barely helping the thing they are trying to
fix.

It also cannot go far. A stream stuck below the resume threshold sits in `STATE_BUFFERING`, and
`ReconnectPolicy.STALL_RECONNECT_MS` (8 s) of that reloads the source — the 4x margin that keeps
an ordinary underrun from becoming a reconnect loop caps the resume threshold at 2 s, which
`normal` and `high` already sit on. So `high` buys its stall resistance entirely from the
cushion.

On the mpv side the constraint does not apply — `cache-secs` is prefetch depth, not a start gate,
since mpv begins playing as soon as it can decode — which is why the mpv `high` can afford to be
proportionally much deeper than the ExoPlayer one.

**The preset sets `cache-secs` and nothing else**, which is a correction worth recording because
the obvious companion knob is a trap. `demuxer-max-bytes` looked like the natural way to bound
that prefetch, but media_kit already owns it: `PlayerConfiguration.bufferSize` maps straight onto
it, and this app sets it *per surface* — 64 MB for the fullscreen player, media_kit's own default
for the preview. Driving it from the preset would replace two deliberate, different choices with
one, would be a no-op on the surface whose default already matched, and on the VOD path would
retune a cache sized for seek smoothness using a control whose UI talks about stability. The byte
cap still bounds a deep `cache-secs` — prefetch stops at whichever limit comes first, degrading
gracefully rather than growing without bound on a 2 GiB TV box.

### `normal` means *exactly* as before

On both engines. `ExoBufferPolicy.forPreset(NORMAL)` returns the four previously hardcoded
numbers (pinned by name in `ExoBufferPolicyTest`), and `mpvBufferOptions(normal)` is an **empty
map** so mpv keeps its own defaults rather than being handed a tuning that merely resembles them.
An install that never touches the setting is unaffected, and returning the tile to Normal removes
the key rather than storing it.

### Where it applies

- **ExoPlayer** — a name on the native `open` payload → `EXTRA_BUFFER_PRESET` → the engine
  constructor. `LoadControl` is a build-time argument to `ExoPlayer.Builder`, so a preset change
  reaches playback on the next *engine*, not the current one. `SharedEngine` therefore treats a
  changed preset the way it treats changed headers — by building a fresh engine — or the preview
  would silently keep the previous source's buffering.
- **mpv** — merged over `liveMpvOptionsForUrl(...)` on the embedded/Windows path
  (`_configureNativePlayer`), the preview (`LivePreviewController`), the Linux native session, and
  Android's libmpv fallback (`MpvEngine` → `MpvController`, as a `cache-secs` option plus the
  per-file `stream-lavf-o`). All of them,
  so the mpv surfaces on one machine buffer identically; which one runs is decided by whether the
  stream is HDR on Wayland, or by whether ExoPlayer could decode it, and neither is something a
  buffering choice should follow.
  **The preview re-applies its options on every `start`, not just at player creation.**
  `_createPlayer` runs once behind `_player ??=` and an ordinary `stop()` keeps that player alive,
  so applying them only at creation meant the preview kept whichever preset it was first built
  with: changing the setting and returning did nothing until an app restart, and previewing a
  cross-source favorite ran on the previous source's buffering. These are plain mpv properties,
  settable at runtime, so unlike ExoPlayer's `LoadControl` this needs no engine rebuild.
  **And it applies them *before* `player.open`, awaited** (`_mpvOptionsApplied`, awaited in
  `_start`). Left fire-and-forget (the old `unawaited(...)`) the sweep raced the open, so the
  demuxer read `demuxer-lavf-analyzeduration`/`probesize` at their defaults and the preview sat
  black with `state.width == null` for 8–12 s before any video params arrived — the first preview
  *and* every retarget. The fullscreen's `_configureNativePlayer` already awaited its options
  before its own `open`, which is why only the preview showed it; with the await the same stream
  opened in ~3–4 s.
  **The embedded `VideoController` is forced before that first `open` too.** Its constructor sets
  mpv's `vo`/`hwdec`, while the panel only builds `PreviewVideo` once `stream` is set - after the
  open. A cold first preview therefore opened on a player with no video output and stayed blank
  until a channel switch created the controller; `_start` now touches
  `_ensureEmbeddedController()` first, the same ordering `PlayerScreen` uses.
  **The preview is paused, not stopped, around a pushed non-playing screen** (Sources, Diagnostics,
  Help) and resumed on return (`channel_list_screen._withPreviewPaused`), so a settings detour keeps
  the channel the user was previewing. The old `stop()` nulled the stream but kept `channelId`, and
  the panel drew that as a black video box under a "Preview" badge; the panel and the channel row
  now gate on `LivePreviewController.previewLive` (`stream != null || loading || nativeActive`), so
  any stopped-but-selected preview — a kept-selection `stop()`, a rebuilt repository — falls back to
  the channel's logo. If the pushed screen rebuilt the repository (catalog inputs changed), the
  preview was disposed with it and the return leg restarts the same channel, re-resolved against the
  current catalog.
  **A profile switch drops the preview when the new profile hides its category.**
  `ChannelListScreen.didUpdateWidget` gets a new config while the preview keeps the stream it was
  started on — nothing in the catalogue path re-evaluates it — so a channel whose category was just
  disabled stayed in the pane (and, on Android, went on playing sound: a deliberate preview carries
  audio). `_dropPreviewIfFiltered()` stops it (keeping the selection dropped), naming the *owning*
  source's hidden list so a cross-source favourite is judged by its own config.
- **A cross-source favorite uses its *owning* source's preset**
  (`_bufferPresetForChannel`), the same rule its repository, EPG and reconnect already follow —
  reading the active source's would apply one provider's setting to another provider's stream.
- **iOS** — the same name on the same payload, parsed into `PlayerBufferPreset`
  (`IptvsPlayerCore`) and applied as `AVPlayerItem.preferredForwardBufferDuration`. Held as a
  property on `AvPlayerEngine` rather than passed to `load`, because the live reconnect watchdog
  and "Go to live" both reload through `load`: a preset that survived only the first open would
  revert to automatic buffering on the first reconnect, on exactly the flaky link it was raised
  for. `.normal` leaves the property **unset** — AVFoundation's documented default (0) means "the
  player picks an appropriate level", and that adaptive behaviour is what every build so far has
  shipped, so writing a concrete duration in its place would change the default install while
  claiming to preserve it. The parse and the preset→duration mapping are covered by the Core
  package's `swift test` suite; the `AvPlayerEngine`/controller edits that consume them are not
  compiled outside a macOS build.

`ExoBufferPolicyTest` asserts every invariant for **every** preset. That is the point of the file
now: the dangerous edit is no longer "someone changed a constant", it is "someone added a preset
that looks reasonable in isolation and quietly violates the stall margin".

## The handoff's return leg

Going *back* — fullscreen to preview — is the same output-surface transition as the claim, and it
used to be the unguarded one. The forward leg's `FrameLivenessWatch` lives in `HdrPlayerActivity`
and is driven by that Activity's ticker; by the time the return leg runs the Activity is
finishing, so there was no watchdog and, more importantly, no recovery. A `setOutputSurface` that
failed to produce frames left the preview black **permanently**, and the exported log said
nothing at all — just silence where a `first frame sinceReattachMs=` should have been, which is
what made a report of it look like a healthy session.

`ExoPlayerEngine.attachPreviewSurface` now arms `previewFrameWatch`. No frame within
`PREVIEW_NO_FRAME_REBUILD_MS` (3 s) triggers exactly one `rebuildVideoDecoder` — the same cheap
local recovery the forward leg's `tryHandoffDecoderRebuild` uses, and for the same reason: the
evidence says the decoder is what breaks, not the connection. `PREVIEW_REBUILD_VERIFY_MS` later a
log-only pass records whether that worked, so a preview that stays black leaves evidence instead
of silence. The watch is cancelled by a real first frame, by `claimViewSurface` (fullscreen owns
the output again, and the forward leg makes its own armed decision), and by `release`.

Both budgets are generous on purpose, the same asymmetry the forward leg records: a false rebuild
costs another codec release, another IDR wait and a catch-up against a running audio clock, while
a late one costs only latency.

**The return leg also restores the preview's own volume.** The engine is shared with fullscreen, and
the Activity applies the user's audible level to it when it takes over, so nothing put the preview's
level back: a preview came back **loud** after every unmuted fullscreen visit — including the first
one, where the user had never asked for sound. `SharedEngine` now remembers `previewVolume` (written
by `openPreview`'s `muted` argument and by `setPreviewVolume`) and re-applies it in
`fullscreenDetached`; `LivePreviewController.play()` does the same on the embedded engine and on the
native channel, so a paused-then-resumed preview cannot inherit fullscreen's level either way.

**A start, a re-attach and a return to the foreground re-assert that level, not only a detach.**
A field report had the preview audible on a TV on *every* start (first OK, returned-from-fullscreen,
app launch), and it stopped after a restart — the shape of a **stuck** level rather than a missing
one: an adoption that never came back through `fullscreenDetached` (a finished Activity the system
destroyed, an engine left at the Activity's level) leaves a reused engine at unity, and the next
`openPreview` used to set `previewVolume` only *after* `load`, so the new stream could play its first
buffer at that level (and a re-attached pane applied no level at all). Now `openPreview` decides and
applies `previewVolume` **before** the load (and again after it), `registerPreviewView` re-applies it
when the pane's surface (re)appears, and `MainActivity.onResume` calls `SharedEngine.reassertPreviewVolume`:
with the picker back in front that restores the pane's silence, and if the engine is still marked
adopted while no player Activity exists it is handed back through `fullscreenDetached` instead. The
log carries `preview mute start muted=…`, `preview native open muted=…`, `audio open/detach/set/
reassert volume=…` and `preview return mute=… decision=…`, so an export can tell a mute that never
arrived from one that was reverted.

**A zap covers the old frame.** A `SurfaceView` keeps its last decoded image until the next frame is
rendered, and `player.stop()` does not clear it — so a channel change showed the channel being left
for as long as the new one took to start, which from the sofa reads as "the key did nothing".
`ExoPlayerEngine` puts an opaque black view over the video in `load()` and lifts it from the
player's own `onRenderedFirstFrame` — never on a timer, so the picture appears exactly when there is
a picture.

**The case it was found on.** A live channel played fullscreen for ~36 minutes. Partway through,
a clean `kind=ended` reconnect re-resolved to the same URL and the stream came back as a
*different codec* — HEVC 25fps in, H.264 50fps out — so a new decoder (`c2.amlogic.avc.decoder`)
was built **while in fullscreen**, against the Activity's SurfaceView. The codec handed back to
the preview was therefore never one the preview had created and lent out. Nothing about that is
specific to a channel or a provider, and live IPTV reconnects routinely, so the same state is
reachable after any long fullscreen session that reconnects.

## Windows

**The Windows video renderer is a vendored, patched copy of `media_kit_video` 2.0.1
(`packages/media_kit_video`, wired as a `path:` dependency).** Its texture callbacks are
`std::function`s **the Flutter engine calls directly** on the raster thread, and upstream reached
into a map with `at()` there. `VideoOutput::Resize` unregisters the old texture, its release callback
erases the map entry, and `texture_id_` was cleared *outside* `textures_mutex_` — so a frame callback
taking the lock inside that window saw a live id whose entry was already gone,
`pixel_buffer_textures_.at()` threw `std::out_of_range`, and the exception crossed into engine-owned
C++. The process died with `0xC0000409` mid-zap, with **nothing in the Dart diagnostics log**,
because no Dart code ran. Six identical WER minidumps on the owner's machine, every one the same
stack (`media_kit_video_plugin` → `std::_Xout_of_range` → `CxxThrowException` →
`RtlpExecuteHandlerForException` → `int 29h`). There is a second instance of the same window
between `RegisterTexture` returning and the new entry being emplaced.

**The engine has a handler; that is the part worth correcting.** An earlier draft of this file
claimed the throw had "no handler for C++ exceptions: `std::terminate` → `abort()`", and inferred
`flutter_windows!terminate` from the symbolised stack. Both wrong. The registers settle it: `ecx = 7`,
`.exr -1` → `Subcode: 0x7 FAST_FAIL_FATAL_APP_EXIT`. The engine catches the exception
(`RtlpExecuteHandlerForException`) and then kills the process itself rather than unwinding into the
plugin — same visible outcome, different mechanism, and `0xC0000409` here is **not** a stack buffer
overflow despite the exception's name. Every engine-side function name in that trace is a `dbghelp`
guess (no Release PDB for the plugin or for `flutter_windows.dll`, so frames were attributed to the
nearest export); only the CRT frames and the module+offset pairs are real.

The patch (`find()` in both callbacks returning the `nullptr` they already used for "no texture";
`texture_id_` cleared under the mutex; the same non-throwing lookup in `Render`/`CheckAndResize`,
whose upstream throw was *silently swallowed* by the discarded `Post` future and so dropped frames
without a trace; the `ThreadPool::Post` calls in `NotifyRender`/`~VideoOutput` guarded, since `Post`
throws once the pool is stopped, `NotifyRender` is mpv callback C code and a throwing destructor *is*
`terminate`; `~VideoOutput` waiting on its teardown promise only when a texture existed, because
upstream blocked forever otherwise; the `const` `width()`/`height()` accessors; and a catch around
`task()` in the pool's worker loop).

**Added after the crash was already fixed by `find()`, and for a reason the dump forced.** The
`.at()` → `find()` conversion removed every *known* throwing lookup, yet a `std::_Xout_of_range`
still arrived from the plugin on the raster thread. There is **no `.at(` anywhere in the package**,
so the throw came from one inlined out of a header rather than a `.cc`, and with no Release PDB
there is no way to name the line. Rather than keep hunting a frame that cannot be attributed, both
texture callbacks and `HandleMethodCall` are now wrapped in `try`/`catch(...)`, so **no boundary the
engine calls into can throw past it**: the failure degrades from a killed process to a dropped
frame. `HandleMethodCall` is the more exposed of the two, since its arguments arrive over the method
channel and `std::get`/`std::stoll` throw on data we did not write (`std::out_of_range` from
`std::stoll` is literally the thrower the dump names). Its catch deliberately does not touch
`result` — several branches move it into a continuation, so replying an error could use a
moved-from `unique_ptr`; a call that never gets a result leaves one Dart future hanging, which the
existing timeouts already handle.

Full rationale, the exact diff, and the re-apply procedure for a
version bump are in `packages/media_kit_video/VENDORED.md`; every edit is marked `// iptvs patch:`
in place. Do **not** point this dependency back at pub.dev without re-applying that patch — nothing in
Dart will fail, the player will just die on zap again.

**Surface policy mirrors Linux: embedded for SDR, the native HWND only for HDR.** HDR playback
renders into a native HWND surface (`createSurface`) so mpv presents directly through D3D11 (real
HDR) instead of round-tripping through Flutter's SDR texture (`vo=gpu-next`,
`gpu-context=d3d11`, `hwdec=auto-safe` — `auto-safe` negotiates d3d11va zero-copy and falls back
to software cleanly; a *forced* `d3d11va` could half-init and desync). But a **same-channel SDR
preview→fullscreen handoff stays on the embedded media_kit texture** (`preferWindowsEmbedded`, set
in `_openLivePlayer` when `decision.adoptsEmbeddedPreview` and the preview colorimetry reads SDR):
the adopted preview `Player`/`VideoController` keep rendering with no `vo` swap, so the transition
is seamless both ways (the preview is never disposed, and `hotSwapped` stays false so the channel
list resumes it on return). `_usesWindowsNativeSurface` reflects the *current* surface, not just the
initial choice — an SDR-adopted embedded stream that turns out HDR (PQ/HLG on the `videoParams`
stream) **escalates once** via `_maybeEscalateWindowsNative`: it creates the HWND surface and
hot-swaps `vo` on the *same* player (no fresh resolve, unlike Linux's separate mpv process),
flipping `_windowsNativeActive`/`_didWindowsHotSwap` true so exit discards+restarts the preview like
a normal native open. This covers the cold/fast preview→fullscreen where the ahead-of-time
colorimetry read missed HDR; the cost is a brief mid-playback switch. **Every launch site now passes
`preferWindowsEmbedded` explicitly** — the constructor default stays false, because the *policy*
belongs to the caller: embedded by default on Windows, escalate to the native HWND once on PQ/HLG.
VOD, catch-up and preview-less live opens used to leave it at the default, which meant **movies and
series played in a second window**: mpv's video goes to its own child HWND, the GDI controls to an
owned `WS_POPUP`, and neither is the Flutter route the window the user is looking at. Each of those
three sites now passes `preferWindowsEmbedded: Platform.isWindows`, so an SDR movie/series/catch-up
plays inline in the route and an HDR one still escalates to the real D3D11 surface — the same policy
everywhere, with the seam only where HDR requires it.

**The embedded Windows surface asks for `hwdec=auto-copy`, not `auto-safe`.** `auto-safe` negotiates
d3d11va *zero-copy*, which is exactly the path that lost the bottom band on 1080p HEVC: the decoder
hands libplacebo a surface whose last rows are never written, so the chroma plane's unwritten bytes
show green along the bottom of the texture — reported on the windowed preview and the fullscreen
surface alike, and in every aspect mode including Stretch (so it is inside the texture, not a `BoxFit`
framing issue). `auto-copy` keeps the decoder on the GPU (`active hwdec=d3d11va-copy`,
`video format=nv12`) but copies each frame back to system memory before it reaches the renderer —
the copy the zero-copy path was omitting. Linux's embedded path keeps `auto-safe` (vaapi/drm
zero-copy is the whole point there and the band was never reported). The decision lives in
`lib/player/hwdec_policy.dart` (`embeddedHwdec()`), consulted by every embedded `VideoController`;
bisect a future rendering defect with the `hwdec_override.txt` marker beside the exe rather than a
rebuild per arm. A stale marker left over from a bisection silently wins over the default, so the
`preview mpv overrides: …` line in the log is the first thing to check. (The native HWND surface
that VOD/catch-up open on runs `auto-copy` on Windows too — see the paragraph below.)

**The native Windows path asks for `auto-copy` too.** VOD, catch-up and preview-less live open on the
native HWND surface (they do **not** pass `preferWindowsEmbedded`, matching the 0.1.63 behaviour that
plays correctly), and that surface's `_configureNativePlayer` also negotiates d3d11va **zero-copy**
under `auto-safe` — the same lost-bottom-band green stripe, now seen on a movie instead of the
preview. So `player_screen.dart`'s native `hwdec` is `Platform.isWindows ? 'auto-copy' : 'auto-safe'`.
The embedded surface keeps `embeddedHwdec()` → `auto-copy` on Windows for the live preview and the
SDR adopted-to-fullscreen handoff. Both halves are the same one-copy trade; Linux keeps `auto-safe`
throughout (vaapi/drm zero-copy is the point there and the band was never reported).

**A native surface taking over an already-fullscreen window must take over the fullscreen ownership
in place, never by restoring the window.** The runner cannot read media_kit's saved pre-fullscreen
rect — `EnterNativeFullscreen` keeps it in `media_kit_video`'s own statics (`utils.cc`), so the
first version of the handoff had Dart exit the embedded fullscreen (restore through media_kit) and
re-enter through the runner; the return-to-windowed-and-back was *visible* on the first SDR→HDR
switch (later switches stayed native-fullscreen, so it only ever flashed once). Now the runner
learns the genuine windowed placement **before** media_kit strips `WS_OVERLAPPEDWINDOW`:
`_setEmbeddedWindowFullscreen(true)` calls the new `recordWindowedState` channel method first, and
the takeover in `_createWindowsNativeHdrSurface` only calls `_setNativeFullscreen(true)` — the
window is already borderless, so the runner's actual==target shortcut aligns
`native_window_fullscreen_` and returns without moving the window. The recorded placement (identical
to media_kit's, same instant) serves the eventual exit, whether through the native button or
`prepareExit`.

**While the native surface and its GDI overlay are engaged, framework keys must be routed
explicitly.** Windows focus deliberately stays on the video surface while native playback is active
("Keep keyboard focus on the native video surface…", `ShowNativeControls`) so D-pad/arrow keys keep
reaching the native handler — but the engine's keyboard intake is installed on the *Flutter view*
window, not the top level, so a WM_KEYDOWN that only travels surface→top-level and falls into
`HandleTopLevelWindowProc` is dropped (that length appeared as F/PgUp/PgDn/M dying on the native HDR
surface). **Never route those keys by posting raw WM_KEYDOWN to the view**: feeding the engine's
intake synthetic keystrokes while the surface holds focus trips its fail-fast (a deterministic
`0xC0000409` in `flutter_windows.dll`, two minidumps at the same RVA — it is not a crash our code
can trace, it is the engine refusing the delivery). Instead `FlutterWindow::MessageHandler` maps the
HUD-unclaimed player keys — ESC/Enter/Space/arrows stay native; F→`fullscreen`, M→`miniPlayer`,
PgDn/PgUp→`zap:up`/`zap:down` (Page Down advances, Page Up steps back — see "Live zap"), S→`goLive` — to command strings sent over the same
`kNativeControlCommandMessage`/`nativeControl` channel the native buttons use, so they land in Dart's
`_handleNativeControlCommand` exactly like a pressed button. That channel reaches Dart without
touching the engine's keyboard intake, which is what makes it crash-free. The
GDI OSD's fonts also scale to the display DPI (`UiFont` → `MulDiv(size, dpi, 96)` against the
controls overlay's DPI): the layered overlay is fixed-px while the Flutter overlay sizes text in dp,
so unscaled the OSD visibly shrinks the moment an HDR channel escalates to this surface.

**Never ask `_nativePlaybackLaunched` whether this `_player` owns playback — ask
`_separateEngineOwnsPlayback`.** That flag starts **true** on Windows for every non-preview open
(`_usesWindowsNativeSurface`), because the happy path deliberately builds no `VideoController`. But
the Windows HWND surface *is* this same `_player` presenting through a `vo` swap, so Dart remains
the transport authority (same reason the full `setControlState` payload applies on Windows and not
iOS). `_separateEngineOwnsPlayback` — `_linuxNativeSession != null || ((Android || iOS) &&
_nativePlaybackLaunched)` — is the honest test, and both the clean-EOF live reconnect
(`shouldReconnectOnCompleted`) and the VOD resume seek (`shouldApplyEmbeddedResume`) go through it.
The resume seek is where this last went wrong: gated on `_nativePlaybackLaunched`, it was suppressed
for **every Windows VOD**, so positions were saved correctly (`_persistPlaybackPosition` gates on
Android/iOS only) but never restored and "Continue watching" always restarted from zero. The engines
that really do own playback receive the resume point up front instead — Android/iOS in the `resumeMs`
open payload, Linux native mpv as `--start=` — and must not be seeked here. Pinned by
`test/reconnect_policy_test.dart`.

**Opening the VOD route must not wait forever on side reads.** Before pushing `PlayerScreen`,
`_playMedia` starts the saved-position query and the two auto-advance keychain reads in parallel and
caps them with `awaitPlayOpenSideData` (`lib/player/play_open_timeout.dart`, 1.5 s). The guide/catalog
writers share the one SQLite connection (a guide ingest can hold its transaction for many seconds);
an unbounded `readPlaybackPosition` left the list's 2 px resolving bar spinning and the player window
never appearing. On timeout the route opens with defaults, and a late resume lookup continues as
`PlaybackContext.pendingResume` — applied on the shared `_player` (embedded and Windows native HWND)
once it lands; separate native engines already launched at `resumeMs = 0`. The stream-proxy lookup
in `_configureNativePlayer` has the same 3 s guard so a stalled keychain read opens direct instead
of holding `_open`.

**The known duration rides along with the resume point.** A resumed title applies its saved position
immediately, so the native scrubber had a position and no total — `2:00 / 0:00` until the incoming
stream reported a length of its own, and a provider stream that never reports one left the whole
session without it (reported as "the known duration isn't taken into account, the progress is drawn as
2 minutes out of 0"). The store already knows the length: `PlaybackContext.resumeDuration` carries the
saved position's `duration` from `channel_list_screen`, and a manual step or auto-advance carries the
incoming sibling's row the same way. Android receives it as `EXTRA_DURATION_MS` on the open Intent and
as `durationMs` in the `zapTo` step payload, keeps it in `PlayerUiState.knownDurationMs`, and the
chrome draws `PlayerUiState.playbackDurationMs` — the engine's own duration when it has one, the
store's otherwise — in the scrubber, its labels and the times pill. `playerPosition` reports the same
value, so a stream that never reports a duration still saves a consistent position/duration pair
instead of skipping the write entirely.

Control state is mirrored
to native via `setControlState` (Dart→C++) / `nativeControl` (C++→Dart commands); the GDI overlay
(`windows/runner/flutter_window.cpp`) draws the **same control set, badges, live EPG strip,
go-to-live, favorite star, and "Reconnecting…" indicator** as the Android Compose overlay, and
its bars **fade into the video** rather than sitting as flat fills — a per-scanline alpha ramp
written straight into the layered window's DIB, mirroring the shared Flutter overlay's
gradients (top `0xB3`→`0x00`, bottom `0x00`→`0x99`→`0xCC`). The ramp floors alpha at 1 rather
than reaching a true 0, because `NormalizeNativeControlBitmapAlpha` treats `alpha == 0` as
"GDI didn't draw here" and forces it **opaque** — a ramp to zero comes back as a solid black
bar. Windows
draws that indicator *inside* the auto-hiding overlay rather than outside the visibility gate the
way Android and iOS do, so `ControlsPinnedByOverlay()` counts `reconnecting` alongside an open
menu/info panel — otherwise the hide timer took the badge away mid-stall and the platform's
primary live path showed a frozen picture with no explanation. (The Linux Lua OSD both draws it
ungated *and* pins; pinning alone is the smaller change and covers the auto-hide case, which is
the one that actually bites.) **The favorite star is an ordinary member of the control row**, sitting immediately right of
"Go to live" (`BottomLayout::favorite`, placed between `speed` and `go_live` in the right-to-left
cluster). Dart owns the store, so the click sends a `favorite` command and Dart pushes the new
`canFavorite`/`isFavorite` back via `setControlState`; it is in the keyboard-focus ring at the
matching position, and `IsTopBarFocusItem` now covers only `kBack`.

That slot is the one Kotlin's `RightCluster` and the iOS `clusterStack` have always used. This
overlay drew it in the **top bar** among the badges instead, at a size (38x38) that matched neither
its own control row nor the shared Flutter overlay's compact 34x32 — so the star was in a different
place and a different size depending on which surface you were looking at, and Windows swaps between
its native and embedded surfaces on the same machine purely on whether the stream is HDR. The
Flutter overlay and the Linux Lua OSD moved with it; **Android and iOS were already right and are
untouched**. The accent tints **the glyph, not the button**: the filled background means keyboard
focus, which is what `active` is for. The hit rect reads `l.favorite` rather than repeating the
geometry, so drawing and hit-testing cannot drift apart again.
The controls
overlay is a layered window clipped to a region covering only the top+bottom bars (+ open
menu/info), so anything drawn must fall inside it — `UpdateNativeControlState` rebuilds the region
when the bar height changes (e.g. the taller live-EPG bar). **A press outside an open list menu
closes it without doing anything else** — the region means "outside" is two different windows, so
the overlay's `WM_LBUTTONDOWN` (a press on its own bars) and the video surface's
`NativeVideoSurfaceWndProc` (a press on the rest of the window, which the region does not cover)
both clear `open_menu`, both swallow the press (no click-through to the control or video under the
cursor), and both reach `kNativeControlsLayoutMessage` so the menu rect leaves the region and the
menu is erased. That is the contract behind "click outside the speed window closes it without
changing the selection" — the video surface is the half of it that used to be missing. The **SDR embedded path** instead uses
the shared Flutter overlay (`EmbeddedPlayerControls` in `player_overlay.dart`, also Linux's and —
in `touch` mode — iOS's mpv path, see "iOS"), kept
at visual parity with the GDI overlay (chip buttons, badges in the same order, favorite star, and
the same three-row live EPG strip — see "The live EPG strip" under "Android"). It reads/drives the
media_kit `Player` through a narrow `EmbeddedControls` seam (`PlayerBackedEmbeddedControls` in
production) purely so the overlay is widget-testable without a libmpv engine —
`test/player_overlay_test.dart` pins the gesture layering/latency, the live-vs-VOD control set,
and the responsive collapse/no-overflow with a stub. **It also insets its bars** (`_barInsets`,
`MediaQuery.paddingOf`) — the same full-bleed-scrim / inset-content split as the Compose overlay.
This matters on Android, not just desktop: the embedded path is the fallback when
`HdrPlayerActivity` can't launch, and it renders in the ordinary Flutter window, which is **not**
immersive (nothing calls `SystemChrome.setEnabledSystemUIMode`), so under edge-to-edge the system
bars really do sit over the video. Insets are zero in widget tests by default, which is why the
regression is pinned explicitly rather than left to be noticed visually.

**Any input reveals the chrome, and a pinned overlay never auto-hides.** These are the two rules
six of the seven control surfaces already followed by accident; they are now contracts on the
shared overlay. `_handlePlaybackInput()` routes *every* `CallbackShortcuts` binding and the
pointer `Listener` to `PlayerVideoSurfaceState.revealChrome()` (which forwards to the controls
state exactly the way `handleBackPeel` does). It used to handle only the Windows *native* surface,
so on Linux, the Windows SDR handoff and iOS's mpv path the whole shortcut set was a no-op for
visibility: chrome auto-hid after 4 s, Space paused, `_scheduleHide` refuses to re-arm while
paused, and nothing but a mouse hover or tap could bring it back — a keyboard-only user was
stranded on a frozen frame. Escape's ordering is deliberately untouched, so it still *peels*
rather than merely revealing. Correspondingly `_scheduleHide()` early-returns on `_menuOpen` as
well as `_showInfo`: `_playingSub` calls it on every `playing` transition, including the
buffering→playing edge a live stream produces routinely, so an open track/subtitle/speed menu
otherwise had the bars pulled out from under it 4 s later (Android pins via `state.pinned`, iOS
via `AutoHidePolicy.shouldSchedule(pinned:)`, Lua via `not open_menu`).

**Key scope is decided by the surface, never the platform.** `F` toggles fullscreen through the
embedded surface unless `_usesWindowsNativeSurface`; it used to branch on `Platform.isLinux`,
which sent the Windows SDR-embedded path — the *common* Windows live path, reached via the
same-channel preview→fullscreen handoff — into `_toggleNativeFullscreen()`, where it early-returned
and did nothing while the on-screen button advertised "Fullscreen (F)". `M` is the mini-player on
the Windows native surface (the native side owns the window geometry, so it can only act there)
and **mute** everywhere else, matching the Lua OSD and the usual media-player convention; the two
surfaces are mutually exclusive, so there is no real collision. `i` (info), `s` (favorite) and
Up/Down (volume) exist for Linux parity — the Lua OSD bound them and the embedded path did not, so
the same physical key did different things depending on whether the stream happened to be
HDR-on-Wayland. All four are gated behind `_usesSharedEmbeddedOverlay`, which matters for what it
**excludes**: Android's embedded path is media_kit's stock Material controls, whose buttons are
focus targets a TV D-pad walks with Up/Down, and binding those arrows would swallow the traversal
and strand the user on the fallback surface.

**Controls that can't act are not shown.** The subtitle button appears only when a track other
than the synthetic Auto/Off exists (Android, iOS and Windows all gate this; most live IPTV
channels carry no subtitle track, so it was a permanently useless button on the busiest surface),
and a live channel with no `epgNow` renders just the LIVE badge rather than a
`LinearProgressIndicator` frozen at 0 that reads as "stuck loading". The aspect control renders
its **current mode label** as a text chip rather than a bare icon — all four native overlays do,
and `docs/player.md` already called Dart the single source of truth for that label sequence, so
the surface owning the truth was the only one not showing it.

**Back/Escape peel + tap-outside parity:** the shared overlay walks the same
menu→info→hide→exit ladder as the natives — `EmbeddedPlayerControlsState.handleBackPeel()` closes
an open info panel, else hides visible chrome, and returns false only once there is nothing left,
and `PlayerScreen`'s Escape binding calls it (via `PlayerVideoSurfaceState.handleBackPeel`) before
falling through to exit. The hide rung was missing until a Windows beta report: Escape with the
chrome up left the player outright, two rungs in one press. That binding is also the **one** key
binding on this route that deliberately does not reveal the chrome first (no
`_handlePlaybackInput()`), or the hide rung would undo the reveal and the exit rung would be
unreachable — the Dart twin of the Windows runner's `SuppressesControlsReveal()`. The menu rung
is the Navigator's here: the track/subtitle/speed menus are modal routes that answer Escape
themselves, so the press never reaches this binding. Tapping the exposed
video area also dismisses an open info panel (the panel itself absorbs taps so it isn't re-closed
by its own hit). Under `touch` (iOS) that same tap carries one rung further — it *hides* visible
chrome once there is nothing left to peel, and the bars absorb near-misses; see "iOS". The on-screen back-*arrow* button still exits directly (documented parity with the
native overlays); the modal `PopupMenuButton` menus dismiss themselves and aren't a peel rung.
Two layout/latency
invariants there: (1) **tap-to-show / double-tap-fullscreen sits on a background `Positioned.fill`
layer *behind* the bars, never as an ancestor of them** — a `DoubleTapGestureRecognizer` holds the
gesture arena for `kDoubleTapTimeout` on every tap it can see, so wrapping the whole overlay in it
delayed every control press by that timeout (the "heavy" feel); as a sibling below the bars it only
sees the exposed video area. (2) The **top-bar badges are width-capped and wrap** (a `Wrap` inside a
`ConstrainedBox(maxWidth: constraints.maxWidth * 0.55)` under a `LayoutBuilder`), so a full EPG plus
the resolution/HDR/FPS/source/clock badge set can't overflow the row on a narrow/windowed surface.
The **live-progress title is likewise width-capped and non-flex** (0.4 of the bar) so the `Expanded`
progress bar keeps the rest of the width instead of splitting the row ~50/50, and the **bottom
control row drops its two widest optional pieces below ~720px** (`compact`, `kCompactControlsWidth`
in `player_overlay.dart`): the volume slider collapses to the mute button, and "Go to live"
collapses to its icon. That 720px stays a **feature-collapse** threshold — it decides which optional
pieces a row can still carry, on every platform including iOS, and it is still measured against the
bar's *inner* constraints rather than the surface. What it no longer decides is *layout*: the touch
path's own two-row reflow
(see "iOS" above for the mpv/`EmbeddedPlayerControls` touch path) now answers to a separate,
narrower constant (`kTouchReflowWidth`, 560) — the two used to be the same number, which is exactly
the bug the iOS fix above corrects, so don't assume one constant governs both layouts when reading
either overlay's code.

**The sliders are drags, not clicks, and the button row is one size.** The overlay used to act on
`WM_LBUTTONDOWN` alone, so both the volume track and the scrubber answered a *click* and ignored a
grab outright: press-and-move did nothing, and with nothing capturing the mouse the gesture also
swallowed the button-up that should have ended it, which is what made it read as a lock-up.
`NativeSliderDrag` + `SetCapture` on press / `WM_MOUSEMOVE` while `MK_LBUTTON` / `WM_LBUTTONUP`
fixes both, with the ratio recomputed from the **track rect** rather than hit-tested from the point
so the drag survives the pointer wandering off a 6px groove (`RatioFromX` clamps, so overshooting
either end pins). The two commit differently on purpose: **volume applies continuously**, because
it is cheap and hearing it is the point, while **a seek paints a preview (`g_native_seek_preview`)
and commits once on release** — dragging across a full-width scrubber would otherwise ask the
player for a seek per pixel, and a plain click still seeks because it is a press and a release with
nothing between them. `EndNativeSliderDrag` clears its state *before* `ReleaseCapture`, since that
call re-enters this window through `WM_CAPTURECHANGED`, whose job is to abandon a drag it finds
still live.

Button geometry is `kNativeButtonWidth`/`kNativeButtonHeight`/`kNativeButtonRadius` (44 x 40, r12),
matching the shared Flutter overlay's *pointer* metrics (`EmbeddedOverlayMetrics`) and sitting
beside Android's 44dp `PlayerDimens.ButtonSize`. This surface had grown four sizes — play 42x42,
the seek buttons 44x36, the icon buttons 36x36, the aspect button 52x36 — so its control row
stepped up and down across its own length while the other two overlays stayed uniform. Text
buttons still choose their own width (the aspect button holds a word); nothing chooses its own
height.

**The two floating surfaces (stream-info panel, list menu) have their corners cut in the buffer,
and no border.** Nothing in GDI can express "transparent here": `RoundRect` leaves the pixels
outside its curve untouched, and `NormalizeNativeControlBitmapAlpha` then reads an untouched
pixel's zero alpha as "GDI drew this" and forces it **fully opaque** — so a rounded panel floating
over the video came back as a hard black square with its rounded fill invisible inside it.
`ApplyRoundRectAlphaMask` runs straight after the normalizer and scales those pixels down to the
shape's coverage, which also makes the curve smooth (GDI's `RoundRect` is not antialiased). Only
shapes *outside* the control bars need it — a button's corner falls on the bars' gradient backdrop,
which already carries a non-zero alpha and is left alone. The radii are named
(`kNativeInfoPanelRadius` / `kNativeMenuRadius`) because they are applied twice, by the fill and by
the mask, and the two have to agree. The info panel also lost its accent outline: Android's
`InfoPanel` and the shared Flutter `_infoPanel` are both a rounded fill with no border, and this
was the only one of the three drawing a stroke.

**Rounded shapes inside the bars are rasterized, not drawn by GDI.** `RoundRect` has no
antialiasing, so every corner in the control bars was a visible staircase — obvious on a button over
a bright frame, worst on the volume thumb, which is a circle drawn as a round rect. There is no GDI
quality flag for it, so `FillRoundRectAA` composites the shape into the DIB itself with per-pixel
coverage (`RoundRectCoverage`, shared with the corner mask), source-over in premultiplied space.

**It is only valid over pixels whose alpha is already correct**, and that is the rule to keep: the
bars' gradient backdrop is written directly by `FillVerticalScrim`, and anything already composited
by `FillRoundRectAA` carries real alpha, so buttons, badges, both sliders and the live-EPG progress
bar all qualify. A surface **GDI** drew does not — GDI leaves the alpha byte at 0 until
`NormalizeNativeControlBitmapAlpha` runs at the very end of the paint, so blending against one reads
the destination as transparent and the antialiased edge comes out see-through. That is why the
floating panels and the menu's own option rows stay on plain `FillRoundRect` plus
`ApplyRoundRectAlphaMask`. A zero-alpha *result* is likewise never written, because that is the
value the normalizer reads as "GDI drew here" and forces opaque — it would plant a black dot.

The DIB reaches those helpers through `g_overlay_paint_target`, scoped to one paint by
`ScopedOverlayPaintTarget` (so an early return cannot leave a dangling pointer for the next frame);
with no target set `FillRoundRectAA` falls back to GDI, so nothing depends on it being established.
Each call flushes GDI's batch first, since the CPU is about to touch bits a queued `DrawText` may
still be waiting to write.

**`FillRoundRect`'s `radius` is a corner radius on both paths now.** GDI's `RoundRect` does not take
one — its last two arguments are the *ellipse* width and height, i.e. twice the radius — and every
call here passed the radius straight through, so a shape asking for 12 was drawn with a 6px corner.
That was half what the same constant means in the Flutter and Compose overlays, and half what the
rasterizer and the corner mask produce from it. Corners are visibly rounder than before, and now
match the other two surfaces.

`UiFont` asks for **`ANTIALIASED_QUALITY`, never `CLEARTYPE_QUALITY`.** This overlay is a
per-pixel-alpha layered window, and GDI's ClearType is a subpixel filter that writes RGB without
touching the alpha channel it is being blended through, leaving coloured fringing along every glyph
edge. It is worst on the thinnest strokes, which is why button labels read as rough while the
heavier badges looked fine, and it stands out most on an HDR display, where the compositor lifts
SDR content into a higher-luminance space and lifts the fringes with it. Button labels are `FW_BOLD`
for the same reason the badges are.

`PaintNativeControlBar` **caches its ARGB back-buffer** (`OverlayBackBuffer`: DIB + memory DC,
file-scope alongside the other single-overlay globals), recreating it only on a client-size change
rather than allocating + `ZeroMemory`ing a full-window bitmap every `WM_PAINT` — at 4K that was a
~33 MB alloc + memset + full-surface composite per paint, several times a second while the overlay
is up (and pinned through a reconnect). Each paint clears and re-composites only the *union of the
control rects* it drew (the two bars plus any open menu/info), plus whatever the previous paint
touched (so a closed menu / shrunk bar is erased, not left stale in the reused buffer); those rects
are merged into disjoint bands and pushed with `UpdateLayeredWindowIndirect`'s `prcDirty`, so the
transparent middle is never cleared or uploaded. The cached DIB is a debug-counted resource
(`windowsOverlayDibs`), freed in `DestroyNativeControls`.

**Dynamic range** here comes from mpv's `video-params` (`gamma`/`primaries`/`colormatrix`, in
`_dynamicRangeLabel`) — mpv/libavcodec already parse the in-band VUI/SEI, so this matches the
decoder-authoritative Android path for SDR/HDR10/HLG/DV without the `Format.colorInfo` gap.
**HDR10+** is best-effort (mpv exposes no clean flag): `_probeHdr10Plus` reads the ST2094-40
per-scene sub-properties (`video-params/scene-max-r|g|b`, `scene-avg`) — non-zero only with real
dynamic metadata, and *not* synthesised by `hdr-compute-peak` (so no false-positive on plain
HDR10) — and upgrades PQ→"HDR10+ · PQ"; any missing property/error stays at "HDR10". Older mpv
builds without those sub-properties simply under-report (HDR10).

If the native HWND surface **fails to create** (`createSurface` returning null), `_open` stops
and surfaces the standard terminal error/Retry overlay ("Couldn't create the video surface.") —
Retry re-runs `_open` including a fresh surface-creation attempt. It must **not** fall through to
opening the stream: on Windows `_controller` is always null and
`embeddedVideoOptionsForPlatform()` is empty, so proceeding would mean audio-only playback behind
a silent black overlay (the pre-PR-9 behavior). An adopted player on this path lands on the same
overlay (its audio keeps running, as it did before, but the failure is now visible and
recoverable — a successful Retry reaches the normal hot-swap).

**mpv's VO window is sized by the runner, not by mpv's own parent hook**
(`ResyncNativeVideoRenderer`, called from `ResizeNativeVideoSurface` and re-checked a few times
after a fullscreen/mini transition via `ScheduleNativeVideoRendererResync`). In `--wid` embedding
mpv creates its own child HWND inside the surface and tracks the parent through a hook of its own
(`resize_child_win` in mpv's `w32_common.c`), which reaches its D3D11 `IDXGISwapChain::ResizeBuffers`
**only** when that hook produces a real `WM_SIZE` on the child: the VO re-checks the swapchain on
`VO_EVENT_RESIZE` and nothing else, and `resize_child_win`'s own `EqualRect` early-out means a size
mpv never learned about is never revisited. That edge goes missing in practice. Captured live on a
fullscreen transition: the surface (and the Flutter view, and the top-level) were all `1920x1080`
while mpv's child sat at the pre-fullscreen `1264x681`, drawing the old size into the **top-left with
black filling the rest** — and permanently, because mpv only re-checks on a size *change*. Re-asserting
the size is exactly the stimulus mpv applies to itself, at the one moment it may not fire; when the
hook did fire it is a no-op, since matching sizes generate no `WM_SIZE` at all. The `SetWindowPos`
uses `SWP_ASYNCWINDOWPOS` (mpv's flags) because that window belongs to mpv's VO thread — a
synchronous call would block the UI thread on it.

**The sibling failure — same symptom, sizes already agree — is covered by the same pass.** mpv's
`resize()` also gives up when a frame is in flight (`"Attempt at resizing while a frame was in
progress!"`) and never retries, leaving a stale swapchain behind a correctly-sized window: identical
on screen, invisible to a size comparison. So the post-transition passes run with `force_event`,
which steps the child through a 1px-shorter height when the sizes match, manufacturing the
`VO_EVENT_RESIZE` that re-runs `ResizeBuffers`. All `kNativeVideoResyncPasses` passes force, giving
several retries ~250 ms apart rather than one shot at a resize that may fail again for the same
reason. It is deliberately scoped to the discrete transitions: `ResizeNativeVideoSurface`'s own call
passes `force_event=false`, so live window dragging never pays for it.

Two traps if this is ever revisited. **A repaint-level "VO refresh" cannot fix either case**:
swapchain size is re-evaluated on `VO_EVENT_RESIZE` only, so forcing frames to re-render just
repaints the same wrong-sized buffer; only a real size change (or a full `vo` re-init, which
black-flashes and rebuilds the D3D11 device) reaches `ResizeBuffers`. And **`osd-dimensions` is not
a valid health check** — it reports `vo->dwidth/dheight`, which is already correct in the sibling
case, so a mismatch-gated fix would silently miss it. That is why the forcing pass is unconditional
rather than gated on an observed mismatch: the failure it covers cannot be observed from Dart.

A **mini-player / picture-in-picture** mode (`setMiniPlayer`, toggled by the `M` key or the
`Picture` button in the ordinary HUD) restyles the top-level window into a compact frameless
always-on-top window docked bottom-right - draggable via the video area by its own captured
drag (`StartMiniPlayerDrag`; deliberately **not** a system `HTCAPTION` move loop, whose Aero Snap
resized the frameless window at screen edges), resizable via `WS_THICKFRAME`,
mutually exclusive with fullscreen, restoring the saved placement on exit/`prepareExit`. The
**hold-to-open-the-guide gesture is disabled in this mode**: the picture is the window's drag handle,
so a hold there means "pick the window up"; handing the session over to the guide mid-drag closed the
player and left the drag broken (reported). `onOpenGuide` is `null` for the Flutter overlay while
`_isNativeMiniPlayer` is set, and the native surface's long-OK branch is gated on
`!g_native_window_mini`. The mini bar has no guide button either - the gesture is simply unavailable
until the player is restored. **The compact window takes the shape of what is shown**: a *fixed*
aspect (`16:9` / `4:3`, the setting or a per-channel pin) sets the window ratio outright, and
everything else is **16:9**, the broadcast norm. It used to inherit the *window* ratio at entry, so
opening PiP from a fullscreen window on an ultrawide display pillarboxed a 16:9 channel — and because
`WM_SIZING` preserves the ratio, the bars survived every resize. Taking the stream's *coded* size
instead was the next wrong answer: providers report frames like 720×576 or 704×576 (1.22–1.25) for
16:9 pictures, which produced letterbox bars above and below. A PiP frame saved by an older build is
reshaped to the current ratio on the way in. **The saved frame is a *window* rect; the dock maths is
in *client* coordinates.** `miniPlacementChanged` records `GetWindowRect`, while entry sizes the
window from client numbers and grows them by `AdjustWindowRectEx`. Two bugs lived in that
conversion and are fixed together: feeding the frame in directly grew the window by the sizing
border twice ("restores PiP slightly off"), and the conversion **subtracted** `AdjustWindowRectEx`'s
`left`/`top`, which are *negative* — so every entry moved the whole window one border down and right,
and a corner-snapped PiP drifted until it sat over the taskbar ("PiP уехал вниз"). The frame is now
converted to client coordinates once (adding the border deltas back), and the clamp applies to the
**frame**, not the client, so the window can never hang past the work area by a border. **The native
drag request has its own message id.** It used to share
`WM_APP + 0x50` with the tray-icon callback, and the tray branch is handled before the message
switch — so the video surface's `kMiniDragStartMessage` was swallowed by the tray handler and the
window could not be dragged by its picture on the native surface at all (the "PiP does not drag"
report). `kMiniDragStartMessage` is now `WM_APP + 0x51`; the embedded surface never used it (it
calls `beginWindowDrag` directly). The
mini bar replaces the full chrome: no top bar/badges, one compact row with play/pause,
previous/next (when the route has step targets), mute, **restore** and **close**. Restore is the
same `miniPlayer` toggle and returns to the mode the user came from (windowed, or fullscreen
re-entered natively via `SetNativeWindowFullscreen`). Close posts `WM_CLOSE`, so the
close-to-tray preference still decides whether it hides or quits. Resizing is aspect-locked in
`WM_SIZING` (`EnforceMiniAspect`) to the ratio captured on entry — both axes are adjusted, so a
side drag resizes the whole window — and the bar **auto-hides while playing**, leaving clean
video-only PiP; mouse movement over the video (the surface posts the same reveal message the full
player uses) or any tap brings it back, and paused playback keeps it up. The previous pin state
is restored on exit.
**A watched-progress hairline sits on the bottom edge of the PiP window in VOD/catch-up** — no
numbers, just a three-pixel line (dark track, accent fill): the GDI overlay draws it at the client's
bottom edge on the native Windows surface, the shared Flutter overlay's mini path draws the same
thing (`kMiniProgressBarKey`) on the embedded surface. It is deliberately **outside** the
auto-hiding bar: the floating window spends most of its time video-only, and "how far in" is exactly
what the user wants to judge then. Live has no timeline, so the line is absent, and it stays hidden
until the stream reports a duration. Being the bottom-most three pixels it never takes the drag: the
native overlay is `WS_EX_TRANSPARENT` while the chrome is down, and the Flutter copy is wrapped in an
`IgnorePointer` so the picture underneath keeps moving the window.
The custom drag snaps **live**: within ~14 px of a work-area edge the frame is pulled onto that
edge, and the grab offset is deliberately *not* re-anchored on a snap, so pulling away detaches
after those ~14 px instead of sticking forever. The offset is re-anchored only when a true outer
edge clamps the frame (then the cursor has overshot and the window must follow the reverse move
at once). The glued sides are recorded on release (and on `WM_EXITSIZEMOVE` after a resize) and
kept glued while resizing — a snapped axis wins over the aspect lock when both of its sides are
pinned. Rewriting the drag rectangle inside Windows' own move loop was what made the rest of a
drag behave as a resize; this loop is ours.

Everything here is per-monitor, never assumed at `(0,0)`: the drag reads the work area of the
monitor under the cursor (`MonitorFromPoint`), so negative coordinates, different resolutions and
taskbars on any side work; snap flags are recomputed against that monitor's work rect. An edge
shared with another monitor snaps like any other when approached from inside, but is not a wall:
once the frame is pushed past it, the neighbour's area takes over (clamped to the virtual
desktop), so the window crosses freely while every monitor boundary is still a snap target.
`WM_DPICHANGED` is intercepted in mini mode: Windows' suggested rect would change the window's
shape on a monitor with different scaling, so only its width/position are taken and the height is
rebuilt from the entry aspect, then clamped to the new work area.

Restoring from the mini-player also restores the **show state**: a maximized source window is
`SW_RESTORE`d before the compact restyle (the saved placement keeps `SW_SHOWMAXIMIZED`), the
normal frame is then captured with `GetWindowRect` — **not** `WINDOWPLACEMENT.rcNormalPosition`,
whose workspace coordinates could fail the secondary-monitor check and fall into the
"maximized at PiP size" path — and the exit re-applies `ApplyFramePlacement` with that frame and
maximize flag. A captured frame whose size equals the applied PiP frame (within 4 px of DWM
rounding) is treated as a corrupt capture and skipped, and the fallback no longer calls
`SetWindowPlacement` on its own: it sets `rcNormalPosition` via `SetWindowPos` and then applies the
show command. `SetWindowPlacement` alone was not enough after the style round-trip; the explicit
frame is what makes a second visit restore correctly. **The fallback frame is itself checked**: once a
restore has landed at the compact size, `rcNormalPosition` faithfully reproduces it, so a
PiP-sized normal rect (≤ 700 px wide and equal to the applied PiP frame) is replaced by 70 % of the
work area instead of restoring the wall again.

**Three states, one owner.** Fullscreen on Windows belongs to the *window*: the GDI bar's glyph is
derived from `WS_OVERLAPPEDWINDOW` on every `setControlState` (not from Dart's cached flag), because
VOD and Live used to disagree — a film drew the inward "leave fullscreen" arrows while Live drew
"Full", and nothing told Dart that entering PiP had silently left fullscreen. The mini transition now
reports both `miniPlayerChanged` and `fullscreenChanged`, `mini_return_fullscreen_` is derived from
the style at entry (so leaving PiP re-enters fullscreen even when the runner never initiated it), and
`createSurface`/`destroySurface`/`prepareExit` **reset the whole `NativeControlState`** — a hidden
overlay that kept its state painted the last film's title, synopsis and scrubber over a live channel
the moment a zap banner repainted it.

**Icons: the two arrows, and they point at the destination.** Every window affordance is the same
pair — `E740` (two arrows outward) = "go fullscreen", `E73F` (two arrows inward) = "go to a normal
window" — in the full bar *and* in the mini bar, on both the GDI and the Flutter overlay, and for
Live as well as VOD (the Flutter mini bar used to print the word **Full**, which said nothing about
where the press actually lands). The mini bar's restore button therefore draws **the mode it returns
to**: expand when PiP was entered from fullscreen (`g_native_mini_return_fullscreen`, mirrored from
`mini_return_fullscreen_`; Dart keeps the same value in `_miniReturnFullscreen`), collapse when it
was entered from a normal window. The fullscreen button in the ordinary chrome follows the same rule
in reverse — collapse while fullscreen, expand while windowed — which is why the Flutter overlay now
takes `fullscreen` from `PlayerScreen`.

The PiP frame itself is remembered across visits and runs: after entry, every drag/resize gesture
and every restore, the runner sends `miniPlacementChanged` (`x,y,width,height`, physical pixels)
and Dart stores it in the keychain (`AppSettingsStore.miniPlayerPlacement`). `setMiniPlayer`
accepts the saved frame back on entry, clamped to a live monitor's work area, so the window
reopens where the user left it — including after quitting the app from PiP — instead of jumping
to the bottom-right corner.

The zap blackout mask is an overlay above the whole playback surface (it hides the previous
channel's stale frame). A channel that goes into reconnect before producing a frame never clears
it, which also hid every control (and the mini bar). `_reconnectLive` now drops the mask when the
reconnect starts, with the chrome pinned by `_reconnecting`, so Back/restore/close stay reachable
on a stalled stream. The boss key (`F12`) hides the mini window to the tray exactly as it
does the full player, and tray restore brings the mini geometry back. `TopControlsHeight()` is
0 and `BottomControlsHeight()` is `kNativeBottomControlsHeightMini` in this mode, which is what
keeps the click-through region and hit-testing to the single bar.

The **embedded (media_kit texture) surface** — the normal Windows SDR live/VOD path — gets the
same window mode through the same `setMiniPlayer` call, but draws its bar in Flutter instead:
`EmbeddedPlayerControls` switches to a compact row (play/pause, previous/next, mute,
back-to-player, close) that fades out after three seconds while playing — hover or tap reveals it,
and paused playback keeps it up, matching the native bar — the PiP button sits beside fullscreen in the right cluster, and
`P` is the keyboard counterpart on both surfaces. The runner deliberately does **not** create
its GDI overlay for this path (`SetNativeWindowMiniPlayer` only recreates it when
`native_video_surface_` exists), because the full Flutter chrome is already there. Dragging the
embedded mini window goes through `beginWindowDrag`, which starts the same captured
`StartMiniPlayerDrag`, and the
embedded Close uses the `closeWindow` method so close-to-tray still applies. `Escape` in the
mini-player restores the full player rather than popping the route.

### Live zapping (Phase 4 — native HWND key ring + banner)

**Implemented.** The native HWND surface now owns its own key ring and draws its own zap banner,
mirroring Android's Phase 2 at the same Activity-boundary placement.

**Key ring** (`windows/runner/zap_key_policy.h`). A pure, deliberately **Windows-free** header —
raw virtual-key codes mirrored as plain `int`s rather than pulled from `<windows.h>`, so it reads
(and could be unit-tested) without a Win32 toolchain — structurally mirroring
`android/.../player/ZapKeyPolicy.kt` field for field. `flutter_window.cpp` `static_assert`s every
mirrored constant against the real `VK_*` at compile time, so a typo fails the build instead of
shipping a dead key; there is no C++ test harness in this runner. `DecideZapKey` is consulted at
the top of `FlutterWindow::MessageHandler`'s `WM_KEYDOWN` branch — **before** the existing
Escape/Back handling, because a half-typed number is the first rung of this screen's Back ladder —
and again inside both `NativeControlsWndProc` and `NativeVideoSurfaceWndProc` (`IsZapKeyPress`) to
decide whether the ordinary reveal-on-input `PostMessage` should fire.

- **Digits are unambiguous** and act regardless of chrome visibility; a repeat is swallowed
  (`kSwallow`, not `kNone`) rather than let through, since a held digit key must not stack the same
  number four times or leak into the overlay's own key handling.
- **PGUP/PGDOWN are the only channel-change keys on this surface** (there is no Linux
  `CHANNEL_UP`/`LAST_CHANNEL`) and they mean one thing whether the chrome is up or not; repeats pass
  through (holding scans, and Dart's 600 ms settle collapses that to one `create_link`). They run
  **against** the Android/Windows channel keys on purpose — `PGDWN` is "step forward" to a remote,
  the scrollbar gesture — so `PGDWN` sends `zap:up`, the next channel.
- **A half-typed number's OK/Back rung sits above the chrome test**: Return/`VK_SELECT` commits it
  (`kActivate`) and Escape/Backspace clears it (`kBack`) while `digits_pending`, before either key's
  ordinary meaning on this screen runs.
- **The arrows are the contested keys**: claimed only while the chrome is hidden (Up/Down = channel
  up/down; Right = "previous channel", swallowed on repeat so holding it doesn't flap back and
  forth). **Left opens the quick list** (Phase 6c, below), and `kZapQuickListEnabled` is now
  `true` — it stays as the one switch that takes the list rungs back out of the policy. It exists
  because the window procedure has to answer synchronously and cannot wait for Dart's `zap:list`
  reply: while Dart still declined that command, claiming Left would have silently broken its
  ordinary chrome-reveal job rather than visibly doing nothing. Android's `QUICK_LIST_ENABLED` is
  still `false` (Phase 6b).
- **`zap_active` (a live route with a zap controller behind it) is read off a new `zapEnabled` key
  on `setControlState`** (`NativeControlState.zap_enabled`, `ZapActive()`). Without it a live route
  opened with no `LiveZapController` — the EPG grid's own play path — would have its arrows claimed
  by a policy that then gets "not consumed" back from Dart, turning them into dead keys instead of
  the chrome-reveal they'd otherwise do.
- **`digits_pending` is read from a native mirror**, never a round trip to Dart: `ZapDigitsPending()`
  checks `g_native_zap_state.digits` (the authoritative buffer from the last `setZapBanner` push)
  **or** `g_native_zap_digits_optimistic`, a flag set the instant a digit is dispatched and cleared
  by the next `setZapBanner` — the same optimistic-mirror shape `HdrPlayerActivity` uses, for the
  same reason (the decision must be synchronous, and the worst a stale mirror can do is let one Back
  press peel a control layer instead of clearing the buffer).
- **No zap key reveals the chrome.** `MessageHandler`'s zap branch never calls
  `ShowNativeControls(true)` — the banner is what acknowledges the press.

**Banner** (`NativeZapState`, `PaintZapBanner`, `DrawChannelIdentityRow`, a shared
`DrawLiveEpgStrip`). Pushed by the inbound `setZapBanner` method call
(`FlutterWindow::UpdateZapBanner`) — its own method, **not** folded into `setControlState`'s 2 Hz
coalescer, because a banner has to track every press. It describes the **cursor's** channel, not the
playing one (`NativeZapState`'s own `epg_now_*`/`epg_next_*`, never `NativeControlState`'s), which
is why it can't reuse the ordinary control state at all.

- **`DrawLiveEpgStrip` and `DrawChannelIdentityRow` are shared** between the bottom bar (now via
  `BottomLayout::identity`/`epg`, replacing four separately-hand-laid-out rects with one strip
  drawn by one function) and the banner — the fifth surface in this app that has to draw this exact
  strip identically (docs/player.md counts the others), and a second copy inside one file would be
  the easiest of all of them to let drift. `DrawLiveEpgStrip` takes an `aa` flag: `true` inside the
  bars (their gradient backdrop already carries real alpha, so the antialiased compositor
  `FillRoundRectAA` can blend against it), `false` inside the banner (a floating panel whose
  background GDI just drew with alpha still at 0 — blending there would read it as transparent, so
  the banner uses plain `FillRoundRect` + the same normalize-then-mask path the info panel and list
  menu use). This is the same split `FillRoundRectMaybeAA` already documented for those two panels,
  just now shared with a third.
- **The overlay window stays visible with the chrome hidden while the banner has something to say**
  (`FlutterWindow::NativeOverlayTargetVisible() = native_controls_visible_ || ZapBannerShown()`).
  `ShowNativeControls`/`ApplyNativeControlsVisibility`/`BringNativeControlsToFront`/
  `InvalidateNativeControls` all switched from asking `native_controls_visible_` to asking this
  wider predicate, and `UpdateNativeControlsRegion` clips to the banner's own round-rect
  (`ZapBannerRect`) rather than the bars' region while the chrome is down — without a region rebuild
  there the banner would be clipped away by the bars' region and never appear. While only the
  banner is up the overlay is decoration, not chrome, so it also gets `WS_EX_TRANSPARENT`: it has no
  hit targets, and without that style a mouse move over its band would never reach the video
  surface's `WM_MOUSEMOVE`, which is the only thing that reveals the chrome.
  `ApplyNativeControlsVisibility` sets/clears the style on every crossing.
- **A zap's own deliberate stop is not read as a user pause.** `UpdateNativeControlState`'s
  paused-reveal logic used to key on `playing` alone; a zap stops the stream between channels
  (`_zapStopCurrent`), so without a `zap_settling` guard (`g_native_zap_state.settling && ZapActive()`)
  every channel change would throw the chrome up mid-zap — taking the banner down with it (the two
  are mutually exclusive) and handing the arrows back to the control row at the one moment the user
  is certainly still holding one.
- **The 3 s dwell timer is a Win32 timer** (`kNativeZapBannerTimer`), restarted (never stacked) on
  every `setZapBanner` push, mirroring Kotlin's `ZAP_BANNER_VISIBLE_MS` and the Lua OSD's
  `ZAP_BANNER_VISIBLE_S`. Its expiry (`HideZapBanner`) is a repaint request, not an unconditional
  hide — a half-typed number or a transient message outlives it (`ZapBannerShown()`), the same
  `outlivesTimer` rule the Dart banner and the Lua OSD both apply. `HideZapBanner` repaints
  *directly*, before flipping visibility: a layered window keeps whatever was last composited into
  it, so hiding it with the banner still on the DIB would flash that banner for one frame the next
  time the chrome came up.
- **Android keys its banner timer on the push's `atMs`, not on arrival.** The
  auto-switch countdown re-pushes the banner every second without touching the
  stamp; when `HdrPlayerActivity.applyZapBanner` stamped `now` on every push,
  that repaint restarted the 3 s hide timer forever and the channel-name banner
  sat over a hidden-chrome picture. `_pushZapBanner` now sends `_zapBannerAtMs`
  and the Activity only falls back to `now` when the key is absent (an older
  Dart build).
- **The banner reuses the existing cached back buffer** (`OverlayBackBuffer`) — no new DIB — and
  composites through the same `CompositeOverlayBands` helper the ordinary chrome paint uses
  (extracted from the pre-existing inline code specifically so the two paths can't diverge).
- **`ResetZapBanner`** clears the native zap state and kills the timer on `destroySurface`,
  `prepareExit` and `OnDestroy` — genuine session teardown — but **not** from `DestroyNativeControls`,
  which also runs on an ordinary fullscreen/mini-player transition (via `RecreateNativeControls`):
  dropping the banner there would leave a held key's press unacknowledged mid-transition.

### The quick list on the native HWND surface (Phase 6c)

**Implemented.** The GDI overlay renders the frozen `setQuickList` payload (see "The quick list
(Phase 6 …)" under "Live zapping"), and the key ring gained the open-list half of the frozen
mapping. Nothing about the transport changed: `setQuickList` is a method call on the existing
`iptvs/native_hdr_player` channel, beside `setZapBanner`, and the commands go back out on
`nativeControl` like every other one.

**The payload becomes a Win32-free value type first.** `windows/runner/zap_quick_list_state.h`
holds `QuickListState`/`QuickListRow`, the two enum parsers, and the two pieces of arithmetic
worth being sure about — `QuickListVisibleRowCount` (how many rows fit) and
`QuickListVisibleStart` (which slice of the pushed window to draw). It includes neither
`<windows.h>` nor a Flutter header, for the same reason `zap_key_policy.h` doesn't: this runner
has no test harness, and the half that can at least be compiled and asserted on with a plain
`g++` should be the half where a mistake is invisible. `FlutterWindow::UpdateQuickList` is the
thin adapter — it reuses the existing `Encodable*Arg` helpers on each row element (they accept
any value that *holds* a map, so a row needs no second set of helpers) and then hands over.

- **Two levels of windowing.** Dart ships ~40 rows around the cursor out of a range that is
  routinely the whole catalog; the panel then draws the `kNativeQuickListMaxRows` (9) of those
  that fit. `QuickListVisibleStart` is the same centre-and-clamp arithmetic as Dart's
  `zapWindowStart`, so the cursor is always inside the slice — a slice that missed it would draw
  a list with no visible selection, which on a remote is indistinguishable from a frozen screen.
  The position readout and the scrollbar are drawn from `selectedIndex`/`total`, which are
  **absolute**, so a 250k-row range gets a thumb that means something.
- **It is a mode of the existing list menu**, not a second panel style: same background, radius,
  header height, padding and fonts as `PaintListMenu`, and the cursor row takes the accent fill
  that menu gives its active row. Only the row differs, because a quick-list row carries a second
  line, a badge and a playing marker. It is banded between *where the bars would be*
  (`kNativeQuickListMarginTop`/`Bottom`, sized off the tallest live-EPG bar) whether they are on
  screen or not — the chrome can be revealed over an open list by a mouse move, and a panel that
  jumped when the bars appeared would move the cursor's row out from under the eye. That banding
  is also what keeps the panel clear of the bars' own alpha normalization, which must never run
  twice over one pixel.
- **Rows print Dart's copy and nothing else.** `label`, `secondary` and the `ON NOW`/`CATCH-UP`
  badge are drawn verbatim; `playing` gets a small play glyph (the playing channel is not
  necessarily the selected one); `past` dims both lines rather than hiding the row, since a past
  programme is still playable. **`archive` gets no mark of its own** — `LiveZapController` sets
  the badge to `CATCH-UP` for exactly the rows it flags `archive`, so a second affordance would
  say the same thing twice. There is no mode glyph beside the heading either: this surface's list
  menu has a text header, and the heading already names the rung. `loading` draws "Loading…" and
  an empty list draws Dart's `emptyLabel` (falling back to "Nothing here" only if it is absent).
- **Floating-panel alpha path, as always here**: plain `FillRoundRect` throughout (including the
  badge, which is why `DrawBadge` took an `aa` flag — `FillRoundRectAA` blends against a
  destination alpha that GDI has not written yet), then `GdiFlush` →
  `NormalizeNativeControlBitmapAlpha` → `ApplyRoundRectAlphaMask`, exactly like the banner, the
  info panel and the list menu. Because `PaintQuickList` normalizes its own rect, it is painted
  **after** the chrome paint's other alpha passes: a pixel normalized twice comes back
  double-darkened.
- **The overlay window stays up for it with the chrome hidden**, the same way it does for the
  banner: `NativeOverlayTargetVisible()` is now
  `native_controls_visible_ || ZapBannerShown() || QuickListShown()`, and
  `UpdateNativeControlsRegion` ORs the panel's round-rect into the clip region in *both* branches
  — with the chrome down (or the list would be clipped away entirely) and with it up (or the bars'
  region would clip it). **The banner yields to the list**: `ZapBannerShown()` returns false while
  `QuickListShown()`, enforced inside that predicate rather than at the call sites so the paint,
  the clip region and the window's visibility cannot disagree. Both sit in the lower-left and both
  describe the cursor's channel, so drawn together they would print it twice from two cursors —
  the same rule Dart's `_zapBannerVisible` applies to the shared Flutter overlay.
- **The list *panel* became a mouse target, and that is the one thing it costs the
  surface.** The rows are the keys' OK verbatim — press one and the cursor goes to it, then plays
  it, the same two commands in the same order the Flutter overlay's row handler sends
  (`zap:move:<delta>` only when the row is not already selected, then `zap:activate`) — and one
  wheel notch is `kZapWheelRows` rows of cursor movement (`QuickListWheelDelta`, `kNativeWheelRows`
  on this side), never an activation. This needed three separate changes, because the panel was
  previously *deliberately* pass-through:
  - **`WS_EX_TRANSPARENT` is dropped while the list is up.** That style is what let a mouse move
    over the banner's (and the list's) band reach the video surface's `WM_MOUSEMOVE`, the only
    thing that reveals the chrome — so with it still set the press never reaches this window at
    all. Only the **banner** stays transparent; the quick list's rect is already in the window
    region (`UpdateNativeControlsRegion` ORs it in with the chrome down, or the panel would be
    clipped away), so the rows are reachable without it.
  - **The row click is handled in `WM_LBUTTONDOWN`, not in `NativeControlCommandFromPoint`.** One
    press on an unselected row means *two* commands, and that function is one-string-per-point by
    contract — a single-command version of it would have had to drop either the move or the
    activation, and dropping the activation is what "click a row" is for. The branch returns before
    `NativeControlCommandFromPoint` is reached, so that function no longer has any quick-list case
    at all.
  - **The wheel is handled twice, on purpose.** Win32 sends `WM_MOUSEWHEEL` to the **focus**
    window, not to the one under the cursor, and the focus sits on the native *video* surface for
    as long as native playback runs — so the video surface's WndProc is where a notch over the
    panel actually arrives. The overlay's own handler stays for the case where it does hold focus.
    Both derive the panel rect from the same client rect (the surface fills it) and answer
    identically. A notch outside the panel still falls through to the reveal-and-ignore path it
    always had.
  - `QuickListRowHit` is the one hit test, and it asks for the **absolute** row behind the point:
    `QuickListRowMoveDelta` is handed the index inside the pushed *window* and resolves it against
    `selected_index`, because the panel draws 9 of the ~40 rows Dart shipped. Rows are hit-tested
    from the painted geometry rather than restated constants; a click below the last row clamps
    onto it, since the panel's bottom padding is drawn over the same pixels. A press inside the
    panel that misses every row — the header, the padding, the empty/loading body — **closes the
    list** (`zap:close`), the way an outside click closes any popup; so does a press on the video
    **outside** the panel, which is handled on the video surface (`QuickListShown()` there), since
    the overlay's region covers only the panel. Neither is allowed to fall through to the chrome
    toggle underneath — "not a hit on a row" must not become "toggle the chrome" (the shared
    Flutter overlay reaches the same end by handling the outside tap on the panel and on the
    background layer).
  - docs/tv-navigation.md's rule that the list is a selection model driven by the surface's key
  ring is unchanged: **rows are not focus targets and not navigable by geometry traversal.** A
  pointer names a row directly, which is what a pointer is for; it never moves a focus ring.
- **Closing repaints before hiding.** `UpdateQuickList` reuses `HideZapBanner`'s trap: a layered
  window keeps whatever was last composited into it, so taking the overlay down with the list
  still on its surface would flash the list for a frame the next time anything brought the window
  back. It also returns early when a *closed* list is pushed over a closed list — that is every
  keypress of a held zap, and rebuilding the clip region for each of those is churn with a known
  answer. `ResetZapBanner` (session teardown only) clears the list along with the banner.
- **The back buffer is reused** (`OverlayBackBuffer`) and the panel's rect joins `current_rects`,
  so it is cleared, composited and — when it closes — erased through the same
  `CompositeOverlayBands` path everything else on this overlay uses. No new DIB, no new counted
  resource.

**The control-row opener.** `BottomLayout::quick_list` is the leftmost control of the right
cluster — **immediately left of "Go to live"** — placed last in a cluster that lays out
right-to-left. A **channel list**, drawn as each surface's list picture: Segoe MDL2 `\xE8FD`
("BulletedList") in the GDI bar, Material `format_list_bulleted` on the shared overlay and in the
Lua OSD (U+E2B8, verified against the vendored font as `format_list_bulleted_baseline`), and
`Icons.AutoMirrored.Filled.List` in Compose. The **bolt** is the zapping *mode* toggle
(random/auto-switch, Android only), not this opener. It is gated on `ZapActive()` — `is_live && zap_enabled`, where `zap_enabled`
arrives on `setControlState` (this surface has no `open` payload to read it from) — the **same**
predicate the key ring uses for Left and `G`, so the pointer affordance and the keys can never
disagree about whether a list exists. Focus order (`FocusableItems`): **quick list → Go to live →
favourite star → speed/audio/CC → aspect → info → fullscreen**, matching the visual order; it is
an ordinary focus stop, like the star. Its filled background means focus **or** engaged (the list
being on screen), the same split the audio/subtitle/info buttons use for their own panels.

**It toggles** (`QuickListToggleCommand` → `zap:list` / `zap:close`), which is the one place this
surface deliberately differs from Android and Linux. Opening the list stands the chrome down
there, so their button is off screen while the list is up and can only ever send one command;
Windows leaves the chrome alone (the panel is banded clear of the bars and the key ring claims
the arrows either way), so the button stays under the pointer — a visible control whose second
click does nothing reads as broken. It is also the **only mouse-only way to close the list**,
since the panel itself is not a hit target; without the toggle a mouse user would need Escape.

**Key ring, with the list open** (`DecideZapKey`'s new `quick_list_open` argument, read from
`QuickListShown()` at both call sites — the `MessageHandler` branch and `IsZapKeyPress`, so a
press that drives the list still suppresses the reveal-on-input post). The whole frozen mapping:

| Key | List closed | List open |
| --- | --- | --- |
| Left | `zap:list` (chrome hidden only) | `zap:back` |
| Right | `zap:prev` (chrome hidden only) | `zap:descend` |
| Up / Down | `zap:up`/`zap:down` (chrome hidden only) | `zap:move:-1`/`zap:move:1`, repeats allowed |
| Return / `VK_SELECT` | commits a pending digit buffer, else falls through | `zap:activate` |
| Escape / Backspace | clears a pending digit buffer, else falls through | `zap:back`, **ahead of the ordinary back branch** |
| Page Down / Page Up | `zap:up`/`zap:down` | `zap:move:39`/`zap:move:-39` - a **pageful**, not a row |
| Digits, numpad digits | `zap:digit:N` | `zap:digit:N` (Dart moves the cursor instead of zapping) |
| `G` | `zap:list` | `zap:close` |

- **The arrows stop being chrome-gated while the list is open.** They are contested only when the
  alternative is the control row; with a list on screen they are unambiguous, and handing Up to
  the control row there would move two cursors with one press. Escape/Back is likewise claimed
  with the chrome up, because the list's rungs sit *above* the player's chrome ladder
  (docs/tv-navigation.md).
- **`G` is this surface's `GUIDE`**, because Win32 has no virtual-key code for a remote's guide
  key at all - the same kind of stand-in the page keys make for a remote's channel keys, which is
  also why those run *against* `CHANNEL_UP`/`CHANNEL_DOWN` rather than mirroring them. It was
  chosen against the keys this screen already uses (F
  fullscreen, M mini-player, I info, S star, plus Dart's own `CallbackShortcuts` map, which binds
  no other letter), and it toggles, since a dedicated key that does nothing the second time reads
  as a dead remote. `kZapVkGuide` is `static_assert`ed against `'G'` beside the `VK_*` mirrors.
- **Repeat handling follows the closed-list rules**: the cursor arrows repeat (holding one is how
  a long list is scanned, and the cursor clamps rather than wraps), everything else is swallowed
  on repeat — consumed, no command — so a held key cannot leak into the overlay's focus ring.

### The Escape back ladder on the native HWND surface

**Hiding the chrome remembers where the focus was.** The Android overlay is composed through
`AnimatedVisibility`, so hiding it removes its children — and the `FocusRequester` objects inside
them — from composition. Re-showing therefore had nothing to restore and always landed on
play/pause, which made "hide the bar, bring it back" restart the walk from the first button every
time; in VOD it was every time, because the bar hides on its own timer. The memory is **keyed**, not
a saved requester: every control registers its *current* requester under a stable key on composition
(`PlayerFocusMemory.register`, a `SideEffect`) and reports the key when it takes focus
(`noteFocus`) — the play/pause button, the transport buttons, the chips and both sliders (the
scrubber and the volume chip have their own keys). On re-show the bar resolves the key against the
controls composed **now**, so the requester is live; only a key with no control on screen (Go to
live once live, the step pair on another route, a menu that closed) falls back to play/pause.
Keeping the old requester object was not enough: its `requestFocus()` throws once the control has
left composition, which is exactly what reset VOD to pause.

**A visible bar with nothing focused is repaired too.** Losing focus without the bar leaving
composition happens when a panel that took it goes away — the in-player quick list is the reported
case: open the list, close it, and the chrome was still up but owned no focus, so the next OK
re-tread the row from the first button. A watchdog requests play/pause after one frame whenever the
bar is visible, no menu or info panel owns it, and nothing inside the bar has focus; `onFocusChanged`
on the overlay is what tells it apart from a bar that merely finished animating.

**Implemented.** Escape used to call `ShowNativeControls(true)` and send `back` unconditionally,
so it tore the player down from under an open menu, an open info panel or a control row the user
had only just revealed. It now peels **menu → info → hide controls → exit**, one rung per press,
through `windows/runner/player_back_policy.h` — a new Win32-free header (`NextPlayerBackAction`,
`PlayerBackAction`) that is a structural mirror of Kotlin's `nextPlayerBackAction`. That makes
**two** Win32-free headers in this runner a plain `g++` can check, beside `zap_key_policy.h` and
`zap_quick_list_state.h`.

- **It carries no quick-list rung, unlike Kotlin's.** `DecideZapKey` already claims Escape while
  the list is open (sending `zap:back`, whose rung only Dart's mode stack knows), and this
  surface has no second Back path — the overlay's Back arrow is an explicit Exit command, not a
  system Back — whereas Android also reaches its ladder from the gesture-Back dispatcher, which
  never passes through `ZapKeyPolicy`. Repeating the rung here could only peel two layers for one
  press. The digit rung sits above the ladder for the same reason.
- **`controls_visible` is read from `native_controls_visible_`**, the chrome's authority, never
  from the overlay window's own visibility — that window stays up for the zap banner and the
  quick list with the chrome down.
- **A live reconnect skips the hide-controls rung.** Reconnect pins the chrome, and while the
  stalled stream reads as not-playing the paused-media rule re-shows it after every hide; treating
  that pinned chrome as visible made Escape hide it forever and never reach exit. With no menu or
  info open, Back now exits even while "Reconnecting…" is up; menus/info still peel first.
- **Repeats are swallowed** (consumed, no action), matching `HdrPlayerActivity.dispatchKeyEvent`
  and `DecideZapKey`'s own Escape repeats; passing one on would let Flutter read the press twice.
- **`SuppressesControlsReveal()` is what makes the ladder possible at all.** Both child window
  procedures *post* `kNativeVideoSurfaceInputMessage` ahead of the key, and that message calls
  `ShowNativeControls(true)`; posted messages run in order, so any key whose meaning depends on
  whether the chrome is up sees it already true. Escape therefore joins the zap keys in
  suppressing that post — otherwise Escape with the chrome hidden would raise the bars and then
  hide the bars it had just raised, forever, and never exit. It was safe only while Escape meant
  one unconditional thing.

**Not verifiable here:** no Windows toolchain and no HDR display in the development environment,
so the panel's real geometry over video, the glyph the play marker resolves to, and every key
above need an on-device pass. The pure halves (`zap_key_policy.h`, `zap_quick_list_state.h`) are
compiled and asserted on with `g++ -std=c++17 -Wall -Wextra -Werror` as scratch work; there is
still no committed C++ harness in this runner.

### System tray icon

The runner puts an icon in the shell notification area (reusing `IDI_APP_ICON`) so the window can
be hidden and restored without quitting — the one affordance that survives a hidden window.
`CreateTrayIcon`/`DestroyTrayIcon` add/remove it in `OnCreate`/`OnDestroy`; `kTrayCallbackMessage`
(`WM_APP + 0x50`) carries the mouse event, and `HandleTrayCallback` turns a left-click/double-click
into `RestoreFromTray` (`ShowWindow(SW_SHOW)` + `SetForegroundWindow`) and a right-click into a
popup menu with two items: **Hide/Show window** (a toggle) and **Exit**.

`WM_CLOSE` is intercepted: unless the runner was told to force-quit, closing the window (X, Alt+F4,
the taskbar close) **hides it to the tray** instead of quitting, so the app keeps running with no
window. `ShowWindow(SW_HIDE)` does **not** drive the engine to `AppLifecycleState.hidden` on Windows
(the engine keeps the child Flutter view in its "visible windows" set, so the state lands on
`inactive`), which is why the runner sends a native `trayHidden` event on the `iptvs/tray` channel
instead; Dart raises `silenceRequest` (`lib/player/tray.dart`), and the channel list pauses the
preview while the player **stops a live stream** (VOD keeps a pause) — so no stream keeps playing
behind a window the user cannot see.
**Live is stopped, not paused, and that is deliberate on two counts.** A paused live keeps its
now-stale buffer: the stream runs ahead while the window is hidden, so the resume plays seconds
behind the live edge and the picture breaks where the demuxer crosses the old segments. And its
recovery paths (a player error, a clean EOF, the stall watchdog) re-resolve and reopen the source —
`open` starts playing again — so a dead channel would be retried every few seconds behind the hidden
window (observed as endless `serve_not_available` fetches in the provider log). `PlayerScreen`
therefore tracks `_silenced`: on hide it calls `_player.stop()` for live (release the connection;
VOD pauses), every error/EOF/watchdog reconnect stands down while set, and the restore leg calls
`_goToLive()` — re-resolve and reopen **at the live edge**, not `play()` on a stale buffer. The
preview already suppresses its own EOF restart while the app has paused it
(`previewOwnsEofRecovery`'s `pausedByApp`).
`HideToTray` also explicitly hides the **native controls overlay**: that window is an *owned*
`WS_POPUP` of the top-level (the video surface is a `WS_CHILD` and hides with the parent), and
Windows auto-hides owned windows only when the owner is **minimized** — `SW_HIDE` alone would leave
the chrome floating over the desktop on an otherwise hidden window (VOD on the native HDR surface,
reported live vs SDR-embedded live). That single hide is not enough on its own: silencing a paused
player pins the chrome and would re-show the owned popup within a millisecond, so the hide is
**authoritative** — both `ApplyNativeControlsVisibility` and `BringNativeControlsToFront` (the one
re-show that bypasses it, via `ResizeNativeVideoSurface`) refuse to render the overlay while the
top-level is not visible, and `RestoreFromTray` shows the window first and then re-applies the
chrome state it was tracked at.
**Hide also remembers the monitor, not just the frame.** `HideToTray` captures the top-level frame and
`IsZoomed` before `SW_HIDE`, because a display sleep/wake can move a hidden HWND to the primary.
`RestoreFromTray` re-applies that frame (through the same `MonitorFromRect`/work-area clamp the
keychain placement uses) before showing, and any other `WM_SHOWWINDOW` route does it on the show edge
as well. `CurrentWindowPlacement` reports the captured frame while hidden, so quitting from the tray
after a wake still records the monitor the user hid it on. That is runtime state; the keychain record
remains the across-run preference.
Restoring sends the mirror `trayShown`, and `resumeRequest` resumes what was paused. **The
visibility events follow the window, not just the tray's own calls:** `FlutterWindow::MessageHandler`
mirrors `WM_SHOWWINDOW` (guarded by `!IsIconic`, so an ordinary minimize is not a hide) as
`trayShown`/`trayHidden`. `HideToTray`/`RestoreFromTray` still send their own (the notifications are
idempotent), but they are only the tray's call sites — a window restored by any other route left the
tray-hide's silence in force, and the release that never came left playback paused and the
auto-switch countdown frozen on `AutoSwitchHold.silenced` ("… hidden") with no way back. Quitting goes
through the tray menu's **Exit**, or the in-app double-Back exit, both of which set `force_quit_`
before posting `WM_CLOSE` so the real close cannot be re-intercepted. The in-app exit uses the
runner's `exitApp` method rather than `SystemNavigator.pop()`, because the Windows engine handles
`System.exitApplication`, not `SystemNavigator.pop`, and a plain `pop()` is a no-op there. The
X-button policy is `close_to_tray_` (default true), settable via the `setCloseToTray` method on
`iptvs/native_hdr_player`; `hideToTray`/`restoreWindow`/`setAlwaysOnTop` are exposed the same way.
`OnDestroy` removes the icon via the retained `tray_owner_hwnd_` — the base class has already nulled
its own window handle by the time `OnDestroy` runs, so the icon's HWND is remembered at add time.

**The boss key is F12** — a `HardwareKeyboard` handler on the app root (`main.dart`) for the windowed
and embedded surfaces, plus a runner-side `WM_KEYDOWN`/`VK_F12` for the native HDR surface, both
ending in the same `HideToTray`. **Always on top in fullscreen** (`AppSettingsStore.alwaysOnTop`,
toggled in Settings) raises the window via `setAlwaysOnTop` only while `_resolving` — the fullscreen
player route — is up; the windowed preview deliberately stays normal. The preference is mirrored in
the `alwaysOnTopEnabled` notifier so a Settings toggle reaches the live screen without re-reading the
keychain on every state change. Both window-style pushes (`setCloseToTray`, `setAlwaysOnTop`) go
through one helper that **swallows a missing or failing handler**, because both run unconditionally on
Windows — the close-to-tray preference at boot, the always-on-top sync from a post-frame callback — and
an unhandled `MissingPluginException` there is an *unhandled async error* rather than "this preference
isn't applied on this build". That is not hypothetical: it broke a widget test that merely mounted the
channel list. The sync's applied-state sentinel also starts at `false`, so mounting a channel list with
nothing playing touches neither the window style nor the log. Pinned by `test/tray_settings_test.dart`.

**Window placement is remembered across runs** (`lib/player/window_placement.dart`, `AppSettingsStore`,
toggled in Settings; Windows only). The split is the same one the tray already has: **Dart owns the
record** (it is in the keychain with the other global preferences, `app_window_placement`) and **the
runner owns the HWND**, so the whole native surface is `getWindowPlacement`/`setWindowPlacement` on
`iptvs/native_hdr_player` beside `setAlwaysOnTop`. The map is the window's **frame** rect in physical
pixels (`GetWindowRect`, not `GetClientRect` — restoring client coordinates shaves the border off the
window on every run and ratchets it smaller) plus a `maximized` flag from `IsZoomed`. The record is
stored as `x,y,width,height,maximized`, not JSON: one keychain value, read once at boot, written when
the window goes away.

Five decisions here are load-bearing, and each one is a failure mode rather than a style preference:

- **Recording is driven by *moments*, never by `WM_MOVE`.** A keychain write per drag frame is not a
  cost worth paying. It writes on the moments where the geometry is about to stop being observable:
  `WM_EXITSIZEMOVE` (the runner pushes `windowPlacementChanged` once a move/resize gesture ends),
  `silenceRequest` (the tray hide, where `GetWindowRect` still answers — a hidden window keeps its rect)
  and the `paused`/`detached`/`hidden` lifecycle. A redundant trigger writes the same value again and
  costs nothing; a *missed* one is the bug.
- **Quitting from PiP must remember the main window, not the compact one.** While
  `native_window_mini_` is set, `getWindowPlacement` returns the restore frame captured on entry (plus
  its `maximized` flag) instead of the PiP rect; otherwise a quit from PiP re-opened the app at PiP
  position/size on every later run. A stored placement that is exactly the stored PiP frame is treated
  as that old corruption at boot (`applySavedWindowPlacement`) and skipped, so a polluted record cannot
  keep the window small until the next normal save.
- **A monitor can be gone by the time the app reopens** — an undocked dock, a projector left behind. So
  the runner requires the saved rect to still land on a monitor, with `MonitorFromRect` +
  **`MONITOR_DEFAULTTONULL`**: `NEAREST` would silently accept one, and restoring onto a detached monitor
  is the one failure that needs no bug report to explain, because the app looks like it did not start. A
  *partially* offscreen rect passes on purpose — the user can drag it back, a fully detached one cannot.
  A refusal is answered as `false`, not an exception: the runner's own startup placement stands, which is
  always better than a window on a monitor that isn't there. Sizes are clamped to the work area so a
  window remembered on a 4K panel doesn't open larger than the monitor in use.
- **A maximized window is moved to its saved monitor before it is maximized.** `SW_MAXIMIZE` maximizes
  on whichever monitor currently contains the window, and the startup window is created on the primary.
  So the runner applies the saved rectangle with `SetWindowPos` first and only then maximizes. The
  first-frame `Show()` uses `SW_SHOW`, not `SW_SHOWNORMAL`: the latter restores a maximized window to
  its normal rectangle, which would silently undo a placement applied before that callback ran.
- **A malformed record is discarded whole, never half-applied** — restoring a window with the
  dimensions that happened to parse and inventing the rest is worse than not restoring. So `decode`
  demands exactly five fields with numeric bounds, `fromRunner` refuses a missing width rather than
  defaulting it (a 0 means the call failed), and **`maximized` must arrive as a real `bool`**: it
  chooses between `SW_MAXIMIZE` and an explicit rect, so reading a corrupted value as `false` would open
  a maximized window as a resizable one occupying the maximized rect — silently the wrong answer instead
  of a refused one. Sizes below 320x240 are refused on **both** sides, so a hand-edited keychain cannot
  produce an unresizable window.
- **The preference is the authority, not the record.** Absent means **on** (only an explicit `false` is
  written, matching the other toggles — a feature nobody notices is not a feature), turning it off
  *deletes* the record rather than keeping one the setting claims no longer applies, and a record that
  somehow survives the toggle is still not applied. Turning it *on* records where the window is **now**,
  so the effect is visible on the run the user is watching for it rather than the next one.

Both channel calls swallow a missing or failing handler for the reason `setAlwaysOnTop` does: the apply
runs unconditionally at boot on Windows, off Windows there's no handler at all, and a widget test has
none either. Pinned by `test/window_placement_test.dart` (encode/decode incl. the negative origin a
left-of-primary monitor reports, the reject cases, and both directions against a real `AppSettingsStore`
over the mocked keychain plus a mocked runner).

### Persisted playback audio state

`PlaybackAudioSession` (`lib/player/playback_audio_session.dart`) is the device-wide authority for
the user's volume and muted choice (the live preview's deliberate silence is never recorded).
It now also survives restarts: `main` calls `playbackAudioSession.load()` once at boot, which
reads `app_playback_volume` / `app_playback_muted` from the keychain, and `record()` — the single
place a user gesture updates the session — schedules a debounced write (250 ms, so dragging the
slider is one write, not dozens). Persistence is enabled only **after** the load completes, so a
gesture racing boot cannot overwrite the stored values with the in-memory defaults. Every player
open still applies the session (`applyTo`), so the restored mute/level is what the next session
actually sounds like.

**Android's native player takes part too.** Its Activity starts a fresh audio session, so Dart's
`open` payload carries `volume` (applied, 0 while muted), `muted` and `audibleVolume`; `MainActivity`
forwards them as `EXTRA_VOLUME`/`EXTRA_MUTED`/`EXTRA_AUDIBLE_VOLUME`, and `HdrPlayerActivity` seeds
`PlayerUiState.audibleVolume` from them. On close it reports the audible level (not 0 while muted)
plus `RESULT_MUTED`, which Dart feeds to `PlaybackAudioSession.recordReported`; unmuting therefore
restores the level the user had, not 100%. The level is never invented from the engine's 0 while
muted.

**Vertical swipes on the picture change two levels, one per side** (Android): volume on one half,
screen brightness on the other. Which half is which is the Settings tile "Volume and brightness
swipes" (`volumeSwipeOnLeft`, a device-wide preference pushed on `open`); the default is volume left,
and the pairing survives a restart because it describes the hand, not the catalogue.

Everything about the arithmetic is shared and pure (`SwipeLevel.apply`): up is more, a full picture
height sweeps the whole range, the same travel means the same change on a phone and on a big panel,
and an unmeasured viewport cannot return `NaN`. The gestures share the tap layer's conditions (no
PiP, no quick list), sit **ahead of** it in the modifier chain, and consume their movement: a tap
never reaches the drag slop, a drag never also toggles the chrome, and the chrome's own controls (the
volume slider included) still receive their own pointers because they are drawn above the layer.
**The side the finger starts on owns the whole gesture** (`SwipeSides.targetFor`), not where it
travels to: raising the volume cannot silently turn into raising the brightness as the finger
crosses the middle. **And the drag has to be clearly vertical** (`SwipeAxisRule`): a swipe counts
only when its vertical travel exceeds the touch slop *and* is at least 1.5× its horizontal travel —
the plain vertical-drag detector claimed the gesture (and consumed it) on any vertical drift, so a
horizontal swipe with a few pixels of wobble raised the volume. A drag that fails that rule is
never a level change: in live playback it goes to the previous-channel gesture below, and on a
route with no such gesture it stays unconsumed for the system's own edge gestures and the tap layer.

**A right-to-left swipe on the picture is the previous channel** (Android, live only). The phone's
control row has no "previous channel" control — its previous/next pair steps through the list, a
different move — so the gesture every touch screen teaches for "back" is the way back to the
channel that was playing before this one, the touch equivalent of a remote's Last channel key
(`SwipeZapRule`, `zap:prev`). It is claimed by the **same** axis decision as the levels, so one
drag never does two things, and it is acted on **on release** and only after
`PlayerDimens.SwipeMinTravel` (56 dp): a shaky swipe or a short flick changes nothing. The
opposite direction is deliberately nobody's gesture — Android's own edge-Back starts there, and a
second meaning would make one swipe do two actions. Like the level swipes it is independent of
`controlsVisible` (the chrome is usually down while zapping) and stands down for PiP, the quick list
and a pinned panel, which own the picture's gestures while they are up.

**A gesture that starts in the top 40 dp belongs to the system.** That strip is the notification
shade's pull area even while the status bar is hidden (immersive), and the window still delivers the
moves to the player: a shade pull opened the shade *and* changed the brightness underneath it. The
detector now returns before claiming anything when `awaitFirstDown` lands inside that strip, so the
shade opens alone. A fixed 40 dp rather than `WindowInsets.statusBars` on purpose — in immersive mode
the inset reports 0 while the gesture area is still reserved.

Volume writes through the same `onSetVolume` the slider uses, so the bar and the panel can never
disagree. Brightness writes `WindowManager.LayoutParams.screenBrightness` on the player's **own
window**: the system brightness and every other app keep the value the user set, and the override
dies with the Activity — a picture gesture must not change a device setting. Its first swipe starts
from the window's override if this session has one, else the system brightness, never from a fixed
50 %.

**Volume's swipe is a level control, never a mute.** Its range is one percent to full
(`SwipeLevel.VOLUME_MIN`) because this engine treats a zero volume *as* the muted state — a swipe to
the bottom would therefore mute the player, paint the mute glyph and leave the gesture looking like a
button press. The floor also makes the swipe reversible: from the bottom it always climbs back to
100 %, with no unmute step in between. Silence belongs to the mute button alone: it sets
`PlayerUiState.mutedByButton`, and only that flag makes the volume half inert (`state.muted` alone
would also match a `0` the engine produced on its own). **A mute restored from the previous session
counts as the button's** — the same flag is seeded when the session opens muted, which is what stops
the gesture's first pixel of travel from unmuting a player the user had deliberately silenced.
**Any level the user sets releases that claim**: the volume slider (or a hardware level change that
routes through `onSetVolume`) clears `mutedByButton` as it raises the level, because raising it is
itself an unmute — without that, unmuting with the slider left the swipe permanently inert, which is
exactly how "unmuted with the slider, swipe stops working" was reported. The mute button sets the
flag again on its own path, which writes the engine directly and never passes through the slider.
The
brightness half has no such rule; it floors at `SwipeLevel.BRIGHTNESS_MIN` (five percent) for the
other reason: a black screen cannot be swiped back by someone who cannot see the picture.

The feedback is one slim **vertical panel** (`LevelPanel`), filled from the bottom, with the
percentage above and the glyph below, drawn on the side that owns the level being changed (the
speaker for volume, the brightness glyph for light). It prints the swipe's range, so it never shows
the button's silence, and it is deliberately independent of `controlsVisible` — the gesture is used
with the chrome down — hiding on its own `LEVEL_PANEL_VISIBLE_MS` countdown keyed on the last change,
so a continuous swipe keeps it up and it leaves shortly after the finger does.

### Persisted media tab category

The last browsed category of each media tab is remembered per **source and kind**
(`app_media_category_<sourceId>_movie|series`), because category ids are provider-specific. The
`MediaTabController` reads it once on its first load — before fetching, so a refresh (manual or
scheduled) reloads the *selected* category instead of falling back to "All" — and writes it from
`setCategory` (including the `null` that the hidden-category fallback and Favorites reset use).
A keychain failure silently keeps "All". The category dropdown only receives a
`value` that is actually present in its `items`: a restored id arriving before the
category list (or one the provider has since dropped) is shown as "All" instead of
tripping `DropdownButton`'s "exactly one item with this value" assertion — the
transient red error screen on Live→Movies.

### Persisted live category

Live remembers its category too, per **source** (`app_live_category_<sourceId>`, `AppSettingsStore`)
— the ids are the provider's own, so one portal's group must never be restored inside another's
catalogue. `null` is "All channels" and deletes the row. The value is written by
`ChannelListScreen._selectCategory`, which is the single funnel every route uses: the sidebar's OK
row, a tap, the phone's dropdown, and a number jump that has to leave the current group. The
boot-time cache (`media_category_cache.dart`, filled by `preloadTabCategoryPrefs`) is what lets the
screen restore **synchronously** in `initState`: an awaited keychain read there would paint "All"
for a frame and then jump, and the sidebar cursor would start on the wrong row.

A stored id is only a candidate. After the catalogue loads, `_dropUnavailableLiveCategory` checks
it against what the UI actually offers — classes, plus the Favorites pseudo-categories — and drops
it back to "All channels" (and clears the stored value) when the provider renamed or removed the
group, or when the user disabled it in source settings. Without that, the launch would come up
filtered to nothing with no row to move off.

**Two ordering rules on a switch.**

- **The last-channel resume runs after the category is settled — and stays inside it.** The filter
  is applied in `initState`/on the restored id and validated before `_maybeResumeLastChannel`, so a
  stored channel this category lists is revealed *inside* it. A channel the restored filter does not
  draw is **not** a reason to re-range the tab: reaching it means switching to the group that draws
  it (usually "All channels"), which is what made the remembered category look like it had never
  been restored ("opens on my category, then drops to All a couple of seconds later"). The choice is
  the more deliberate state — a filter the user picked against a channel they happened to be on — so
  the resume is skipped there and the filter stands.
- **A switch keeps the selected channel when the new view still lists it.** A channel that appears
  in both views (listed in two groups, or seen through Favorites) keeps the cursor and its scroll
  position; `ChannelListScreen._selectCategory` keeps it by id, and the coordinator's
  `focusChannelsFromCategory` lands in this order — the carried channel, else the row this category
  was last left on (`_lastBrowsedByCategory`), else the top of the new list. A genuinely different
  list still starts at the first row, as before.

**"Play movies immediately"** (`app_movie_quick_play`, Settings) skips the movie details sheet:
`ChannelListScreen._openMedia` hands the catalogue row straight to `_playMedia`, which resolves
the stream itself and still honours the saved resume position. Series are unchanged (their sheet
is how a season/episode is chosen), and the setting is read at tap time so a change made in
Settings applies without recreating the screen.

### Player chrome preferences: the clock, the VOD time readout, and the channel name

Three **device-wide** preferences (Settings → "Clock in the player" / "Playback time in the player"
/ "Channel name in the player", `AppSettingsStore`, `lib/player/player_chrome_prefs.dart`) hide
chrome every surface already draws, so an absent key reads as **on** and only an explicit `false`
is ever written — the same no-surprise rule the tray toggles use. All three reach a session
synchronously from a notifier (`showPlayerClock` / `showPlaybackTimes` / `showChannelName`) rather
than through a listener: the only writer is Settings, and a player route cannot reach Settings, so
a listener could never fire. The clock and times arrive on the `open`/`setControlState` payload
natively (`showClock` / `showPlaybackTimes`) or from the notifier in the shared Flutter overlay,
and are constant for the life of the session. The channel name rides the same `setControlState`
push to the **Windows GDI overlay** (`showChannelName`), which draws it as the top-left HUD pill;
Android Compose, iOS and the Linux Lua OSD still have no persistent-HUD name element to put it on,
so there it remains a shared-overlay-only (and top-bar) affair.

**They gate two separable things.** The clock is one badge in the top bar; the playback readout is
the two texts either side of the VOD scrubber; the channel name is the top-bar title. `showPlaybackTimes`
hides the **labels only** — the scrubber stays draggable, so a user who wants a cleaner picture keeps
the ability to seek (the same split Android's `Scrubber`, the Windows GDI overlay and iOS's
`positionLabel`/`durationLabel` make). Live has no readout, so the key is inert there and can never
switch a scrubber *on*.

**The clock and readout do not disappear with the chrome.** When the chrome auto-hides, the shared
Flutter overlay draws a **persistent HUD** (`player_overlay.dart`'s `_persistentHud`): the clock
top-right, the VOD readout bottom-right, and the channel/title name top-left — the mirror of the
clock's corner, so the picture still says which channel is on during playback — in the same corners
the chrome uses, gated by the same three preferences and wrapped in `IgnorePointer` so a press in a
corner still reaches the tap-to-reveal layer. The name pill leads with the live channel's
**number** when the provider supplied one (`5 · Channel One`, the same identity run the zap banner's
channel row prints — `PlayerScreen` feeds it as `PlayerVideoSurface.channelNumber` from the zap
session's settled entry, so a zap re-renders the running number too; VOD/catch-up carries no number
and stays name-only). That is what keeps them readable *during playback*
instead of only while the mouse is moving. **Windows' GDI overlay now draws the same three-element
HUD** (`NativeHudShown` / `NativeHudClockRect` / `NativeHudTimeRect` / `NativeHudNameRect`): the
clock and VOD readout as before, plus the top-left name pill from `showChannelName` +
`NativeControlState.title` (the channel name on live, the title on VOD/catch-up), left-aligned with
the name's band capped at 60% of the width so it can never reach the clock. Its text is drawn with a
**symmetric inset** (`text + 2 × 9 px`, text rect inset by 9 each side), mirroring the Flutter pill's
`EdgeInsets.symmetric(horizontal: 8)` — drawing `DT_LEFT` against the pill itself put the whole
padding on the right, so the title sat flush against the rounded left corner ("text shifted left
inside the black box", reported). **Android Compose now
does the same** (`PersistentHud` draws the name pill from `PlayerUiState.showChannelName`, and the
top-bar title is gated on the same flag); iOS and the Linux Lua OSD still apply the preferences to
their chrome badge/readout only, so their persistent HUDs remain outstanding.
Pinned by `test/player_overlay_test.dart` and `test/player_chrome_prefs_test.dart`.

### Player controls: which buttons the chrome draws

**Settings → "Player controls"** opens a route of eleven toggles — the user's own
list, because a full overlay on a phone was reported as *too cluttered*:
**Previous / Next**, **Back / forward N s**, **Mute**, **Volume bar**,
**Channel list**, **TV guide**, **Favorite**, **Subtitles**, **Aspect ratio**,
**Picture in picture**, **Stream info** (`lib/player/player_controls_prefs.dart`).

**Every button's visibility lives on this one page.** The TV-guide button started
in 1.0.5 with a switch of its own in the general Settings list, which meant the
same row could be hidden in two different places; it is now `PlayerControl.guide`
and, like the rest, only exists where the surface draws it — Android's native
overlay. The 1.0.5 key (`app_show_player_guide`) is folded into the set on boot
and deleted, so a choice made there survives the upgrade instead of the button
quietly returning ([loadPlayerControlsPrefs]).

The **seek row prints the configured step** (`playerControlTitle`), not a fixed
"10 s": the buttons move by Settings → "VOD seek step" (5/10/15/30/60 s), and the
label said 10 s whatever that was set to.

The value is a set of **hidden** controls stored as a comma list of wire names
(`PlayerControl.storageName`) under one key, and **absence means everything is
shown** — an install that never opens the page draws exactly the chrome it
always has, and an unknown name written by a newer build is dropped rather than
resurrecting every control the user did turn off (`decode`). Play/pause has no
toggle: it is the one control whose absence would leave nothing to press, and it
holds the overlay's initial focus.

It reaches the surfaces the way the chrome preferences above do: the shared
Flutter overlay reads the notifier at build time (Settings is unreachable from a
player route), and Android receives one `hiddenControls` string on the `open`
Intent (`EXTRA_HIDDEN_CONTROLS`), parsed in `HdrPlayerActivity.onCreate` into
`PlayerUiState.showsPreviousNext` … `showsGuide`/`showsInfo`, which gate the
corresponding composables in `PlayerControls.kt`. Empty is the fail-open default,
so an older Dart build that sends nothing keeps today's chrome. A row whose
controls are all hidden is dropped with them — the portrait volume lane
disappears rather than leaving an empty strip. The **Windows GDI overlay** has no
open-time payload: `_presentationControlState` carries `hiddenControls` on every
`setControlState`, C++ parses it into `NativeControlState.hidden_controls`, and
`ComputeBottomLayout` / the paint, focus ring and hit-test paths gate the same
optional buttons (previous/next, seek, mute, volume, channel list, favorite,
subtitles, aspect, picture-in-picture, stream info) so a preview-less live open
(the EPG grid, last-channel recall) shows the same button set as the shared
Flutter overlay. The Player controls screen itself (`PlayerControlsScreen`) is
localized with the rest of Settings. Exiting the Windows native surface also
returns focus to the Flutter view, releases any capture held anywhere in the
native window's child chain and hides the native video surface, so
keyboard/mouse input does not stay on a native window. The runner applies
`setAlwaysOnTop` through a posted message rather than calling `SetWindowPos`
synchronously inside the platform-channel dispatch (a hung dump showed the UI
thread blocked in `NtUserSetWindowPos` there). The profile avatar is an
`IconButton` like the AppBar actions and opens its menu through the same
`showProfileMenu` path as the MENU/F10 shortcut (not `PopupMenuButton`'s cached
render-object positioner), with diagnostics logged for taps and menu open/close. The GDI
overlay also draws the two zapping toggles (shuffle / bolt) with the Flutter
bundle's own `MaterialIcons-Regular.otf` (loaded privately from
`data\flutter_assets\fonts`, falling back to Segoe MDL2 if absent) and the same
pressed/focus fills as `player_overlay.dart`, so the icons match the embedded
overlay's filled glyphs instead of MDL2's thin outlines. The native bottom bar
now uses the Flutter pointer metrics scaled by DPI (20 px side inset, 36 px top
/ 14 px bottom padding, 28 px identity row, 54 px programme strip with 14/12 px
fonts and a measured `HH:mm - HH:mm` range), and the cursor's `setZapBanner`
state is pushed when the native surface opens so the identity row is present
from the first frame. `DrawChannelIdentityRow` mirrors the Flutter
`Expanded`/`Flexible` split: the position counter and the red transient mode
message start around the middle of the bar, while the Random / auto-switch
status chip (shuffle marker, autorenew + countdown, drawn source-over so its
rounded corners stay clean over the bar) sits at the far right both with the
chrome hidden and while channel info is visible. Reconnecting is a centred chip
near the top rather than a badge in the top-right cluster. Ctrl+R / Ctrl+Z are
handled on the native surface (the Flutter shortcuts never see its keys), and
the overlay's back button resolves on mouse-up so closing the player does not
release a click onto the profile avatar underneath.

Pinned by `test/player_controls_prefs_test.dart` (encoding, unknown names,
publish-then-persist, the key cleared when everything is shown again).

### Double tap on the picture

**Left half goes back/previous, right half forward/next** — the halves are fixed,
only the *action* is a preference (Settings → "Double tap on the picture",
`lib/player/double_tap_action.dart`): **Previous / Next** (the default) or
**Seek**. **The preference is titles-only: live always steps the channel**,
whatever is stored — seeking a live stream is not a thing, and leaving the choice
in force there made a double tap do nothing at all once "Seek" was picked. On
titles, Previous/Next is the default because it is the only one of the two with
something to do on *every* stream, and it uses the same `zap:up`/`zap:down` the
transport buttons send, so VOD steps an episode or film and live steps a channel,
exactly as configured by `stepEnabled`. **Seek moves by the configured VOD seek step** (Settings → "VOD
seek step", 5–60 s), the same amount the ±`N` buttons beside the scrubber move —
so 15/30/60 s all move that far, and the Android buttons carry the same step
(`EXTRA_SEEK_STEP` → `PlayerUiState.seekStepSeconds`, and the glyph follows
Material's 5/10/30 set with the real number kept in the content description).
Seek is titles-only: live has no position to seek, so a double
tap there does nothing rather than something wrong.

The value rides the Android open Intent (`EXTRA_DOUBLE_TAP`,
`DoubleTapAction.fromWire`), and the tap layer answers it in
`PlayerControls.kt` — which is also why the single tap now waits out the
double-tap window before toggling the chrome; that is the standard cost of the
gesture, not a regression. The shared Flutter overlay does the same for **touch
only**, through `onDoubleTapDown` (the position) + `onDoubleTap` (the action).
**On Windows a double click keeps its old meaning — toggle fullscreen** — on
both surfaces (the Flutter overlay hands it to `onToggleFullscreen`). The
native video surface now answers it too: it is a child HWND covering the Flutter
view, so on VOD (which opens there) the gesture never reached the overlay and
only live — usually the embedded SDR preview — reacted, reported as "double
click does nothing in a film". `NativeVideoSurfaceWndProc` handles
`WM_LBUTTONDBLCLK` (the class carries `CS_DBLCLKS`) by posting the same
`fullscreen` command the GDI button sends; the mini-player is excluded, because
there a press picks the window up. Asked for
explicitly: the desktop gesture was in use, and the setting is a touch
gesture.

**A long press on the picture opens the TV guide.** The native tap layer listens for it
(`detectTapGestures(onLongPress = …)` in `PlayerControls.kt`) and the Flutter overlay's surface
gesture does the same — the gesture sits *behind* the control bars, so a control press can never
trigger it. A remote has no long tap, so its version is a **hold on OK with the chrome down** (the
root key handler resolves it on release; a short OK still reveals the bar). Because the guide is a
Flutter route and a television's player is a native Activity with a SurfaceView, the handover leaves
playback: `PlayerScreen._requestGuide` raises `requestPlayerGuide()` and pops, and the channel list
opens the grid with `initialChannelId` set to the channel that was playing.

**The Android overlay also draws a "TV guide" button** (right cluster, live only, calendar glyph) —
a gesture nobody discovers is not an entry point, and a phone has neither a MENU key nor key repeats.
It calls the same `onOpenGuide` handover. It is one of the **Player controls** toggles (Settings →
"Player controls" → **TV guide**, wire name `guide`, `PlayerUiState.showsGuide`), so every button's
visibility is set in the same place; the long press stays, so the guide is never lost by shortening
the row.

**Leaving the guide returns to the channel.** The guide is opened *from* playback by closing the
player, so backing out of the grid re-opens the channel the viewer was on — or the last channel they
started from the grid (`playedFromGuide ?? resumeChannelId` in `_openEpgGrid`). Without that they
landed on the channel list with the player gone.

**Picking a channel in the guide closes the guide.** The player used to be pushed on top of the grid,
so Back from the player dropped the viewer into the guide again instead of the channel list they came
from (reported). `onPlayChannel`/`onPlayArchive` pop the grid first and then start playback;
`leftViaPlayback` keeps the resume-on-exit above from starting the same channel twice. The zap range
handed to the player now carries the **guide's own category** (`_liveRangeIdentity`), so its quick
list is captioned with that category — and pre-selects it in categories mode — instead of saying
"All channels", which is what the player's channel-list button used to show after a guide handover.

**The handover closes the Activity first, then the Dart route.** `onOpenGuide` only tells Dart; Dart
raises the one-shot request and then asks the native side to `close`, which finishes the Activity —
the path Back takes — and `nativeClosed` pops the Dart route. The order is the whole fix: finishing
from the Compose callback raced the request (the list came back with no guide), and popping from Dart
while the Activity was still up left the player on screen with no Dart behind its buttons (every
control went dead).

Pinned by `test/double_tap_action_test.dart` (wire names, unknown value reads as
the default, the two-way cycle, persist/clear).

### The VOD seek step and the selectable progress bar

A fourth device-wide preference (Settings → "VOD seek step"; key `app_seek_step_seconds` in
`AppSettingsStore`, ladder in `lib/player/seek_step.dart`, `seekStepSeconds` notifier in
`lib/player/player_chrome_prefs.dart`) is the distance one Left/Right press, and one tap of the
`-N`/`+N` transport buttons, moves a VOD position. It is a habit, so it is global and keychain-persisted like
the chrome toggles — never `SourceConfig.settings`, which would ride the source row into the cloud
and hand a paired phone the television's step. The ladder is a fixed **5/10/15/30/60 s**
(`kSeekStepChoices`), default **10** (`kDefaultSeekStepSeconds`, the hardcoded step this replaced);
the Settings tile **cycles** it (one D-pad stop, no number entry), and the store writes only a
non-default, so an install that never opens Settings seeks exactly as it did before. A stored value
outside the ladder reads as the default (`normalizeSeekStep`) — a value this build does not know is
one a *newer* build wrote, and guessing at it would seek somewhere the user never asked for.

**The bar becomes a focus stop only where there is a focus ring.** On the shared Flutter overlay
(Windows SDR, Linux) the arrows already seeked directly, so this change only makes that step
configurable — the `-N`/`+N` buttons and their tooltips/semantics read `seekStepSeconds` (the
Material `replay_N`/`forward_N` glyph exists for 5/10/30 only, so 15 and 60 fall back to the plain
arrow while the tooltip still prints the exact number). On the **Windows GDI overlay** the arrows
walked the control row and the scrubber was unreachable from the remote, so the seek step rides
with a structural change (below). **Android now matches for the scrubber.** Its `SlimSlider` is two postures on
purpose: the **scrubber** (`chip = false`) sits alone on its row, so Left/Right is the seek gesture
outright — no mode, and Up/Down leaves the row, exactly like the GDI overlay. The **volume slider**
(`chip = true`) lives *inside* the transport row between buttons, so leaving the arrows as "change
the volume" trapped the cursor: there was no way to reach the neighbouring button. It keeps the
original posture — arrows traverse, OK enters adjust mode (the chip lights), Left/Right step the
level, OK/Back leaves. Touch keeps drag + tap-to-seek on both. iOS and Linux are untouched.

**Windows' GDI overlay is now a three-row focus model** (`flutter_window.cpp`). `NativeFocusItem`
gained `kScrubber`; `FocusRowOf` puts Back on row 0, the scrubber on row 1 (VOD only), and the
transport/utility row on row 2. Up/Down step one row at a time (transport → scrubber → Back and
back), and Left/Right **on the scrubber seek** — the seek gesture itself, not a focus move, routed
through the ordinary `seekBack`/`seekForward` command path so the step is resolved Dart-side from
the same setting that labels the buttons. Everywhere else Left/Right behave as before: they walk
the row you are on, and from Back (a one-item row) they step off into the transport row. OK on the
scrubber is a deliberate no-op (`CommandForFocusedItem` → `show`). A focused scrubber draws the
ordinary focus fill (`RGB(38, 34, 78)`) as a rounded rect around the whole track, because the 6 px
bar alone does not read as a focus stop. `seek_step_seconds` (default 10, clamped to ≥1) ridesevery `setControlState` and labels/steps the `-N`/`+N` buttons; the `-10`/`+10` string literals are
gone. Live has no scrubber, so row 1 is simply absent there and Up/Down step Back ↔ transport
exactly as the old two-row form did.

**An arrow press reveals the chrome and acts on that same press — it does not reveal *instead of*
acting.** So with the chrome hidden, Left/Right on VOD both brings the bars back and seeks by the
step in one keystroke, exactly as they already moved focus in one keystroke before this feature
(and as the shared Flutter overlay's `CallbackShortcuts` do — `_handlePlaybackInput()` reveals,
then `_seekBy` runs). Only OK/Enter has the first-press-reveals-only rule (`is_activate &&
!was_controls_visible`), because a bare confirm on a half-remembered screen should not also fire
the focused control; a directional press has no such hazard and stopping the seek for one press
would read as a dropped key. Decided deliberately, not an oversight.

### The VOD description block (Windows GDI first)

A VOD/catch-up title's synopsis is drawn in the **top bar of the chrome, under the title**, and only
while the chrome is up (a mouse move / tap reveals it) — live never shows one, and a title with no
synopsis keeps the bar it always had. **Windows only for now** (`windows/runner/flutter_window.cpp`),
the surface VOD plays on there; the Android/iOS/Linux overlays and the shared Flutter
`EmbeddedPlayerControls` do not draw it yet, so this is a known partial-parity gap rather than a
missing path.

Native side: `NativeControlState.description` rides every `setControlState` push (empty clears it,
like the EPG fields). `ShowsDescription()` (`!is_live && !description.empty`) is the single gate the
whole feature hangs off — `TopControlsHeight()` returns `kNativeTopControlsHeight + (ShowsDescription
? kNativeDescriptionBlockHeight : 0)`, and `TopControlsRect`, the window region, the info-panel top
offset, the paint and hit-test all read it through that one function, so a bar that grows for a
synopsis is clipped and hit-tested correctly. **The title, back button and badges stay anchored to
the ordinary 64 px band** (`top_cy` is `NativeScale(kNativeTopControlsHeight)/2`, not the grown
rect's centre), so nothing above the block moves. Its scrim is `kTopScrimWithDescription`
(`{0,0xB3},{0.72,0xB3},{1,0}` over the taller bar) — solid through the title and most of the block,
fading over the last third so the bottom edge stays as soft as the ordinary bar's. The text is
wrapped to `kNativeDescriptionMaxLines` (2) by `DrawWrappedTextEllipsized`: GDI's `DT_END_ELLIPSIS`
only truncates one line, so the fit is a binary search for the longest prefix that still measures
within two lines once an ellipsis is appended (`DT_CALCRECT | DT_WORDBREAK`). `UpdateNativeControlState`
marks the region dirty when `TopControlsHeight()` changes, the same way it already did for the
bottom bar's EPG height.

Dart side: `PlayerScreen` carries `description` (launch item, for the oldest callers), `mediaItem`
and `describe` (a `Future<String?> Function(MediaItem)`). `_vodDescription` prefers the **current**
VOD item's own description (the stepped-to sibling once a previous/next or auto-advance moves
`_vodIndex`), then the launch item's, then a result fetched on demand and cached by item id. The
current item is the session's row — for a launched title that is the opened item itself, because the
app writes the fetched details back into the grid snapshot before the session is built, so only a
stepped-to sibling ever needs the on-demand lookup.
**The on-demand lookup is the part that makes a step work.** A catalogue listing frequently carries
no plot at all — an Xtream `get_vod_streams` row has none, and a Stalker item's `descr` is often
blank — so a title the user launched (whose details the app fetched when the card was opened) can
show a synopsis while the sibling the player steps to does not. `LibraryRepository.describeMedia`
closes that gap with three sources, cheapest first: the item's own description; the **cached**
external metadata (`_applyExternalMetadata` reads `external_metadata` before ever searching the
network, so a repeat step is free and a genuine miss costs the one lookup auto-enrichment would
have done); and finally the provider's own `mediaDetails` (`get_vod_info` / Stalker details) —
which is where a provider with **no metadata key configured** keeps the only synopsis it has, and
the case the first cut missed. The last source is a provider call, so it only runs for the
catalogue-row kinds (`movie`/`series`) whose plot lives there, and never once a cheaper source has
answered. `_ensureVodDescription()` runs once per item id from `_open` and
`_reopenOnCurrentSurface`, never blocks playback, and re-pushes the control state when the answer
lands. Pinned by the `describeMedia` group in `test/library_repository_enrich_test.dart`.

### The Windows native loading indicator

While the stream is opening/buffering and has produced no picture, the **Windows native surface draws
a centred "Loading…" pill** (`NativeLoadingRect` / `PaintNativeLoading`,
`windows/runner/flutter_window.cpp`). It has to be native: the video is a child HWND sitting **above**
the Flutter view, so a Flutter spinner (or the Flutter VOD error overlay) is invisible on this
surface — the reported symptom was a plain black screen with no progress while a slow provider
answered. `PlayerScreen` pushes `loading` on every `setControlState` as
`_buffering && !_reconnecting && _error == null` (a reconnect has its own badge; a known error is not
"loading"), and the buffer's change now triggers a control-state push (position ticks don't run while
buffering). The pill is a region band of its own — the overlay's region is otherwise the bars — so
`UpdateNativeControlState` marks the region dirty when the flag flips, and the overlay window stays
up while loading even with the chrome hidden. It covers VOD and a live stream's first frames alike.

**The same surface owns the VOD error, because nothing else can show it.** A failed open mirrors
`_error` to the overlay (`error` on `setControlState`, redacted at the source — media_kit's text
embeds the stream URL, whose path carries provider credentials) and the overlay draws a centred
panel: **"Playback error"**, up to three wrapped lines of the message, and **Ignore / Retry** buttons
(`NativeErrorRect` / `NativeErrorRetryRect` / `NativeErrorIgnoreRect` / `PaintNativeError`). Retry is a
real hit target
(`NativeControlCommandFromPoint` returns `retry`, which Dart maps to `_open()` — the same re-open the
Flutter overlay's Retry performs) and the panel also takes **OK/Enter/Space** so a remote can recover;
Back still exits. It is a region band like the loading pill, the overlay stays up while it is shown,
and — unlike the loading pill, which is decoration — the overlay drops `WS_EX_TRANSPARENT` so the
button is clickable even with the chrome hidden. The Flutter `PlayerErrorOverlay` remains the
surface for the embedded paths.

**Ignore is the third answer, and it is VOD-only.** A title that 404s on this device is not one the
user wants offered again, but it is also not "watched": a failed open is usually this device's route
to the provider, so the fact must not ride the profile to every other device. `ignored_media`
(schema v19, local-only, never in the watch outbox) records it; the card then draws like a finished
one, the "unwatched" filter and "jump to first unwatched" skip it, and both auto-advance and the
Next button step over it (`fullyWatched: watched || ignored` in the policy call). A successful
playback clears the mark again (`savePlaybackPosition`), so a transient network failure does not hide
a title forever. Pressing Ignore steps to the next playable sibling through the same resolve-first
walk, and closes the player when nothing follows — leaving the same error on screen for a title
already marked would be a dead end. Live has no such button: there is no "watched" notion and no
sibling to step to.

### The clock badge's regional format

The dated clock badge follows the **user's Windows regional settings** rather than a hard-coded
English shape. On Windows with a Russian desktop it reads `пятница, 6 октября 2026 г. · 12:34`: the
OS **long date** (`LOCALE_SLONGDATE`) plus its **short time** (`LOCALE_SSHORTTIME`), joined by the
same middle dot the badge has always used. Nothing resolved ⇒ the hand-rolled English
`Sat 8 Aug · 16:02` it showed before.

This has to be one value for **two surfaces on one machine** — the native Windows GDI overlay and
the shared Flutter overlay (Windows SDR preview→fullscreen; Linux embedded) — because a stream's
dynamic range picks which one draws, and the same user must not see two different clocks. So both
read the same source:

- **Native** (`windows/runner/flutter_window.cpp`): `LongDateNow`/`ShortTimeNow` format the user's
  `LOCALE_SLONGDATE`/`LOCALE_SSHORTTIME` pictures through `GetDateFormatEx`/`GetTimeFormatEx`; the
  GDI badge (`FormatClock`) joins them with the middle dot, and `ClockFormatMap` (the `iptvs/clock`
  answer) sends the **same long-date string** plus the short-time *picture* and the AM/PM
  designators. This replaced a C-locale `wcsftime("%a %#d %b · %H:%M")`, which was English
  regardless of the desktop. The same map also carries the `LOCALE_SSHORTDATE` **picture**
  (`shortDate`) with no date applied — the badge has no use for it, but `formatReleaseDate`
  (`lib/sources/release_date.dart`) applies it to VOD release dates (see "VOD/series card shape").
- **Dart** (`lib/player/clock_format.dart`): `detectClockFormat()` — fired unawaited from `main()`
  on Windows — asks `iptvs/clock`'s `locale` once and stores a `ClockFormat`, which
  `playerClockLabel` (`player_overlay.dart`) renders.

**The date is a string NLS already formatted, not a picture Dart rebuilds — and that is the point.**
NLS inflects a month that sits next to a day number, so the mask `d MMMM yyyy 'г.'` yields the
genitive **"6 октября 2026 г."**. Rebuilding the date from month-name constants printed the
standalone nominative **"6 октябрь 2026 г."** instead (`LOCALE_SMONTHNAME10` is "Октябрь"; a lone
`MMMM` picture is treated as standalone too and returns the same nominative) — so the names never
cross the channel; the finished date does.

Only the **time** travels as a picture, because it ticks: `ClockFormat.format` renders it locally
each minute with a deliberately tiny scanner (`h`/`H`/`m`/`s`/`t` runs, quoted literals, `\`
escapes; an unmodelled token is copied verbatim rather than guessed at). Because that date string is
only good for the day it was fetched, `refreshClockFormatIfStale` re-asks when the local day rolls
over — the shared overlay calls it from its 30 s clock tick, so a session left running across
midnight does not keep printing yesterday. A blank or missing pattern is rejected whole
(`ClockFormat.fromMap` returns null) so the English fallback stays in charge — fail closed.
Pinned by `test/clock_format_test.dart`.

**Outstanding:** the Android Compose, iOS and Linux Lua overlays still print their own clock; only
the Windows pair reads the regional format so far.

### Lazy catalogue reads (the VOD tab)

The VOD tab does **not** load the catalogue into memory. `LibraryRepository.loadMedia` reads the
first window (`kMediaWindow` = 240 rows) and reports `itemsTotal`; `loadMoreMedia` reads the next
window from the cache (`offset` = what the controller already holds) and the controller **appends**
it. On a real phone this was not an optimisation: one query for a 29k-item catalogue encoded 162 MB
into a single platform-channel message and the process died inside `StandardMessageCodec`
(`OutOfMemoryError`, "the app vanished on the VOD tab with All categories"), which is why the fix is
a paged read and not a bigger heap.

**The order is SQL's, not Dart's**, and that is the load-bearing part: `sortedMedia` over the loaded
window would order each page separately. `MediaOrder` (the data-layer twin of the screen's
`MediaSort`) is applied in `readMediaItemsPage`'s `ORDER BY`, and the release modes need
`media_items.sort_date` — `year` carries the provider's own format (`2026-09-29`, `29.09.2026`,
`2026`), which no query can compare chronologically. `sort_date` is written at ingest from
`releaseSortKey`, `0` for a row with no usable date, and backfilled for pre-v17 rows by
`backfillMediaSortDates` (from `main`, unawaited, bounded batches, resumable). Undated rows sort
last **in both directions**, like the Dart comparator documents — a row with no date is neither the
oldest nor the newest, so flipping the control must not move it to the other end.

Two consequences worth knowing. A **sort change reloads the first window** (`setSort`) because the
loaded page is no longer the head of the new order. And a season/episode list (`parentId != null`)
still reads in full: those are bounded by construction, and the lazy path is for the catalogue.

**A full refresh invalidates every per-category cache.** Each category keeps its own
`media_page_state` row and `loadMedia` treats that row as "the cache answers for this category", so a
category kept serving the list from before the refresh and the provider's new titles appeared only
after that category's own refresh. `replaceMediaLibrary` now deletes those rows (top-level only —
season/episode states are other `ContentKind`s) whenever it replaces the whole catalogue, and the
next visit re-reads the category from the already-refreshed provider. `media_sync` is likewise
written **only** by an unfiltered replace: it describes the whole kind, and a category load used to
stamp it with its own page counts (a 2104-page catalogue reported `424/424` after one category).

**Categories load before the catalogue on a cold tab.** A provider's category
endpoint (`get_vod_categories` / `get_series_categories`, Stalker
`get_categories`) is cheap, while the "All" view historically downloaded the
whole catalogue before the picker was populated. `LibraryRepository.loadMedia`
now accepts `categoriesOnly: true`: on a cache miss it fetches and stores just
the category list (`replaceMediaCategories`, also persisted by category-scoped
loads) and returns a snapshot with categories and no items.
`MediaTabController.load` asks for that on a cold unfiltered tab, publishes
`awaitingCategory` (the view shows "Choose a category to load movies/series"),
and then `setCategory(id)` fetches only that category's items (Xtream's
`get_vod_streams?category_id=…`). A cached catalogue still returns its items
immediately; an explicit "All categories" choice (`_explicitAll`) or a source
with no categories falls through to the normal full/item fetch.

**The cached catalogue ages, and a VOD tab now acts on it.** `loadMedia` serves any existing
`media_sync` row regardless of its age, and the screen's scheduled refresh (`_maybeAutoRefresh`) only
forces tabs that were already open when it ran — checked immediately after the live load, so normally
not the VOD tab. A tab therefore kept its first-visit catalogue until the user pressed Reload. Each
tab now carries its source's `SourceRefreshInterval` and, when the snapshot it just painted came from
the cache with `synced_at` older than that interval, runs **one silent `forceRefresh: true`** load
(cached grid stays on screen; the new catalogue replaces it when it lands). One attempt per tab per
screen, logged as `media refresh check kind=… interval=… last=… due=…`, so a failure cannot loop.

### Paging the media grid

`ChannelListScreen._maybeAutoLoadMedia` listens to each media tab's
`scrollController`. On touch and desktop the **loaded window is the list**: the
screen passes `kAllMediaPages`, so there is no screen-shaped display window to
reveal, and the next window/provider page is fetched when the user gets within
400 px of its **real** end. Fetching (and revealing a page) on every scroll
event was the failure: the user hit the bottom, the next window appeared behind
the display window they had already reached, and only a nudge up-and-down gave
the scroll listener another event — the "it stops at 240 until you roll back"
report. Now one fetch happens per ~240 rows consumed, and the list keeps
scrolling without the nudge. (The older bug was the mirror image: the touch path
asked only `hasMore`, the provider page, so the default sorted order — which has
already fetched every page — never asked for its next **cached** window at all.)
A 500 ms per-tab cooldown still keeps one flick from firing several fetches, and
`shownCountFloor`/`mediaSnapshotHasMore` stop it when nothing is left.

A **television** is the one place that keeps the screen-sized display window
(`_mediaDisplayPages`), because its paging gesture is the D-pad, not a scroll.

**A television pages with Down on the last row.** `MediaTabView.downPagerFor`
attaches a key handler to the cards of the window's last row: ArrowDown there
calls `onLoadMore()` (which reveals the next screenful and, for a provider-paged
tab, fetches it) and then moves the cursor with
`FocusNode.focusInDirection(TraversalDirection.down)` after the rebuild, so it
lands on the nearest card below — **the same column**, one row down. Every other
row returns `KeyEventResult.ignored`, so Down keeps its ordinary traversal.

There is **no "Next page" card/button** any more. It used to take the last cell
of each page, which on a TV meant walking to the bottom-right corner, being
pulled back up by the rows it revealed, and walking down again for the next page.
The tail of the window is now a non-focusable progress note while a page is in
flight (`_MediaLoadingTail`), and `pageLimit` is simply `firstScreen +
(displayPages - 1) * screen`.

**A window shorter than the viewport needs a second trigger.** With no scrollable
range there is no scroll event, so the loader never runs and the tab dead-ends on
whatever page 1 drew. The view therefore reports what it actually drew (`onShown` →
`_onMediaWindowShown`), and that report re-runs the loader **without** the 500 ms
cooldown (`fill: true`). On touch/desktop, where the whole loaded window is
visible, this only matters for a provider page shorter than the viewport: the
report asks for the next page until the content overflows or the catalogue ends,
and stops on the same `extentAfter > 400` / `shownCountFloor` guards. On a
television the fill path is off (the D-pad owns paging).

The geometry that made this visible: a 384x763 phone whose VOD body is 432 px with
the Continue-watching rail taking 270 of them, where a shortened page 1 revealed
**one** card (`shownLimit=1 visible=6022`). One card does not fill 432 px and
nothing scrolled, so the catalogue was unreachable. Page 1 now uses
`firstScreen`, i.e. what actually fits below the rail; the old subtraction only
ever existed to leave a cell for the paging card.

**A pending "jump to the first unwatched" is the only focus candidate.** `MediaTabView` hands
`autofocus` to **at most one** card, and while a `jumpTargetId` is pending that card is the target —
the jump's own widget (`_MediaJumpTargetScroll`) scrolls to it and calls `requestFocus`, so letting
the last-played tile autofocus as well gave the tab two requesters in one frame and, after "hide
watched" narrowed the grid and a jump re-windowed it, more than one tile kept the accent ring. The
rail does not take focus either while a jump is pending. `FocusableCard` now paints its ring from
its node's **current** `hasFocus` rather than from the last `onFocusChange` event, so a card whose
node was re-parented by a list rebuild can never keep a ring it no longer owns.

### VOD/series card shape

The media grid's cards are **portrait (2:3) or landscape (16:9)**, one global
device preference (`VodCardOrientation`, `lib/data/vod_card_orientation.dart`,
`AppSettingsStore`, toggled in Settings — tile cycles, trailing label prints the
current shape). A device preference rather than a per-source one because it is how
*this screen* draws artwork, and portrait is the default so nothing has to be
written for the overwhelmingly common case: `storageValue` for portrait is null,
`AppSettingsStore` therefore never stores it, and `parse` maps anything unknown to
portrait — a key written by a **newer** build must not fail the grid on an older
one.

The whole setting is **one number in one place**: `MediaGridMetrics.posterAspectRatio`
was a `static const`, and is now an instance field set by `MediaGridMetrics.forSize`'s
`orientation` argument — which **defaults to portrait**, deliberately, because the
column ladder and every pinned metric below it were established against 2:3 and a
silent default flip would change the grid on every untouched install. `childAspectRatio`
already derived the cell height from that ratio and a fixed `textBudget`, so the
landscape cell is just a shorter cell; nothing else in the layout moves.

Three consequences worth stating because they are decisions, not accidents:

- **The column ladder is unchanged** (`MediaGridMetrics.forSize`'s columns come from
  `kMediaPosterTargetWidth`, a width-only rule). Changing tile *width* along with the
  shape would re-decode every poster in the catalogue — `memCacheWidth` is part of the
  image cache key (CLAUDE.md, `lib/widgets/image_utils.dart`) — for a preference that
  only claims to change height. Pinned: the ladder is asserted identical in both shapes.
- **The grid listens to the preference; it does not read it once.** The tile is toggled
  from the Settings route pushed *over* the media tab, so nothing in the media tab
  rebuilds on its own and a plain read would leave the cards in the old shape until
  some unrelated rebuild came along. `ListenableBuilder` on `vodCardOrientation` wraps
  the `SliverGrid` and, separately, each list row's thumbnail (see the last bullet) —
  the Continue-watching rail is not a card and keeps its own shape.
- **The rail stays 16:9 in both modes; the narrow list thumbnail follows the shape, in width only.**
  The rail's thumbnails are video-frame screenshots and backdrop stills — already landscape
  by nature, and cropping them into a portrait box is what it was fixed for — so they stay.
  The list row is what the setting could not reach: a phone never gets the grid (it needs a
  ≥600 × 500 dp window), so a handset draws rows instead, and a preference that changed
  nothing there reads as a broken setting. Its **height stays 84** (the paging math counts
  rows by `rowExtent = 84 + 24`) and only the width follows the ratio — ~56 px in portrait,
  ~149 px in landscape — so the 16:9 thumb widens instead of collapsing to the 33 px it
  would be with the old fixed 58 px width. It listens to `vodCardOrientation` for the same
  reason the grid does.

Pinned by `test/vod_card_orientation_test.dart` (encoding, fail-closed `parse`,
publish-then-persist, and the notifier surviving a simulated reboot) and, in
`test/media_grid_metrics_test.dart`, the shape group; the **overflow** sweep in
`test/layout_overflow_test.dart` runs in both shapes, because a 16:9 band changes the
height budget's *shape* and that file is the only one in the suite with real font
metrics.

**The date a card prints is the OS's short date, not the provider's shape.** The panel writes
`MediaItem.year` as it likes (`2026-09-29`, `29.09.2026`, a bare `2026`); the grid card, the narrow
list row and the details sheet all page it through the short-date picture the OS resolved —
`LOCALE_SSHORTDATE` on Windows, e.g. `dd.MM.yyyy` on a Russian desktop and `M/d/yyyy` on an
American one. `formatReleaseDate` (`lib/sources/release_date.dart`) applies that picture over the
**same parse** `releaseSortKey` uses, so display and ordering never disagree on a date's shape. A
bare year needs no reformatting, and an unparseable string or an out-of-range month/day is left
verbatim, never blanked; with no picture resolved (any non-Windows surface) the raw string is
unchanged, which is the shipped behaviour. The picture rides the `iptvs/clock` answer (see "The
clock badge's regional format"), so the card and the player read one locale. Pinned by
`test/release_date_format_test.dart` and the `shortDate` group in `test/clock_format_test.dart`.

### The card's watched-progress bar

A movie card that has been started and not finished carries a **4 px green bar across
the bottom of its poster** (`AppColors.success`), inset 12 px on the narrow-layout list
row and flush on the grid tile. One widget, `WatchProgressBar` in
`lib/screens/media_tab_view.dart`, draws both it and the rail's bar — the rail switched
from the accent colour to the same green so the two surfaces answer "how far in am I"
with one colour.

**It is drawn inside the poster's `Stack`, which is the whole reason the cell geometry
does not move.** A bar below the poster would have to come out of `textBudget` (or push
`childAspectRatio`), so the shape, the text budget and the image cache key would all
follow a progress value that changes while you scroll. As a `Positioned` child over an
unchanged `BoxFit.cover` poster it costs nothing. `test/media_progress_bar_test.dart`
asserts a card's size is identical with and without its bar.

**The fractions come from `playback_positions`, and the finished card's *full* bar comes
from a separate `watched_media` table — the two states never share a row.** The partial bar
is one fraction per remaining row (`position_ms / duration_ms`, clamped, `duration_ms > 0`),
and **every row in that table is unfinished by construction**: `savePlaybackPosition`
deletes the row at `kFinishedFraction` (95%) and ignores anything under 10 s. So an
in-progress title draws its real fraction, and a finished title has *no* position row —
but "watched to the end" is a fact of its own, kept in
`AppDatabase.watched_media` (keyed `(source_id, kind, item_id)`, outside
`_createMediaTables` so the v15 upgrade covers every path). The completion branch of
`savePlaybackPosition` writes that mark and clears the resume row; a **new in-progress
session clears it** the other way, so a film you re-open is *in progress* again — the card
always shows the title's current state, never "done and then half-watched". A sub-10 s
write touches neither table, so it cannot un-watch a finished film it was a stray report
about. `MediaTabController._loadResumeProgress` merges the watched ids into the grid map as
`1.0`, and `WatchProgressBar(value: 1.0)` is just a full bar — the finished card keeps the
bar rather than losing its indication, which is the point (the original report: "no bar at
the end of a film"). Both writes funnel through `savePlaybackPosition` (`_persistPlaybackPosition`
and the Android/iOS `nativeClosed` relay), so there is exactly one place the fact is decided.

**The bars must be re-read even when the rail is empty.** `loadContinueWatching`'s
empty-`playback_positions` early return used to clear `resumeProgress` *and* skip
`_loadResumeProgress` — but a finished title has **no** position row, so that erased every watched
bar the moment the last in-progress title ended (the reported case: an auto-advance finished a film
while its next-title fetch failed, so nothing new started) and the bars only came back once some
other title was played. That branch now clears the **rail only** and still runs the progress read,
which merges the `watched_media` marks.

**Movie tab only, and that is a property of the data rather than a shortcut.** On the
movie tab a row's `itemId` *is* the movie the card shows, so the map answers the grid's
ids exactly. On the series tab the rows are **episodes** while the grid lists **series**,
and nothing joins them — a series has no position of its own. The bar there would have to
be an invented aggregate ("the average of your started episodes" reads as "half the show
done" when you have watched one of twenty-four), so the series grid deliberately has no
bar and the episodes you are actually in stay in the rail, which leads with the series
name. `MediaTabController._loadResumeProgress` therefore returns an empty map for
anything that is not the movie tab, rather than an always-populated map that could never
match a card — a map that looks like the feature working there invites someone to "fix"
it with exactly that aggregate.

**The read happens *after* the rail publishes, and that ordering is load-bearing.**
`load()` calls `loadContinueWatching()` unawaited on every load, so putting the progress
query *before* the rail adds a round trip to the path the user sees first on a return
from the player — and it did: with the read up front, `test/media_tab_controller_test.dart`
went flaky in exactly the generation/ordering tests, which gate on a single
`Future.delayed(Duration.zero)` flush (`_flush`) and assert the exact state after it. Two
different tests failed on one run and one on the next. The rail keeps the await depth it
always had; the map arrives on the next tick as an **additive** publish guarded by
`mapEquals`, so an unchanged fraction costs no notification. `_set` itself does not
compare — it notifies unconditionally — so that guard is load-bearing too.

The read **fails soft**, separately and after the rail is already published: a missing bar
is a card with no progress line, which is exactly what it looked like before this existed,
whereas letting it throw would take the rail down with it (same unawaited call from
`load`).

Pinned by the `card progress` group in `test/media_tab_controller_test.dart` (publish,
early-return clear, a **finished `m3` arriving as `1.0` in the grid map while it leaves the
rail**, Remove dropping the bar in memory and the row on disk, and the series tab
publishing nothing while the row is still readable), the DB group in
`test/persistence_test.dart` (the `watched marks` group: finish → mark + no row,
re-open → un-watch, sub-10 s touches neither, and the stable-identity migration moving a
watched mark with its source), and `test/media_progress_bar_test.dart` (including a
`resumeProgress: {'m0': 1.0}` full bar).

## Linux

**The embedded `media_kit`/libmpv surface is the default Linux fullscreen path;
the standalone native mpv window is used only for HDR streams on Wayland.**
This mirrors Android's "default engine, escalate only when the stream needs it".
The native path (`LinuxNativeSession`, a standalone mpv process found on the
host, not bundled — see "Host mpv discovery + version gate" below — over a
private Unix JSON-IPC socket, `vo=gpu-next` + compositor colour-space
signalling) is a *separate OS process*: it can never adopt a running preview
engine, so every entry/exit costs a fresh Stalker `create_link` + stream
reopen (a visible black beat). That cost only earns itself for **real HDR
output**, which on Linux exists **only on Wayland** — X11 has no HDR output
path at all (X11 playback is always tone-mapped SDR), and for SDR the native
window renders nothing the seamless embedded path can't. So:

| Backend | Stream | Fullscreen path |
| --- | --- | --- |
| X11 | any | **embedded** (native buys nothing — no HDR output) |
| Wayland | SDR | **embedded**, seamless engine adoption (both directions instant, one provider connection) |
| Wayland | HDR (source gamma PQ/HLG/DV) | **native mpv** — the fresh-resolve handoff is the honest cost of real HDR passthrough |

The policy predicate is `LinuxNativeSession.nativeLikelyAvailable()` (cached),
now **Wayland-gated**: it runs the executable/overlay-script detection and mpv
version gate *and* requires a Wayland session, so it returns false on X11.
`LinuxNativeSession.start()` itself is left backend-agnostic (it still launches
on X11 if called explicitly) — the Wayland restriction is a *policy* choice in
`nativeLikelyAvailable`, not a capability of the session.

When the native path launches it stays pinned to `x11egl` on X11 (the flag is
irrelevant there now, since the policy never uses X11 native — but `start()`
keeps it for the force-native case); on Wayland the `--gpu-context` flag is
omitted so mpv chooses its own context (0.41+ prefers the Vulkan `waylandvk`
context over EGL — a more-tested HDR path than forcing one).
`linux/mpv/iptvs_overlay.lua` renders the app-specific controls inside mpv's
own GPU/OSD surface, so the title, EPG, badges, favourite, seek/live controls,
audio/subtitle/speed/aspect actions, stream information and fullscreen behavior
remain available without placing a second compositor window above HDR video.

**Preview→fullscreen handoff (HDR-escalation only).** Because the native mpv
process can never adopt a running preview engine (unlike Android's shared
ExoPlayer engine or the Windows/embedded media_kit hot-swap), it's chosen only
for a Wayland HDR stream per the table above. There are **two decision points**:

- *Ahead of time, from a same-channel preview.* `channel_list_screen.dart`'s
  `_openLivePlayer` reads the preview engine's current colorimetry
  (`_preview.player.state.videoParams`, guarded on `hasEmbeddedPlayer`) through
  the pure `isHdrColorimetry` helper. Native availability discovery can spawn
  an external mpv version check on its first call, so
  `shouldProbeLinuxNativeForHandoff` permits it only for an adoptable
  same-channel HDR preview; SDR previews, direct opens, zaps, and EPG-grid
  opens never pay that pre-route cost. When a probe is needed, preview state is
  read again after the await before the final `decideFullscreenHandoff`
  decision (`lib/screens/channel_list_screen.dart`, pinned by
  `test/fullscreen_handoff_test.dart`). Every downstream boolean (`existingPlayer` gating,
  pause/stop/restore-mute behavior) derives from the returned enum via the
  `FullscreenHandoffDerived` getters — never from stale pre-await values. On Linux, only
  **Wayland + HDR** yields `FullscreenHandoff.stopResolveFresh`; SDR and X11
  yield `adoptEmbedded` (seamless media_kit adoption — the preview `Player` is
  handed to `PlayerScreen` and kept playing, one provider connection). For
  `stopResolveFresh` the preview is **stopped outright, not paused** (a paused
  media_kit engine still holds its provider connection open, and a real Stalker
  portal kills one side of the resulting double connection, with preview and
  native fighting in a `create_link` storm) and the channel is **re-resolved
  fresh** (the preview's already-resolved stream carries a spent single-use
  Stalker `play_token`). `PlayerScreen` is then pushed with **no adopted
  engine** (`existingPlayer`/`existingController` null) and `preferLinuxNative:
  true`, so `_open` goes straight to `_startLinuxNativeSession` with the fresh
  stream. On return — route didn't hot-swap, screen still mounted — the preview
  is restarted on the same channel (`_preview.start(channel, muted:
  previewWasMuted)`); the `adoptEmbedded` return instead resumes the still-live
  adopted engine (`_preview.play()`), and a different-channel stop stays
  not-restarted.

- *At play time, with no preview knowledge* (zap, EPG-grid play, VOD, narrow
  layout — anything that reaches `PlayerScreen` with `preferLinuxNative: false`).
  These **open embedded first**, then escalate **once** if the embedded player
  reports a PQ/HLG source on Wayland: `PlayerScreen._maybeEscalateLinuxNative`
  (off the `videoParams` stream) re-resolves fresh (`resolveAgain`, falling back
  to `widget.stream`), stops the embedded playback to free the provider
  connection, and launches the same `_startLinuxNativeSession`. For VOD/catch-up
  the embedded player's **current position is captured before the stop** and
  passed as the native session's resume point (`resumeOverride`), so escalation
  continues where the embedded phase reached instead of rewinding to the
  original `resumeFrom`. One-shot
  (`_linuxEscalated`, re-entry-guarded by `_linuxEscalating`): never
  re-escalates, never de-escalates; if the (predicted-available) native launch
  fails it reopens the fresh stream embedded (honest tone-mapped SDR). X11 /
  below-the-version-floor never reach here — `nativeLikelyAvailable()` is false.

Either way the native launch runs through the single reusable
`_startLinuxNativeSession(stream)` (control/playback signal wiring, exit
handler, resource counter `incLinuxNativeSessions`, colorimetry probe). The
spawn + IPC connect can take several seconds, so after its `await` the method
re-checks `mounted`/`_linuxNativeClosing`: a route popped mid-launch disposes
the just-started session immediately instead of adopting it (no orphaned
fullscreen mpv, and the counter — never incremented on that path — stays
balanced). The
visible gap during a native handoff/escalation is stream-open latency: the
blackout deferral (`_markLinuxNativeStarted`, gated on the session's first
`file-loaded`/`playback-restart` signal, 10s fallback timer) holds the route on
the embedded surface's last frame until mpv actually has video. The same gate
keeps initial buffering out of the live stall watchdog — only post-start
`paused-for-cache` stalls feed the 8s reconnect threshold (a drop still forces
an immediate retry). The live reconnect watchdog keys off `_linuxNativeSession
!= null` throughout: pre-escalation it reloads via the embedded `_player`,
post-escalation via mpv's `loadfile replace`; the single `_reconnectTimer`
(created for any live playback) is reused across the switch, so counters stay
balanced.

**Back and orphan safety, in the overlay itself:** `iptvs_overlay.lua`'s ESC
and `MBTN_BACK` bindings (`handle_back`) implement the same single-press
peel as the rest of the app (menu → info → hide-overlay → exit): they close
an open list-menu, else close the info panel, else hide the overlay chrome,
and only `emit('back')` to Dart (which exits the player) once there's
nothing local left to peel. The on-screen back *arrow button* skips this and
always exits directly, matching the embedded overlay's back-arrow parity.
Separately, a `mp.add_periodic_timer(5, …)` watchdog (`check_parent_alive`)
reads `/proc/self/stat`'s ppid every 5s and calls `mp.command('quit')` once
it reads `1` (reparented to init — the Flutter app died without the mpv
child ever being told). This lives in Lua rather than Dart because a SIGKILL
of the Flutter process is nothing `dart:io` can observe or react to, and
`dart:io` has no way to arrange `PR_SET_PDEATHSIG` on the child before it's
spawned either — the mpv process itself, still alive, is the only thing that
can notice its parent is gone. Without it, a killed app would leave mpv
running as an orphaned fullscreen window indefinitely.

**Live reloads re-resolve:** Stalker `create_link` URLs carry
single-use/short-lived `play_token`s, so after any portal-side kill the
originally resolved URL is permanently dead. The reconnect watchdog and "Go
to live" therefore re-resolve through `PlayerScreen.resolveAgain` (wired by
the channel list to `repo.resolve(channel)`; falls back to the original URL
when absent or failing) and refresh `http-header-fields` alongside the new
URL. The native mpv also runs `--ytdl=no` — a dead-URL open failure should
surface as an `end-file` error for the watchdog, not trigger mpv's
youtube-dl fallback.

### Host mpv discovery + version gate

The AppImage does **not** bundle mpv (CI stopped setting `MPV_BINARY`;
`package_linux_appimage.sh`'s `MPV_BINARY` block is now purely an optional
knob for anyone packaging with a hand-picked build). `LinuxNativeSession
.findExecutable()` looks for a binary bundled next to the running executable
first, then falls back to the host's system mpv (`/usr/bin/mpv`,
`/usr/local/bin/mpv`). Whichever is found, `LinuxNativeSession.start` runs
`<mpv> --version`, parses it with the version-tolerant `parseMpvVersion`
(handles upstream `mpv v0.41.0`, distro-patched `mpv 0.37.0-1ubuntu4`, and git
snapshots), and **requires >= 0.40** (`mpvSupportsNativeHdr`) — Wayland HDR
pass-through was added in mpv 0.40; below that (or on an unparseable/missing
binary) `start` returns null and playback falls back to the embedded
media_kit/libmpv SDR path, with a redacted diagnostics log explaining why.
**0.41 is recommended**: `--target-colorspace-hint` was added in 0.41 and
defaults to `auto` there (so the flag is omitted); passing the string
`"auto"` on 0.40 makes mpv exit nonzero at launch (0.40 only understands
`yes`/`no`), so 0.40 gets `--target-colorspace-hint=yes` explicitly
(`mpvColorspaceHintArgs`). This whole gate (parsing, version compare, arg
selection) is pure logic pinned by `test/linux_mpv_version_test.dart`.

The HDR badge (and the info panel's "Dynamic range" row) reads
`video-target-params` — the colorimetry *after* mpv's render pipeline,
tone-mapping included — rather than the source-side `video-params`: if a
PQ/HLG source got tone-mapped down to SDR (e.g. on X11, or an
untested-Wayland-HDR path), the badge honestly shows SDR instead of a false
HDR claim. Dolby Vision detection still consults source-side `video-params`,
since DV metadata doesn't reliably carry through the target-params render
path. `LinuxNativeSession.hdrColorimetry()` mirrors this over IPC for
diagnostics/HDR10+ purposes (see below): it reads `video-target-params/*`
sub-properties first and falls back to `video-params/*` when the target one
comes back null.

HDR10+ detection on this path (`PlayerScreen._probeLinuxNativeHdr`, run once
shortly after native launch, since the native mpv process is a separate OS
process whose output never reaches the embedded `_player`'s `videoParams`
stream) reads the ST2094-40 per-scene sub-properties
(`video-target-params/scene-max-r|g|b`, `scene-avg`, falling back to the
`video-params/*` equivalents) the same way the Windows path does — non-zero
only with real dynamic metadata — and upgrades PQ to "HDR10+ · PQ". The
resulting colorimetry (gamma/primaries/sig-peak) is logged to diagnostics
either way, so exported logs show whether HDR actually engaged. **Dart is the
single label authority**: `dynamicRangeLabelFrom` (player_screen.dart) renders
every surface's badge — the Windows overlay via `_streamInfoPayload`, the
embedded Linux overlay via an injected `dynamicRangeLabel` callback (the
overlay file can't import player_screen without a cycle), and the native Lua
overlay via an `hdr10Plus` field on the `iptvs-state` payload, pushed when the
probe upgrades (Lua derives PQ/HLG from mpv properties but can't judge the
scene metadata's semantics itself).

The overlay is a from-scratch ASS-events renderer at parity with the embedded
Flutter overlay (`EmbeddedPlayerControls` in `player_overlay.dart`, shared by
Linux, the Windows SDR embedded path, and iOS's mpv path), not a
generic mpv skin: text renders in bundled **Inter** and icons as glyphs from
bundled **Material Icons** (`linux/mpv/fonts/`, installed by
`tool/package_linux_appimage.sh` into `usr/share/iptvs/fonts/` and pointed at
by libass via mpv's `--osd-fonts-dir` launch option — the overlay is an OSD
surface, not burned-in subtitles, so `--osd-fonts-dir` is the option that
actually applies, not `--sub-fonts-dir`); every color is a BGR ASS constant
derived from `lib/theme.dart`'s `AppColors` tokens; every geometry value and
font size routes through a `scale = osd_height / 1080` factor so the overlay
renders at the same physical size on HiDPI/4K outputs instead of shrinking;
and the **favorite star** and the **LIVE pill** (in the live-progress row,
not the badge cluster) are drawn, matching the embedded overlay. The
`iptvs-state` IPC payload (`LinuxNativeSession.updateOverlayState`) carries an
`aspectLabel` field — Dart is the single source of truth for the aspect-mode
label sequence (shared with the Windows overlay's `_aspectModes`), pushed
through after every cycle so the Lua button never has to guess which mode
mpv actually landed in. Rendering is throttled: `time-pos`/`duration` are
deliberately **not** observed (mpv fires time-pos near frame rate, and each
observation rebuilt the whole ASS scene for a value only the VOD seek bar
reads — live progress renders from `os.time()`); instead a 4 Hz ticker runs
**only while the chrome is visible**, so a hidden overlay does no periodic
work, and discrete changes (pause, tracks, state messages) still render
immediately. The embedded Flutter overlay applies the same idea: its
position `StreamBuilder` wraps only the VOD seek bar and time label
(`_positionRebuild`), not the whole control surface.

**The same rule binds the Dart IPC client**, which is a second consumer of the
same firehose: `LinuxNativeSession` observes `user-data/iptvs-control`,
`paused-for-cache` and `duration`, but **never `time-pos`** — observing it
delivered 25-60 socket lines + `jsonDecode` per second onto the main isolate for
the whole native session, to keep a cache that only matters *after* the mpv
process exits (`playbackState()` prefers a live `get_property` read whenever the
socket is alive). Instead a **1 Hz poll, started only for VOD**
(`_startPositionPoll`, re-entrancy-guarded, cancelled in `dispose`) refreshes it
through the same `applyPlaybackPropertyChange` seam the observer path uses; live
never persists a position, so it polls nothing. The poll timer is deliberately
*not* in `ResourceCounters` — its lifetime is strictly bounded by the session,
which is already counted as `linuxNativeSessions` (same reasoning as
`player_screen.dart`'s VOD position-persist timer).

If the native executable, overlay script, display backend, or IPC startup is
unavailable — including a host mpv below the 0.40 version floor, or an
unparseable `--version` output — Linux falls back to embedded media_kit/libmpv
with the equivalent Flutter overlay. That path requests `hwdec=auto-safe` and
tone-maps HDR to SDR.

### Live zapping (Phase 5 — per-stream key registration + banner)

**Implemented.** `linux/mpv/iptvs_overlay.lua` registers its own zap-only key bindings and draws its
own banner, the Lua counterpart of Android's Phase 2 and Windows' Phase 4.

**Per-stream registration, not global.** mpv ships default bindings for the digit keys (contrast,
brightness, gamma, saturation, …) and for Backspace (reset all of those), so a global zap binding
that shadowed them permanently would break every one of those keys on VOD as a side effect of
zapping ever having launched. `sync_zap_bindings` — called from the same `on_state`/property-change
path that already runs on every relevant mpv event — binds and unbinds a fixed key set
(PGUP/PGDOWN, `0`–`9`/`KP0`–`KP9`, Enter/`KP_ENTER`, Backspace) only while `state.isLive`, and is a
no-op when the wanted state matches what's already bound (`zap_only_bound`), so it isn't
re-registering keys on every single overlay tick. **A forced binding can't fall through to mpv's
own handler if the policy declines it** the way an *unbound* key naturally would — the whole reason
these keys are scoped to live streams is that a permanent zap-only binding would leave VOD with no
way to adjust brightness/contrast or reset them at all.
Four keys zapping only *shares* with an existing binding (`ESC`, `RIGHT`, `UP`, `DOWN` — Back, seek,
and volume) stay bound at module load regardless of live/VOD, since the shared binding's own
fallback already runs when the zap policy declines.

**`complex = true` bindings, for repeat.** `bind_zap_key` registers every zap-owned key with
mpv's `{complex = true}` flag, which is what makes a *held* key deliver repeat events at all through
this binding mechanism — without it, holding PGUP to scan channels would behave like a single press.
`zap_key_command(key, is_repeat)` is the pure decision function (mirroring `DecideZapKey` and
`ZapKeyPolicy` field for field): digits/PGUP/PGDOWN act regardless of chrome; a half-typed number's
Enter/Backspace commit/clear it before their ordinary meaning; the arrows (`UP`/`DOWN`/`RIGHT`) are
claimed only while the chrome is hidden, with `RIGHT` swallowed on repeat. `LEFT` kept its
ordinary seek meaning until Phase 6d, which gave it the quick list (below) — there was no flag to
flip here the way Windows and Android have one, because a Lua constant cannot be changed without
shipping a release anyway.

**No Linux equivalent of `CHANNEL_UP`/`CHANNEL_DOWN`/`LAST_CHANNEL`.** A remote's dedicated channel
keys, where they exist, arrive to mpv (if at all) as ordinary keysyms with no fixed cross-device
mapping the way Android's `KeyEvent` constants give one — so PGUP/PGDOWN are Linux's only bound
"next/previous channel" keys, matching the desktop-keyboard convention Windows also uses for the
same pair. There is no "previous channel" toggle key bound at all on this surface today.

**Banner** (`draw_zap_banner`, `draw_channel_identity_row`, sharing `draw_live_epg_strip` with the
ordinary bottom bar, exactly as the Windows and Dart banners share their own strip-drawing
functions). Reads `state.zap`, the nested object described under "Wire contract" above — never the
top-level `epgNow*`/`epgNext*` fields, which describe the *playing* channel. `show_zap_banner()`
gates on chrome-hidden plus the same `outlivesTimer`-shaped rule (a visible dwell, non-empty digits,
or a message). The **3 s dwell** (`ZAP_BANNER_VISIBLE_S`) is armed by `state.zap.atMs` changing —
`sync_zap_bindings`'s caller also compares this stamp against the last one seen and only then resets
`zap_banner_visible` and (re)starts `mp.add_timeout`, so an unrelated `iptvs-state` push (an aspect
cycle, a reconnect chip) that happens to arrive while zapping is idle does not restart the timer.
This is the Lua half of Kotlin's `LaunchedEffect(state.zapBannerAtMs)` and Dart's
`bannerRevision`-keyed `didUpdateWidget` check — three different mechanisms answering the identical
question ("did the user just zap, or did something else change?") because each surface's state
model has no other way to distinguish the two.

**Wire shape.** `LinuxNativeSession.updateOverlayState`'s `zap` parameter (`Map<String, Object?>?`)
rides the existing `iptvs-state` `script-message-to` command as a **nested object**, not flattened
alongside the playing channel's own fields — `PlayerScreen._zapOverlayPayload()` builds it from
`LiveZapController.bannerPayload()` plus an `atMs` stamp
(`_zapBannerAtMs`, set in `_onZapChanged`). Nesting is load-bearing, not stylistic: the cursor's
guide and the playing channel's guide share the same key names
(`epgNowTitle`/`epgNowStartMs`/…), and flattening both into one map would let the cursor's silently
overwrite the playing channel's or vice versa depending on write order. `_pushZapBanner` checks for
a live `_linuxNativeSession` **first**, ahead of the `setZapBanner` method-channel path Android/
Windows use, and pushes through `_pushLinuxOverlayState()` instead — Linux has no native-side
`setZapBanner` handler at all; every push, zap or otherwise, goes through the one `iptvs-state`
command.

### Live zapping — the quick list (Phase 6d)

**Implemented.** The Lua OSD renders the frozen `setQuickList` payload (see "The quick list
(Phase 6)" under "Live zapping") and owns the keys that drive it, the Lua counterpart of what the
shared Flutter overlay does in Phase 6a.

**Wire shape.** `quickList` is a **sibling** of `zap` on the existing `iptvs-state` push
(`LinuxNativeSession.updateOverlayState`'s `quickList` parameter,
`PlayerScreen._quickListOverlayPayload`), for the same reason `zap` is nested rather than
flattened: the banner describes the cursor's channel while the list may be showing another
source's categories entirely, and the two carry colliding key names. `open: false` is a tear-down
instruction, not an absence, so a closed list is still pushed — `quick_list_block()` reads
`isLive && type(quickList) == 'table' && quickList.open == true` and everything else in the script
asks that one function. Every optional key is tolerated missing: a renderer that indexes a nil is
a player that dies mid-stream, and nothing else in this process would report it.

**The control row's opener.** The cluster also draws the quick-list button in the shared slot —
immediately left of "Go to live", right-to-left after it in this OSD's own layout pass (see "The
opener in the control row" under "Live zapping"). It is drawn when `zap_enabled()` holds, which
reads the **presence** of the `quickList` block (plus `isLive`) rather than a new field: Dart
pushes the block throughout a zapping session and omits it entirely off one, so the frozen
contract is unchanged. Its hitbox emits `zap:list`, the same string `g` sends, and mpv's OSD has
no focus ring for it to join — `g` is the keyboard equivalent, exactly as `s` is the favorite
star's.

**A second windowing step, with the same arithmetic as the first.** Dart ships a window of at most
`kZapWindowRows` (40) rows around the cursor; `draw_quick_list` then draws the slice of *those*
that fits the output (`floor(available_height / QUICK_LIST_ROW_PX)`, so the visible count follows
the panel height and the HiDPI `scale` factor rather than being a constant). `quick_list_slice_start`
is deliberately `zapWindowStart` written again in Lua — centre the cursor, clamp at both ends — so
the two steps cannot disagree and leave the selection off screen, which on a remote is
indistinguishable from a frozen picture (the failure docs/tv-navigation.md already records for the
EPG grid's horizontal reveal). **The highlight follows `selectedIndex - windowStart`, not the
row's own `selected` flag**, so the highlighted row and the scrolled-to row are one piece of
arithmetic rather than two that can drift.

**It is a mode of the existing list menu.** The audio/subtitle/speed menu and the quick list are
the same panel object — `LIST_PANEL` holds the fill (`panelHi`, opaque), the radius, the text
inset and the track menu's row pitch, and `list_panel_bg` draws both backgrounds — because they
sit over the same video for the same user. Only the row height is the quick list's own
(`QUICK_LIST_ROW_PX`, 46: its rows carry a second line). The panel is left-anchored and banded
between top and bottom margins, matching `EmbeddedPlayerControls._quickListPanel`'s geometry, and
draws heading (mode glyph + title + an absolute `place/total` readout), then rows.

**Renderers print, never format.** Every string — `12 · BBC One`, `20:00 – 21:00`, `ON NOW`,
`CATCH-UP` — arrives already formatted, and every state a renderer might re-derive is a flag. The
Lua half decides placement and colour only: the play glyph for `playing` (which is not necessarily
`selected` — that separation is the point of two flags), the shared badge pill for `badge`, a
`history` glyph for `archive` beside it (the badge says what OK will do; the glyph survives a
narrow panel and reads down a column), and `textLo` instead of `textHi` for `past`. `loading` with
no rows prints `Loading…`; an empty list prints `emptyLabel`, falling back to `Nothing here` — a
failed fetch degrades to exactly that, never to an error.

**The banner yields to the list** (`show_zap_banner()` returns false while it is open). Both are
the cursor's channel and both live in the lower left; drawn together they would print it twice
from two cursors that need not agree. Dart states the same rule on its own side, so this is
belt-and-braces — but the Lua overlay decides its own visibility, so the decision has to exist
here too.

**Opening the list stands the chrome down**, once, on the closed→open edge. Left only opens it
with the chrome already hidden, but the guide key below is unambiguous and works either way, and
the list draws *over* the bars — leaving them up would bury the transport row's buttons under a
panel that has just taken its arrows away. Chrome the user then deliberately reveals over an open
list stays up, because the stand-down is an edge, not a per-push assertion.

**Keys.** `zap_key_command` gains a whole branch that runs first while the list is open, and every
arrow is claimed there **regardless of the chrome** — the list is the on-screen cursor, and handing
Up back to the volume control mid-walk would be two cursors for one press:

| Key | List closed | List open |
| --- | --- | --- |
| `LEFT` | `zap:list` when the chrome is hidden (seek otherwise); repeat swallowed | `zap:back`; repeat swallowed |
| `RIGHT` | `zap:prev` when the chrome is hidden (seek otherwise); repeat swallowed | `zap:descend`; repeat swallowed |
| `UP` / `DOWN` | `zap:up`/`zap:down` when the chrome is hidden (volume otherwise); repeats pass | `zap:move:-1`/`zap:move:1`; repeats pass |
| `PGDWN` / `PGUP` | `zap:up`/`zap:down` | page the highlight by a windowful: `zap:move:39` / `zap:move:-39` |
| `ENTER` / `KP_ENTER` | commits a pending digit buffer | `zap:activate`; repeat swallowed |
| `ESC` / `BS` | clears a pending digit buffer, else the Back ladder | `zap:back`; repeat swallowed |
| digits, `KP` digits | `zap:digit:N` | `zap:digit:N` (Dart moves the cursor instead of zapping) |
| `g` (`QUICK_LIST_KEY`) | `zap:list` | `zap:close` |

The rungs that peel or commit swallow their repeats — holding them would tear through the mode
stack or fire a fetch per repeat — while Up/Down repeat freely, which is how a list is scanned.
`ESC`/`BS` land here *ahead* of `handle_back`, so neither peels a chrome layer while the list has
a rung of its own left to give up, and neither reaches the `ESC quit` line in the generated
input.conf (a forced script binding outranks it).

**`g` is Linux's `GUIDE` key.** X11 and Wayland have no `GUIDE` keysym, and mpv would have no name
to bind if they did, so a letter is the only way to offer an opener that works with the chrome up
as well. `g` is unbound in mpv's built-in input.conf (unlike the neighbours this overlay already
claims: `f` fullscreen, `s` screenshot, `i` stats), and like every other zap-only key it is
registered **per stream** by `sync_zap_bindings`, so a VOD session gets whatever mpv would
otherwise do with it. That per-stream rule is the one thing to keep in mind when adding a key here:
a forced binding cannot fall through, so a key claimed unconditionally is a key mpv can never be
given back.

**The arrows need no registration bookkeeping at all.** `LEFT` joined `ESC`/`RIGHT`/`UP`/`DOWN` on
`bind_zap_key` (fallback: seek back), which consults the policy per press — so an arrow reverts to
seek/volume the instant the pushed `open` goes false, with nothing to unbind and no state to keep
in step.

**There is deliberately no optimistic "the list is open now" mirror**, unlike the Windows key
ring's `digits_pending`. An mpv key binding is asynchronous — it emits and returns, and nothing is
waiting for a consumed/not-consumed answer — so waiting for Dart's `quickList` push costs one Unix
socket round trip and nothing else. A mirror, meanwhile, set on a route that has **no**
`LiveZapController` (where `zap:list` is simply dropped), would claim every arrow into a dead key
with no push ever coming to clear it. The one visible consequence: on such a route a chrome-hidden
`LEFT` is swallowed rather than seeking — harmless, because live seek is already a no-op there.

**Pinned by `linux/mpv/overlay_layout_test.lua`** (130 checks): heading, row order, the badge text,
the play marker, past dimming, the archive mark, the selection highlight found as a drawn rect
crossing the selected row, the empty/loading bodies, `open: false` drawing nothing, the banner
yielding, the chrome stand-down, the second windowing step over a 40-row window, and the whole
open/closed key matrix through the existing `_G.iptvs_overlay_test` seam. Nothing else in the
suite executes this script.

## Other platforms / fallback

Embedded `media_kit_video` controls, with mpv asked to tone-map HDR into SDR.

## Live zap (PgDn / PgUp)

PgDn / PgUp in the fullscreen live player steps to the **next/previous channel in the
currently-visible channel list** and keeps playing on the same engine — no exit, no preview
reconciliation, no VOD session. `PlayerScreen.onZapChannel` is provided by the host
(`_ChannelListScreenState._resolveZapTarget`) and bound only over the live tab; the constructor
stays null for VOD, catch-up, and every route that isn't channel-list-borne, so a `null`
`onZapChannel` is also the "VOD session" guard.

- **Page Down advances, Page Up steps back — deliberately *against* the channel keys.** The
  commands are unchanged and remain the authority on what they mean: `zap:up`/`channelUp` is the
  next channel (`_index + 1`, the next row *down* the launch list) and `zap:down`/`channelDown` is
  the previous one, both wrapping. What the swap changes is only **which key sends which command**,
  on all four surfaces: `KEYCODE_PAGE_DOWN`/`VK_NEXT`/`PGDWN`/`pageDown` now send `zap:up`, and
  `KEYCODE_PAGE_UP`/`VK_PRIOR`/`PGUP`/`pageUp` send `zap:down`. The reason is that on a remote
  Page Down is the "step forward" gesture — the scrollbar one — and on a desktop keyboard the page
  pair is the *only* stand-in a PC has for a remote's channel keys, where "up" carries no channel
  meaning worth preserving. `CHANNEL_UP`/`CHANNEL_DOWN` keep their own direction untouched, so the
  app now has two keys meaning "next" (`CHANNEL_UP`, Page Down) and two meaning "previous"
  (`CHANNEL_DOWN`, Page Up); that is a deliberate duplicate, not a half-applied change.
  The arrows are untouched as well, and still differ: the **closed** arrow keys zap
  (`channelUp`/`channelDown`), while the **open quick list** turns them into literal cursor moves
  (`zap:move:-1`/`zap:move:1`) because there Up has to move the highlight the way it looks.
- **The quick list pages, by a windowful rather than by a row.** With the list open the page keys
    stop being channel keys and send `zap:move:39`/`zap:move:-39`, while `CHANNEL_UP`/`CHANNEL_DOWN`
    and the arrows keep their one-row meaning. That separation is the point: routing the page pair
    through `zap:up`/`zap:down` made it resolve through `moveQuickList(+1)`, so a page key moved
    exactly as far as the arrow beside it, which is what it did on all four surfaces.
    The step is `kZapWindowRows - 1` (39), mirrored by the Windows `kZapPageRows`, the Kotlin
    `ZAP_PAGE_ROWS` and the Lua `ZAP_PAGE_ROWS`: the window is what a page is *of*, and the natives
    only ever receive the window, never a measured viewport, so a viewport-derived step would be
    Dart's number on one surface and a guess on the other three. One row of overlap keeps a scan of
    consecutive pages from appearing to skip content. `moveQuickList` clamps, so a page key cannot
    wrap a long list. Direction is unchanged and still decided in one place: Page Down moves the
    highlight **down**.

- **The step pair, and the one list it walks.** One pair of controls serves both modes. On live it
  steps channels (the rules above); on VOD it steps the entries of a `VodStepSession`, and the
  **direction is the same in both** — Previous is `channelDown`, Next is `channelUp`, and
  `PlayerScreen._stepPreviousEntry`/`_stepNextEntry` branch on whether a VOD session is present. The
  pair is drawn only when **both** callbacks are wired (`canStepEntry` / `stepEnabled`) and is
  **absent, never disabled**, at the ends of the list as everywhere else: a route with no list to
  walk shows no affordance it cannot honour, and a surface with no in-place swap simply has no
  session to offer. It sits in the **transport beside play/pause**, ahead of the seek buttons, and
  deliberately *not* in the right-hand cluster with aspect/info — those are settings for the item on
  screen, these move between items.
- **The VOD list is the caller's, and it is a snapshot, never a re-query.** A `VodStepSession`
  (`lib/player/vod_step_session.dart`) pairs the entries with a resolver; `_vodIndex` moves **only
  after that resolve succeeds**, so a failed resolve leaves the cursor where it was rather than
  skipping an unwatchable entry. Siblings come from the launch site, because only it knows what the
  user was looking at: an episode carries its **season's** list (so stepping never crosses a season
  boundary they did not cross on screen — `MediaDetailsSheet`'s `onPlayEpisode` is therefore
  `void Function(MediaItem, List<MediaItem>)`, and the episode list travels with the episode), and a
  film carries the tab's loaded snapshot in the current sort. **Movies only** on that second path: a
  series card's meaningful siblings are its episodes, and inventing a "next series" would be a
  feature nobody asked for. The snapshot is passed by reference — `vodStepIndex` is an index
  computation, so a 29k-item catalogue costs nothing to carry. **What it is taken from is the list
  the viewer is actually looking at**: `_movieSiblings` prefers the visible rows of the current
  category/All/search/favourites view (with "hide watched" already applied) and only falls back to the
  tab's snapshot. It used to be the snapshot alone, which meant a film opened from the Continue
  watching rail or from a search had no session at all — so **Next and a double tap did nothing**,
  reported as "double tap - next does not move to the next clip on VOD". A foreign item (one the
  active source does not own) still finds no match, yields a null session, and therefore draws no
  pair: it gets no neighbours rather than the wrong provider's.
- **VOD stepping reuses the zap command vocabulary rather than a new one.** The native surfaces
  send `zap:down`/`zap:up`, which `parseZapCommand` already maps to `channelDown`/`channelUp`;
  `_handleZapCommand` diverts exactly those two kinds to the step handlers when a VOD session is
  present and the stream is not live. That is what lets the Windows GDI transport buttons work
  without that surface knowing anything about VOD, and it keeps the rule that reads backwards between
  live and VOD (`zap:up` = "next" on both, but PgDn advances on live while PgUp advances on VOD) in
  one place. Gated on a session **and** `!_isLive` deliberately: with no session the command falls
  through and is still declined, so this cannot turn a dead key into a silently swallowed one, and
  live is untouched so the step handlers can still call back in without recursing. Pinned by
  `test/vod_step_session_test.dart` and `test/player_overlay_test.dart`.

- **A step keeps the viewer's playback speed.** Next, Previous, auto-advance and a double tap all move
  within one viewing session, so 1.25×/1.5×/2× must survive the file change; dropping it back to 1× was
  reported as "the speed is not preserved when moving to the next file". The three surfaces carry it
  themselves, each in the place that owns the reopen: `HdrPlayerActivity.applyZap` keeps `uiState.speed`
  for a step (and re-applies it after a rebuild, which starts at 1×) while a **live** zap still resets
  catch-up speed, and `_reopenOnCurrentSurface` reads `_player.state.rate` for the embedded/Windows
  surface and re-applies it after the open.

- **A step restores the target's saved position — in both directions.** The rule is the pure
  `vodStepResumePosition` (`lib/player/next_video_policy.dart`): forward it follows the policy verdict
  (`nextVideoActionFor`'s `resume`/`playFromStart`), backward it restores that title's own position
  even though Previous itself stays a literal move, and a **finished** title is never resumed — its row
  sits at the end, which would complete it on the first frame and, with auto-advance on, bounce the
  viewer straight back. Stepping back used to land at 0:00 ("the position is not restored when I go to
  the previous clip"), and on Android the position was dropped on the way out for *both* directions:
  `zapTo` now carries `resumeMs` and `applyZap` seeks once the new stream is loading, the same
  post-load seek the launch `EXTRA_RESUME_MS` does.

- **The Android Activity is asked for its position before the swap** — Dart owns the store, the
  Activity owns the engine, so the outgoing title's position is *asked for* rather than read from this
  route's idle engine. A step persists the outgoing title first: `_persistPlaybackPosition()`
  between "the neighbour resolved" and "the cursor moves", because the
  position store otherwise only learns about a title when the *route* closes (`nativeClosed` on
  Android, `dispose`/pop elsewhere) — and a step never closes it: the next stream replaces the
  current one inside the same session. Reported as "the position is not remembered when I press
  Next". The Android Activity is asked for its live position over the `playerPosition` method
  (its `uiState.positionMs` is the same value the scrubber draws); Windows/Linux read their own
  engine's state as before. The same call is what the auto-advance path already does before moving
  on.

- **The resolver is state-based, never reuse of the route's original widget fields.** The
  `_current*` mirrors already exist so a single live route survives probes/episodes without a
  rebuild; the zap target is applied by swapping those mirrors and calling `_player.open(Media(...))`
  on the *same* engine. Episodes, reconnect/resolve-again, headers, and the favorite closure all
  follow the zap target, resolved by `lib/screens/channel_list_screen.dart` against the **owning**
  repository — a zap can cross sources from the cross-source Favorites view, where EPG goes through
  the pair-keyed `epgFor(sourceId, channelId)` path and the star routes to the foreign source's
  favorite store exactly as row playback does. The cursor is the pure `liveZapIndex` (wrap at both
  ends; a session with no current id starts from the ends; single-channel lists no-op), pinned by
  `test/live_zap_test.dart`.
- **Guarded off the separate-engine surfaces exactly like every other Dart-side control:**
  `_separateEngineOwnsPlayback` — the Linux-native mpv window and the Android/iOS native players own
  both their engine and their input, so a zap there would reopen an idle embedded engine nobody is
  looking at (on Linux the native window would fight the replays). Windows' GDI overlay is
  deliberately *not* gated — it forwards unclaimed keys back to Flutter (verified in the runner's
  top-level message loop), so PgDn/PgUp reach the route on the Windows-native surface too. On iOS
  the zap works only when the embedded mpv engine was chosen (`_iosEngine` is an init-time decision,
  so an AVPlayer-routed session cannot be zapped; the AVPlayer controller owns its input).
- **Audio state survives the swap.** Mute and volume are session-wide (`PlaybackAudioSession`,
  see below); the reopen re-applies the session, so a muted or lowered stream stays that way across
  the zap, on the embedded and the Windows-native surfaces alike (Linux-native carries it as a
  `set_property volume` on session start).
- **The seamless preview handoff's return leg re-seats the preview's identity, but never
  restarts it.** When `_openLivePlayer`'s route adopted the shared preview engine and the user
  zapped while it was up, the engine is playing the *last* zapped channel when the route pops while
  the preview controller still describes the pre-zap channel. In the seamless-adopted branch the pop
  calls `LivePreviewController.repointAdopted(channel, stream, …)`: it replaces only the target
  channel/stream/owning-repo (`channelId`, `stream`, `previewSourceId`, the buffering preset, the
  EOF-restart incident bookkeeping) and deliberately does **not** reopen the engine — a restart would
  reconnect a single-connection portal for a stream that is already connected, and would re-apply the
  preview's mute over the session state the route owns. `_handleCompleted`'s later EOF-restart then
  resolves through the repointed channel's own repository.
  It takes `(Channel, StreamInfo)` rather than a host-built `LiveZapTarget`, because the zap's list,
  cursor and resolve now belong to `LiveZapController` alone — the host-side zap target type and its
  resolve/reopen path are gone (see "Live zapping" → Ownership). **Its caller is still outstanding**
  after that removal: the pop path must hand over the controller's settled `ZapEntry` and its resolved
  stream. Until it does, the return leg re-seats nothing and the preview still describes the pre-zap
  channel — a stale label over a correct picture, not a wrong one.

## Auto-advance (next film or episode)

Two device-wide settings, both off-absent, and one decision function shared by all of it.

**The trigger is a clean `completed` on the route's *own* engine** (`_player.stream.completed`,
`_handleVodCompletion`), the same signal an EOF-based live drop comes from — so it fires on **embedded,
the Windows native HWND and Linux's embedded fallback**, plus **Android's separate native engine**,
which reports its own EOF over the `vodEnded` method (`HdrPlayerActivity`'s
`LaunchedEffect(uiState.ended)` → `MainActivity.reportVodEnded()` → `_handleVodCompletion(fromNative:
true)`); Dart still owns the decision and the resolve, and asks the Activity to load the sibling
through the same `zapTo` a manual step uses. iOS's presented controller is the one surface that is
still not wired (`_reopenOnCurrentSurface` logs `warn vod step on a separate native engine is not
wired` rather than opening a second engine onto one stream).

- **The finished title is persisted *first*, before anything is resolved.**
  `savePlaybackPosition(completed: true)` marks it watched regardless of the last polled position —
  a clean EOF is the fact, so a native closed-relay or a final tick well under `kFinishedFraction`
  still finishes the film — and drops its resume row, so the full bar and the Continue watching rail
  are already correct even when nothing follows it or the next resolve fails. Pinned by the
  "an explicit completion marks watched regardless of position" case in `test/persistence_test.dart`.
- **The loop starts at the route's cursor, not the session's launch index.** `_vodIndex ?? session.index`
  is where the item that just ended lives (a manual step has already moved it), and the search walks
  *forward only* — the end of the list is an answer, not an error, and the last title simply played
  out. **Resolve-first, commit-later**, exactly like the manual step: the cursor moves only after a
  stream came back, so a failed resolve leaves the picture on the title that just ended rather than
  announcing one that never opened.
- **The policy decision is pure and lives in `lib/player/next_video_policy.dart`.** `resumeOrSkip`
  (default) resumes a partly-watched sibling and **skips** a finished one; `startOver` always plays
  from the top. In `nextVideoActionFor` the **finished check runs before the resume check** — under
  `resumeOrSkip` a finished title has no resume row by construction (`savePlaybackPosition` drops it),
  so a "skip only when there is no resume" ordering would play the finished title from the top instead
  of stepping past it. The enum owns the opaque `storageValue` and the tile's `label`; the store
  (`AppSettingsStore.autoPlayNextVideo` / `nextVideoPlayedBehavior`) carries them without interpreting
  them, so this stays the same shape as `VodCardOrientation`.
- **The manual Next button shares the walk.** `_stepVodEntry` forward uses
  `firstVodStepIndex` with the same `nextVideoActionFor` decisions, so a finished sibling is stepped
  over and a partly-watched one resumes; the setting is **not** auto-play-only (the tile said so and
  the button ignored it — reported as "next ignored skip watched" right after a title failed to
  open, when Next is the only way forward). Previous stays a literal move: "the one before this",
  never a skip — but it does **resume** that title's own saved position, which is the one thing the
  step used to lose. `firstVodStepIndex` walks forward only and answers null at the end of the list.
- **Both settings are device-wide and stored keychain-side, never on `SourceConfig.settings`** — the
  source blob rides the cloud, and a per-source playback preference would push a rewrite and hand a
  paired device the television's taste. `channel_list_screen._playMedia` reads them once at open and
  carries them on `PlaybackContext`; the player reads the context, never the keychain, on the
  completion path.
- **`_advancingVod` and `_steppingVod` are both taken for the advance's resolve.** The first stops a
  re-emitted `completed` from cascading into a second advance off a cursor that already moved; the
  second exists because a manual Previous/Next pressed during the advance's `resolveMedia` would race
  the single provider connection exactly as two manual steps would.
- **A resumed sibling seeks through the resume field of the reopen** — the launch-resume path, once
  its duration is known — so `resume` reaches the two surfaces that share this `_player` (embedded and
  the Windows native HWND) through `_pendingEmbeddedResume`, and Android's Activity through
  `resumeMs` in `zapTo`. Which position that is (policy verdict forward, the title's own saved
  position backward, never for a finished title) is the pure `vodStepResumePosition`, the same
  function the manual pair uses — auto-advance and Next cannot disagree about it. The **Linux-native
  mpv process cannot be reached** by either field, so a resumed sibling plays from the top there —
  the same limitation the manual step has on that surface, and HDR VOD on Wayland is the only way to
  reach it at all.
- **The rail's resume opens with siblings.** The Continue watching rail's `onResume` passes
  `_movieSiblings(item)` so a film started from the rail carries a VOD step session and can therefore
  auto-advance like one started from the grid; a series-tab rail entry is an episode and finds no movie
  siblings, so it is unchanged.

Pinned by `test/next_video_policy_test.dart` (the enum, the decision ordering, and the store
round-trip) and the watched-marks group in `test/persistence_test.dart`.

## Typed channel numbers (full screen)

A typed number in the fullscreen live player is a **zap**, not a second input system: it moves the
same cursor `PgDn`/`PgUp` move, in the same range, through the same settle, and therefore through the
same resolve. `PlayerScreen` owns no entry of its own — it reads the session's
`LiveZapController.numberEntry` and draws the shared `ChannelNumberChip`. There is exactly one
`ChannelNumberEntry` in an install, so the list and the player cannot disagree about what a digit
does, what it matches, or when it commits; the rules and the reason for each are in
[docs/tv-navigation.md](tv-navigation.md#typed-channel-numbers).

- **The search space is the zap range, deliberately** (`LiveZapController.digitMatch`, over the
  cached `_rangeChannels`), not the whole catalog the host once passed in. The player cannot
  enumerate channels, so a "catalog" was always the launch range in disguise — and being explicit
  makes the two agree by construction instead of by coincidence.
- **A miss is the chip's business, not the banner's.** While digits are buffered the chip reads
  `No Data Found`; a commit on no match **clears the entry and changes nothing** — no resolve, no
  cursor move, no playback, and deliberately **no** `No channel N` banner. The banner slot belongs
  to the zap cursor (`message`), and a number that matched nothing never became a zap, so printing
  there would report a channel change that did not happen.
- **A full-length number commits on the keystroke**, through the shared
  `kChannelNumberFullLengthCommitDelay`; a shorter buffer still waits its own (injectable) delay or
  Enter. One length rule, one constant, both surfaces.
- **While the quick list is open a digit moves the cursor and never plays.** The list is on screen
  with an unambiguous job, so it claims the digits the way it claims the arrows; the zap banner
  yields to it. A number is a way to *look* at a channel until the list is closed and OK says play.
- **`playEntry(ZapEntry)` is the host's activation entry point, and it distinguishes two cases.** An
  entry inside the range moves the cursor and plays it through the ordinary settle, and its future
  **completes only once that channel is actually on screen** (`_moveTo(…, immediate: true)` returns
  the settle for exactly this caller) — a method that returned before the playback it named would
  make a caller report a destination that never started. An entry outside the range is stashed as
  `_hostTarget` for the next settle, and a cursor move supersedes it: a D-pad decision outranks a
  request the host made a moment earlier.
- **Gated exactly like every other Dart-side control**, off `_separateEngineOwnsPlayback`: the
  Linux-native mpv window and the Android/iOS native players own their input, so digits typed there
  would be answered by an embedded engine nobody is looking at. A digit that arrives on a gated
  surface is *dropped* rather than half-answered, and it still clears a buffer in progress. Windows'
  GDI overlay is deliberately not gated — it forwards unclaimed keys back to Flutter, which is what
  makes PgDn/PgUp and this work on the Windows-native surface; its `digit:N` command arrives through
  the same `parseZapCommand` vocabulary as every other surface.
- **The chip's `isActive` is read inside its own `ListenableBuilder`.** Wrapping the builder in an
  `if` on the entry's state is a rebuild that never happens: the buffer's changes are what the
  builder listens *for*, so the chip would only ever appear on a parent rebuild that a keystroke does
  not cause.
- **The entry is disposed with the route** (with the controller), so a screen torn down inside the
  commit window cannot commit into a dead screen.

## Playback audio is a device-wide session

Mute and volume survive **channel changes** (and every surface that writes audio) via a single
top-level `PlaybackAudioSession` in `player_screen.dart`: `applied` is `0` while muted else
`volume` (0–100, defaults 100), `apply(player)` is called on every open/reopen — embedded,
preview-adopted, zap, and the iOS mpv fallback — and a `volume` stream listener plus the Android
Activity's close relay (`RESULT_VOLUME`, mirrored from the native overlay's own slider) `record()`
the engine's actual state back. A zero records the deliberate mute; a non-zero records a level and
an unmute. The app's own unmute restores the level the session remembers (never a hardcoded `100`),
and every mute toggle — the M key (`_toggleMute`), the native GDI overlay's mute button, the native
volume slider — `record()`s into the session **explicitly**, never by reading the engine's raw
`state.volume`: mpv's volume event can lag or never arrive on the native surfaces, so a toggle
against that stale read would re-mute instead of restoring sound, and a slider level that never
reached the session would silently revert on the next zap. `apply()` itself never flips the session's
muted flag (that relies on the volume stream), which is why unmute clears it with its own `record()`
first. One consequence of the broadcast (`Player.stream`) is load-bearing: media_kit's volume
is not replayed to late subscribers, so the **by-design**-muted preview engine (`setMuted(true)`
before the listener attaches, never emitted) cannot poison a session that must instead reflect the
user's choices. On Android the adopted native Activity opens with `EXTRA_VOLUME` and reports its
final level back so the session survives the whole native round-trip.

**Two Android-specific losses this section used to have, both now closed.** A **rebuilt** engine (a
cross-source zap that changes the data source, a buffer-preset change, an ExoPlayer→mpv fallback)
seeded its volume from the launch Intent (`initialVolume`) instead of the live state, so a mute or
level chosen after the player opened silently came back at the launch level — the "mute periodically
falls off" report. `HdrPlayerActivity.currentVolume()` now reads `uiState` (`muted → 0`, else
`volume`), and the state is seeded from the Intent on open. The mute **button** also sets an explicit
level rather than `engine.toggleMute()`: every engine instance carries its own `volumeBeforeMute`, so
unmuting right after a rebuild restored that instance's built-in floor (10 %) instead of the
session's audible level. And the Activity now reports the mute **live** (`nativeVolume`, the same
payload as `RESULT_VOLUME`/`RESULT_MUTED`) instead of only on close, so a backgrounded player that the
OS kills cannot come back loud.

**The mpv fallback is the third place a mute used to die.** `MpvEngine` starts mpv at its own default
(unmuted, volume 100) and the first `volume`/`mute` property events overwrote the seeded state with
that — so a session that fell back from ExoPlayer (the streams that need it are exactly the ones on
the *other* source, which is why the report read "mute falls off when I switch source") came back
audible. `startWithMpv` now seeds `setVolume(currentVolume())` **and** `setMuted(uiState.muted)`
(`MpvController.setMuted`, mpv's own flag — a zero volume alone would still be reported as unmuted).

**And the seed must be read *before* the engine is constructed.** Both engines' constructors write
the shared state back to their own defaults (`ExoPlayerEngine.init`: `state.volume = player.volume`,
`state.muted = player.volume == 0f`; a fresh ExoPlayer is at 1f), so `currentVolume()` called after
construction returned the value the engine had just clobbered — the audio log caught it as
`audio seed muted=true` immediately followed by `exo seed muted=false`. `startWithExoPlayer` and
`startWithMpv` therefore capture `seedVolume`/`seedMuted` first and apply those after `load`.

## Live preview + seamless handoff (Android)

The live preview and the fullscreen player share **one ExoPlayer engine** on Android.
`SharedEngine` (`android/.../player/SharedEngine.kt`, a process-global holder) owns an
`ExoPlayerEngine` the preview starts; the preview renders it through a **SurfaceView platform
view** (`iptvs/preview_view`, `PreviewPlatformView.kt`) embedded with **hybrid composition**
(`PlatformViewsService.initExpensiveAndroidView`, Dart-side `_NativePreviewView`), driven from
Dart by `LivePreviewController` over the
`iptvs/native_preview` MethodChannel (open/play/pause/setVolume/stop + `previewEvent` callbacks).
Going fullscreen on the previewed channel passes `adoptShared` → `HdrPlayerActivity` **adopts**
the running engine (`SharedEngine.adoptForFullscreen`, keyed on the URL): only the video output
moves to its SurfaceView (`claimViewSurface`), so audio/decoder/buffer never stop — and only **one
provider connection** ever exists (single-connection IPTV accounts). On exit the surface is handed
back (`fullscreenDetached`) **from `finish()`, not `onDestroy`** (`handBackSharedEngine`, which
also drops the Activity's `engine` reference so nothing later in its lifetime touches it); the
Activity never releases an adopted engine. The timing is load-bearing: the result reaches Dart as
soon as `MainActivity` resumes, while a finishing Activity's `onDestroy` waits for the next one to
go idle — seconds on a busy TV box. A zapped session's whole return leg (stop, re-resolve, open the
ended channel) used to run inside that gap: the stop was parked as `stopAfterDetach`, the open was
**ignored while still answering `true`**, and the late detach then released the engine — a black,
captioned preview that only reproduced on slow hardware. `openPreview` now also *defers* rather
than drops an open that lands while adopted (`pendingOpen`, replayed at detach after any parked
stop has released the old engine), as a backstop for any exit path that skips `finish()`. Engine callbacks (`onUnsupportedVideo` /
`onRecoverableError`) are mutable vars for the same reason — each host rebinds them.

**The surface type is load-bearing, and the original reasoning for it was wrong.** This was a
TextureView, chosen because texture content composes cleanly inside Flutter's default
platform-view path. It does — and on a 4K50 HDR10 channel it is also ruinous. A SurfaceView's
buffers go straight to the system compositor, usually onto a hardware overlay plane, zero copy,
HDR metadata intact. A TextureView's go through a `SurfaceTexture` into an external GL texture the
app's GPU draws, which Flutter then composites again: two extra full-frame passes at
3840x2160x10-bit, fifty times a second, on a set-top box. An exported log measured the same codec
instance, on the same stream, holding `fps=49.3 dropped=+3` rendering into the fullscreen
Activity's SurfaceView while a mostly-preview window managed about 11.7 fps. Hybrid composition is
what makes a SurfaceView possible here: Flutter's default path returns a texture, and a SurfaceView
has none to give — so `AndroidView` would render nothing at all. Its cost is at the other end:
every Flutter widget painted *over* the platform view is promoted onto its own overlay surface,
composited separately every frame. Exactly one small static chip ("Preview", bottom-left) overlaps
the video, which is cheap; the expensive shape — a **full-bleed scrim** over live 4K — is
structurally impossible rather than merely avoided, because the panel's loading and error scrims
are alternatives to the video inside the same `Stack` rather than layers on it.
`test/preview_overlay_test.dart` pins that, since it is the kind of property a later "show a
spinner while it rebuffers" would silently undo.

When the preview **platform view disposes**, `SharedEngine.unregisterPreviewView` also detaches
the destroyed `SurfaceView` from the engine (`ExoPlayerEngine.clearPreviewSurface`, an
identity-checked `clearVideoSurfaceView`) so ExoPlayer can't keep a reference to a dead view —
but **only when not adopted**: during an adopted fullscreen handoff the Activity owns the video
output (`claimViewSurface`/`fullscreenDetached`), and clearing there would fight the transparent
handoff.

A session that **zaps** while adopted changes which channel the shared engine is actually playing,
which this controller has no way to hear about on its own; see "Live zapping" below for
`LivePreviewController.adoptFullscreenChannel` and why the preview return leg must never resume
onto the launch channel once a zap has moved the session off it. **Implemented (Phase 2):**
`HdrPlayerActivity.applyZap` calls `SharedEngine.noteFullscreenZap(url, headers, preset)` on every
settled zap so the adoption key tracks the channel actually playing, and a zap that has to rebuild
the engine (changed headers or buffer preset) **un-adopts first**, via
`SharedEngine.invalidateFromFullscreen()` — the same shape `fallbackToMpv` already uses — rather
than releasing the shared engine behind the preview's back.

Streams ExoPlayer can't decode (DV P5 on non-DV hardware) fall back **per channel** to the
embedded media_kit preview (the `previewEvent: unsupported`/`lost` events;
`_nativeUnsupportedIds`), which is also the only preview path on non-Android platforms.
`PlayerUiState`'s presentation fields (`title`/`isLive`/EPG/…) are mutable so the adopted
"faceless" preview state can be filled in from the Intent.

On Windows no equivalent machinery is needed: fullscreen already adopts the preview's mpv `Player`
(`existingPlayer`) and hot-swaps its `vo` to the native HWND — with a **`wid` before `vo`
ordering constraint** in `_configureNativePlayer`: setting `vo=gpu-next` on an already-playing
player before `wid` lands makes mpv spawn its own top-level window and then recreate the VO into
the child surface (a stray window flashing during the handoff). In both adopted paths the preview
is **not paused** around the handoff.

The Android handoff is made visually seamless twice over: `HdrPlayerTheme` sets
`windowDisablePreview` + a null `windowAnimationStyle` (no system starting-window / transition
black frame), and the adopted case pushes `PlayerScreen` as a **non-opaque zero-transition route**
that stays transparent (`_transparentHandoff`) so the channel list — with the preview surface's
frozen last frame — remains visible until the Activity's first frame. **That last frame is the
one thing the SurfaceView switch could plausibly disturb** and it is device-only to verify: a
SurfaceView holds its last buffer, but its z-order under a transparent route is decided by the
platform compositor rather than by Flutter's layer tree. If the handoff ever flashes black, this
is the first place to look.

Non-adopted fullscreen routes also use an opaque zero-duration transition. The player
starts resolving/opening as soon as the route is installed instead of spending the
default Material transition (~300 ms) behind an already-loading video surface; this
keeps preview-to-fullscreen and direct opens consistent across Android, Windows, Linux,
and other embedded builds.

**Only a *seamless adopted* handoff leaves the preview playing.** Any *other* fullscreen open
launches its own pipeline (a fresh native Activity / media_kit / Windows surface), so a preview
left running would double the audio behind it — and that includes a preview of a **different**
channel. The classic trap is the top-bar "last channel" zap (`swap_horiz`) and EPG-grid play:
they resolve fresh with `reusePreview: false`, so they never adopt the engine that's previewing
whatever else. `_openLivePlayer` handles both non-seamless shapes: a **same-channel** preview
(media_kit fallback going native-fullscreen) is *paused* and resumed on return (`pausedPreview`,
matching catch-up); a **different-channel** preview is *stopped* outright (`stoppedPreview`) — not
just paused — so it neither doubles the audio nor holds a second provider connection open (a
single-connection account would refuse the zap's new stream). A stopped preview isn't restarted.

On a TV remote the preview is **deliberate and locked**: it starts only on an explicit OK press
and stays on that channel — moving D-pad focus never starts, stops, or retargets it (only OK on a
different channel switches it), see `_deliberatePreview`/`_onChannelFocusChanged`. (Desktop keeps
its mouse-hover auto-preview.) The preview engine is stopped when the app itself backgrounds or
back-exits (Dart lifecycle observer in `channel_list_screen` + a finishing-`MainActivity.onStop`
safety net in Kotlin) so no audio survives behind the launcher.

### Three things that made the TV handoff look like a reconnect

Both are Android-TV-shaped for the same structural reason: **the preview→fullscreen handoff only
exists on a wide layout**. A phone's narrow layout goes straight to fullscreen from a fresh resolve
(`_play`'s `!isWide` branch), so none of this is on the phone path at all — "works on mobile, not on
TV" is the expected shape of a handoff bug, not evidence against one.

- **A second OK during the preview's own resolve used to restart the channel.** `_play` asked only
  "is this channel previewing *with a stream*?"; while `create_link` was still in flight the answer
  was no, so a second press fell through to `_preview.start(...)` — superseding the in-flight
  resolve with a second one (both burning single-use Stalker `play_token`s) and calling
  `SharedEngine.openPreview` → `ExoPlayerEngine.load()` on the running engine, i.e. a visible stream
  reload, after which the user still needed a *third* press to reach fullscreen. On a remote, with a
  portal that takes seconds, that second press is the normal thing to do. `decideChannelPlayAction`
  (`channel_list_screen.dart`, pinned in `test/fullscreen_handoff_test.dart`) adds the missing rung:
  a still-resolving same-channel preview is **waited on** (`LivePreviewController.pendingStart`) and
  then handed to fullscreen, never restarted; `_resolving` is held across the wait so further
  presses are swallowed rather than stacked.
- **Adoption claimed the fullscreen surface before that surface existed.**
  `SharedEngine.adoptForFullscreen` runs in `HdrPlayerActivity.onCreate`, before the Compose tree
  hosting the engine's `PlayerView` is attached — and `ExoPlayer.setVideoSurfaceView` on a
  SurfaceView whose holder has no surface sets the video output to **null** and waits for
  `surfaceCreated`. So the decoder made two output transitions (preview texture → placeholder →
  the Activity's surface) where the handoff is supposed to make one, and on any device in media3's
  `codecNeedsSetOutputSurfaceWorkaround` list — thick with TV/set-top chipsets — each transition
  releases and re-instantiates the video codec, meaning two waits for the next IDR on a live
  MPEG-TS stream. `ExoPlayerEngine.claimViewSurface` now defers the swap to `surfaceCreated` (with a
  1 s backstop for a view that never attaches, and cancellation from `attachPreviewTexture`/
  `release`), collapsing it back to one transition.
  **`attachOwnSurface`'s `playerView.player = null; playerView.player = player` is not a third
  transition, and must not be "optimised" into a direct `player.setVideoSurfaceView(...)`.** It
  reads like one, which is exactly the trap: by the time an adopted handoff reaches it,
  `playerView.player` is *already* null, because `attachPreviewTexture` clears it on every preview
  so the PlayerView stops driving the output while the texture owns it. `setPlayer(null)` therefore
  early-returns on an unchanged player and only the second line does any work. Replacing the pair
  with a direct surface set moves the video output but leaves the PlayerView player-less — and
  `setPlayer(null)` already ran `closeShutter()` (`keepContentOnPlayerReset` defaults false), with
  the opaque `exo_shutter` drawn *above* the SurfaceView and reopened only by the PlayerView's own
  `onRenderedFirstFrame`, which is unregistered while it has no player. The decoder renders, the
  frame counter climbs, and the screen stays black on every handoff. The `AspectRatioFrameLayout`
  resize and the `SubtitleView` cues go with it.
- **The one transition that remains still kills the decoder on some chipsets — and the picture
  never came back.** With the claim deferred and the surface real, `ExoPlayer.setVideoSurfaceView`
  applies the switch through `MediaCodec.setOutputSurface` unless media3's hardcoded
  `codecNeedsSetOutputSurfaceWorkaround` device list says otherwise; a TV that mishandles it but
  isn't on the list gets a decoder that reports `STATE_READY`/`isPlaying`, keeps its position
  advancing, and emits nothing. `FrameLivenessWatch` was written for exactly that and still could
  not act on it, because it waits to *observe* the counter move and here it never moves once —
  see "Live auto-reconnect" below for the arm that fixes it and the local decoder rebuild that
  recovers it without touching the network.

The third one is the best-evidenced of the three, from a user export (128 entries, one session,
one provider):

| channel | fps | adopted handoffs | outcome |
| --- | --- | --- | --- |
| PRO TV FIBRA | 25 | 2 | first frame at 216/775 ms, no stall |
| DIGI SPORT 1 FIBRA | 42.86 | 1 | first frame at 197 ms, then 10 min unattended |
| ANTENA 1 FIBRA | 59.94 / 42.86 | 5 | **5/5 frozen** |

Of those five, two drew a first frame (198/278 ms after the claim) and stopped roughly a quarter
second later; three drew nothing at all, and two of those were never judged by anything — one sat
black for **11.2 s until the user pressed Back**, with a surface claim as its last log line. Every
one that did recover recovered the same way: a reload, on the **same URL** (`refreshed=false`), on
the same surface, after which the same 59.94 fps channel played 14–66 s with no further stall.
A stream and a device that demonstrably work, through a decoder that stopped when its output
surface was switched under it. Note also that the two "drew nothing" sessions were the ones whose
engine had already been through a detach→re-attach cycle (fullscreen → preview → fullscreen, i.e.
a third output transition), which is the direction the `setOutputSurface` reading predicts.

**The surface-claim half is measured, on an Android TV emulator** (API 36 `android-tv` x86_64, 4K,
demo source, live HLS): the same preview→fullscreen handoff was run against a build with the old
immediate claim and one with the deferred claim, counting
`MediaCodec: [c2.goldfish.h264.decoder] setting surface generation` / `Surface configure completed`
pairs in logcat between `START … HdrPlayerActivity` and `Displayed`:

| build | decoder output-surface reconfigurations | when |
| --- | --- | --- |
| immediate claim (old) | **2** | +183 ms (surfaceless → placeholder), +977 ms (real surface) |
| deferred claim (new) | **1** | +948 ms (real surface) |

So the extra transition is real and the fix removes it. The emulator's goldfish decoder handles
`setOutputSurface` natively, so both builds report `Displayed` at ~1.0–1.2 s — the win is not
visible *there*, and won't be on any device outside media3's
`codecNeedsSetOutputSurfaceWorkaround` list. On a device that is on it, each of those two
transitions is a codec release + re-instantiate + IDR wait, which is what the reports describe;
that part remains unconfirmed until a real TV is measured. Adoption itself was confirmed working on
the emulator (`iptvs.shared: fullscreen adopted the shared preview engine`, video carried across
with no black frame, and the preview alive again on return).

**What remains of the handoff latency is Activity start + surface allocation, not the stream.**
Instrumented on the emulator (warm process, so no class-loading), from `START HdrPlayerActivity`:
+93 ms adoption (inside `onCreate`), +97 ms `setContent` returns, +208 ms the Compose body first
runs, +358 ms `surfaceCreated`, +376 ms the decoder is on the new surface, +471 ms `Displayed`. A
cold first open is roughly double, dominated by the same phases.

**Hoisting the video view out of Compose was tried, measured, and reverted — don't try it again
without new evidence.** The idea was that hosting the engine's `PlayerView` in a `FrameLayout`
attached in `onCreate`, with the `ComposeView` above it, would let the surface be allocated *while*
the overlay composes instead of after it. Built and run on the emulator, it moved nothing:
`surfaceCreated` at +374 ms and `Displayed` at +511 ms against +358/+471 for the Compose-hosted
build, inside a run-to-run spread (471–1030 ms before, 511–754 ms after) far wider than any
difference. The reason is structural, not a tuning miss: `AndroidView` adds the SurfaceView **during
the first composition**, and that composition happens inside the window's *first traversal* — the
same traversal that lays out a pre-attached view. There is no second traversal to save, and the
~150 ms between composition and `surfaceCreated` is surface allocation (4K buffers here), which
neither arrangement can shorten. The revert also gave back the costs the hoist carried: a manual
view swap on the mpv fallback, a Compose root that had to stay transparent so the SurfaceView's
punch-hole showed through, and PiP/aspect paths reasoning about a hierarchy Compose no longer owned.

To make the same thing confirmable in the field, `HdrPlayerActivity` reports the handoff
outcome into the **exportable**
diagnostics log (`MainActivity.logPlaybackDiagnostic` → Dart `nativeDiagnostic` → `_logPlayback`):
`native fullscreen adoptShared=… adopted=…`, which pairs with the channel list's
`fullscreen open decision=…` line. `adoptShared=true adopted=false` means the URL Dart asked to
adopt didn't match the one `SharedEngine` was playing and the Activity silently reloaded — a real
reconnect, and previously visible only in logcat. Keep anything sent through that relay
credential-free: it is exported verbatim.

**Past that line the Activity used to say nothing at all, which is why a second round of "it
still stutters, and the big channels just stay black" arrived with a log that looked perfectly
healthy.** An export could contain a complete adopted handoff and nothing about whether a frame
ever appeared. The Activity now stamps every note with ms since its own `onCreate`
(`HdrPlayerActivity.logNative`) and reports:

| line | what it answers |
| --- | --- |
| `native surface claim mode=immediate\|deferred\|backstop waitMs=…` | how the fullscreen surface was taken, and how long the SurfaceView really took — `mode=backstop` means the `CLAIM_FALLBACK_MS` bet was lost and the decoder took an output transition it didn't need |
| `native first frame sinceClaimMs=…` (or `sinceLoadMs=…` on a cold open) | whether the picture came back after the handoff, and how late |
| `native stream 1920x1080 fps=50 codec=HEVC range=HDR10` | which channels the reports are actually about — resolution/rate/codec is the closest bitrate proxy available without measuring the socket |
| `native handoff frame watch armed=…` | whether the adopted engine could hand `FrameLivenessWatch` proof that its frame counter advances. `armed=false` means it reported no frames at all, so the inert rule still applies and a frozen handoff will only be caught by the buffering watchdog |
| `native handoff decoder rebuild attempt=N phase=noFirstFrame\|afterFirstFrame rendered=… dropped=… toKeyframe=… skipped=… inits=…` | the local recovery fired (decoder rebuilt in place, stream untouched). `phase` is which of the two handoff failures it was — a picture that never arrived on the claimed surface, or one that arrived and stopped — which the tallies can't show, since a single rendered frame is lost in a preview's running total. The tallies are the **frozen** decoder's, sampled before the rebuild: `dropped`/`toKeyframe` climbing means frames were being decoded and thrown away to catch up, all-flat means the decoder had stopped emitting, and `inits` says how many times the codec had been instantiated — i.e. whether an output change was applied in place or re-created it |
| `native live reconnect attempt=N force=… kind=buffering\|ended\|noframes\|error rebuild=… rendered=… dropped=… …` | why a reconnect fired, once per real attempt (the rate limit already gates it), whether this attempt rebuilds the engine instead of reloading (`rebuild=true` from attempt 2), and the same frame tallies at the moment of the decision |
| `native video decoder=<name> kind=hardware\|software` | which `MediaCodec` was actually built, on every codec init. The engine sets `enableDecoderFallback`, so a hardware decoder that fails to configure lands silently on the platform's software one (`c2.android.*`/`OMX.google.*`) — and software HEVC cannot sustain 4K50, so the stream plays but crawls while every health flag still reads healthy. The name is the only place that shows. Repeated lines also make a decoder being rebuilt over and over visible |
| `native playback fps=49.9 rendered=+250 dropped=+0 over 5008ms` | steady-state playback health, once every `PlaybackStatsSampler.DEFAULT_INTERVAL_MS` while playing. **This exists because the log had no frame data at all unless something failed** — the tallies below are written only on a reconnect or a handoff rebuild, so a stream that played *badly* produced a log indistinguishable from a healthy one. It separates three cases that look identical on screen: `fps` far under the stream's rate with `dropped` climbing (the decoder can't keep up — a software fallback, or thermal throttling); `fps` at the stream's rate while the picture still judders (the decoder is fine, the *display cadence* is not — e.g. 50fps content on a 60Hz output); and `fps` low with **no** drops (frames arriving late rather than being discarded) |
| `native live re-resolve refreshed=… timedOut=…` | whether the portal handed back a new locator, or the round trip timed out and the spent one was retried |
| `native engine fallback from=exo to=mpv adopted=…` | a mid-session engine swap, which is a full reload on a channel the user was already watching |

Every one of those is a bare boolean/number/label by construction — never a URL, header or
provider reply. `ExoPlayerEngine.onDiagnostic` is the sink; `SharedEngine.adoptForFullscreen`
binds it **before** `claimViewSurface` (the claim is the first thing worth reporting) and only on
the success path, and `bindPreviewCallbacks` clears it again, so a preview engine never keeps a
finished Activity's closure.

**`onRenderedFirstFrame` is re-armed by the claim, not just by a load.** An output-surface change
makes `MediaCodecVideoRenderer` re-announce its first frame, and on an *adopted* engine that is
the only first frame describing the handoff — the preview's own fired seconds earlier. So
`claimViewSurface` clears `reportedFirstFrame`; without that the handoff's own latency is the one
number the instrumentation would still be missing.

## Live zapping

In-player channel changes (channel up/down, "previous channel", digit entry, and eventually a
quick list) without leaving the fullscreen route. **Phase 1 — most of this section — is the Dart
spine.** **Phases 2 through 5 are now implemented**: Android's native input + banner (Phase 2, see
"Android native input + banner (Phase 2)" below), the shared Flutter overlay's own banner (Phase 3,
see "Shared Flutter overlay banner (Phase 3)" below — this is also what the Windows SDR
preview→fullscreen surface renders, since it's the same media_kit player), the Windows native HWND
surface's own key ring and GDI banner (Phase 4, see "Windows" below), and the Linux Lua OSD's own
per-stream key registration and banner (Phase 5, see "Linux" below). **Phase 6 — the quick list —
is implemented on every surface that draws its own overlay** — in Dart and on the shared Flutter
overlay (6a), on Android (6b), on the Windows native HWND surface (6c, see "The quick list on the
native HWND surface" under "Windows") and on the Linux Lua OSD (6d, see "Live zapping — the quick
list (Phase 6d)" under "Linux"); "The quick list (Phase 6)" below freezes the `setQuickList`
payload every renderer implements against. Only iOS's zap input remains ahead.

**The embedded surface masks the reopen.** A settled zap stops the old stream, resolves, then opens
the new one (`stop → resolve → open`), and media_kit's texture keeps the previous stream's last
decoded frame across that gap — so the old channel flashes back for about a second after the black
screen. `PlayerScreen` raises a black `ColoredBox` over the video in `_zapStopCurrent` and lowers it
only when the **new** stream's `videoParams` reports a pixel format with real dimensions (plus a
150 ms grace): the earlier "null format / w,h known" event arrives before the first frame, so
clearing there would reveal the stale one. This is the surfaces `_player` itself drives; a zap on a
separate native engine (Android/iOS) has no lingering Flutter texture to hide.

### Ownership: why Dart, not a native-cached list

`LiveZapController` (`lib/player/live_zap_controller.dart`) is the **only** place that holds the
channel list, the cursor and the resolve decision. Every native surface is an input source and a
view. The alternative — mirroring the launch list into Kotlin/C++/Lua so each surface can walk it
locally — was rejected because the list's ordering rules are already intricate and already live in
exactly one place: the category filter, the catalog order favourites derive
(`screens/favorites_order.dart`), and the cross-source Favorites view, whose every row carries its
*own* `SourceConfig` and therefore its own repository, EPG guide, buffering preset and favourites
store. Re-deriving any slice of that in three more languages is three more places for it to drift,
and the failure mode isn't cosmetic: it is Up/Down landing on provider B's channel while resolving
it through provider A's `Source`. A native surface that can't render the whole channel list (the
overlay banner, Phase 2/4/5) doesn't need to — it only ever names a *command*.

### Launch range

The zap range is **the list the user was looking at when they pressed OK**, not the whole source —
Up/Down in the player should mean what Up/Down meant in the list they came from
(`_ChannelListScreenState._zapRangeFor`). Three shapes, resolved once at launch and never rebuilt
mid-session:

- **The cross-source Favorites view** contributes its own rows, each wrapped as a `ZapEntry` with
  the `SourceConfig` that owns it — the one case where consecutive cursor positions resolve through
  different repositories, EPGs and favourites stores.
- **A search** has no meaningful neighbours ("the next search result" is not a next channel), so it
  falls back to the whole active source **minus the categories the user hid** — a search *result*
  from a hidden category is still playable, it just isn't somewhere Up/Down should wander into.
- **Otherwise** the visible category, in catalog order.
- **`explicit`** overrides all three: the EPG grid hands `_playChannelFullscreen` the list it is
  already showing, so the player's Up/Down walks the identical rows the grid's own selection model
  does.

The list is captured as a **snapshot, wrapped lazily** (`zapEntriesOf` → `_HomogeneousZapEntries`):
`ZapEntry` objects are built on `[]` access, not up front, because an unfiltered source's zap range
is its whole catalog — eagerly materialising 250k of them would cost several megabytes and a
visible pause on a set-top box, at the exact moment the user is waiting for a picture to appear. A
channel not found in its own intended range (a hidden category reached through search, a list that
moved under the user) gets a one-entry range of just itself, so zapping degrades to an honest no-op
rather than walking a list that channel isn't in.

### Settle, resolve, failure revert

Every cursor move (`channelUp`/`channelDown`/`previousChannel`/a committed digit buffer) updates
`current` — and therefore the banner — **immediately**. Only playback waits: `kZapSettleDelay` (600
ms) after the *last* move, `_settle()` stops the current stream, resolves the settled channel
through its **owning** source, and plays it. This is what makes a held Up key cost one
`create_link`, not one per channel passed over — on a single-connection Stalker portal that
difference is zapping versus a token storm. Stop runs **before** resolve and is awaited, because a
single-connection account refuses the new stream while the old one still holds the slot; only the
surfaces `PlayerScreen`'s own `_player` drives need this explicit stop (`_zapStopCurrent`) — the
engines that own playback out of process fold the stop into applying the new locator (`zapTo` on
Android/iOS, `loadfile … replace` on Linux native).

A resolve that lands while a newer cursor move is already pending is coalesced
(`_resettleWanted`), never queued: only the most recent target is ever resolved. A reconnect
re-resolve in flight when a zap starts is **abandoned**, not raced — its answer describes the
channel being left, and applying it after the fact would reload the old channel behind the new one
(`ZapResolveGate.abandon`, the Dart mirror of Kotlin's `ResolveGate`).

**A failed zap has already stopped the previous stream**, so reporting the failure isn't enough —
`_revertFailedZap` moves the cursor back to `playingIndex`, shows "Couldn't play `<name>`" in the
banner, and re-resolves+replays the channel that was actually on screen. If that revert also fails,
the surface's own ordinary error/reconnect handling takes over, which is what a genuinely dead
stream would have hit regardless.

**The surface never changes on a zap.** There is deliberately no de-escalation path — no way for a
zap to go from a native HDR surface back to embedded, or vice versa — because building one means
tearing down an mpv process (Linux) or an HWND (Windows) on every channel change, which is far
worse than the flash a same-surface reopen costs. What *is* re-armed per zap: the one-shot
embedded→native HDR/PQ escalation flags (`_windowsEscalated`/`_linuxEscalated`), the HDR10+ probe,
and every reconnect-watchdog counter — a zap is a deliberate stop, not a drop, so the new channel
starts on a clean stall clock and full backoff budget.

### Wire contract

One parser, `parseZapCommand` (`lib/player/zap_command.dart`), reads the identical short strings
from every transport:

- Android: `nativeZap` on `iptvs/native_hdr_player`, `{command: '<string>'}` — **wired end to end
  (Phase 2)**: `HdrPlayerActivity.dispatchZapKey`/`ZapKeyPolicy` emit it, `MainActivity.requestZap`
  forwards it, and the Dart handler applies it exactly as it already did for the shared overlay.
- Windows: the existing `nativeControl` method, same strings (Phase 4 — not yet emitted).
- Linux: the existing `user-data/iptvs-control` mpv property, same strings — this one **is** wired
  end to end today: `_handleLinuxNativeControl` parses and applies a zap command before falling
  through to its ordinary switch, but nothing in the Lua OSD (Phase 5) sends one yet.
- The shared Flutter overlay: its own `CallbackShortcuts` bindings, parsed through the same
  function so a key means the same thing a native string would. It binds **both `GUIDE` and `G`**
  to the quick-list toggle (`PlayerScreen._toggleQuickList`): no PC keyboard has a `GUIDE` key, the
  Windows native ring and the Lua OSD already stand `G`/`g` in for it, and Windows SDR live is
  served by *this* overlay — so without it the most common desktop live surface had no guide key
  at all. `G` collides with nothing: the route binds only `F`, `M`, `I` and `S` besides. The
  control row's quick-list button is the pointer half of the same command.

The vocabulary: `zap:up`, `zap:down`, `zap:prev`, `zap:list`/`zap:close` (open/close the quick
list), `zap:categories` (open it on the categories rung — the long press on Android's channel-list
button), `zap:dwell:N` (the auto-switch pace in seconds, from a surface's own pace menu; off-ladder
values are refused), `zap:activate` (OK — the quick list's selected row while it is open, otherwise it commits a
pending digit buffer early and is not consumed, so OK still means what it always did),
`zap:descend` (Right inside the quick list; not consumed with none open), `zap:back` (one rung up
the quick list's mode stack, else clears a half-typed digit buffer — the same peel-one-rung shape
as the live tab's Back ladder — else not consumed), `zap:digit:N`, `zap:move:±N` (quick-list
cursor; not consumed with none open), `favorite:0`/`favorite:1`. **Every command's meaning changes
with the quick list open** — see its table in "The quick list (Phase 6)" below.
An unrecognised string, or a well-formed prefix with an unusable argument (`zap:digit:x`), parses
to `null` and is dropped — a command that can't be read is not one to guess at.

Two outbound payloads, both fire-and-forget and failure-tolerant (a `MissingPluginException` on a
platform whose native half hasn't landed yet is expected and logged, never fatal):

- **`zapTo`** (Android/iOS `_invokeNativeZapTo`) — the settled channel. Carries the new locator and
  everything the native overlay presents, because a zap changes all of it at once: `url`, `headers`,
  `title`, `sourceName`, `channelNumber` (if numbered), `channelName`, `logoUrl` (if any), `isLive`,
  `bufferPreset`, `aspect`, `canFavorite`, `isFavorite`, plus the EPG now/next pair
  (`epgNowTitle`/`epgNowStartMs`/`epgNowStopMs`/`epgNowDesc`, `epgNextTitle`/`epgNextStartMs`/
  `epgNextStopMs`). **Never logged** — it's a provider locator plus its headers. A **VOD step** sends
  the same call through `_invokeNativeReload` (no channel fields; `canFavorite`/`isFavorite` false) with
  one extra field, **`resumeMs`** — the position the step should reopen at, or 0 for "from the top".
  On Android,
  `HdrPlayerActivity.applyZap` is the receiving end and replies `{engineRebuilt: bool}` — see
  "Android native input + banner (Phase 2)" below for what it does with the call.
- **`setZapBanner`** (`LiveZapController.bannerPayload`, pushed by `_pushZapBanner` for the surfaces
  that draw their own chrome — Android/iOS and the Windows native HWND) — the **cursor's** channel,
  not the playing one, so a held key shows the user where it's got to before anything actually
  resolves: `channelNumber`/`channelName`/`sourceName`/`logoUrl`, `digits` (the pending number
  buffer), `message` (a transient note — "No channel 123", a failed zap), `settling` (a resolve is
  in flight or about to be), `position`/`total` (place in the launch range), and the cursor
  channel's own now/next pair. Deliberately **not** routed through the 2 Hz `setControlState`
  coalescer that ordinary transport state uses — a banner has to track every press, not the state a
  few times a second. Windows receives it through its own `setZapBanner` method call, same as
  Android. The shared Flutter overlay (embedded, the Windows SDR preview→fullscreen surface, and
  Linux) instead builds `ZapBannerState`/pushes the payload through its own paths — see "Shared
  Flutter overlay banner (Phase 3)" and "Linux" below — because those surfaces don't take a wire
  push to draw their own Dart/Lua widget tree; **Linux is the one exception that still rides a wire
  push**, nested as a `zap` object inside the existing `iptvs-state` command (see "Linux" below)
  rather than as its own message, because IPC to a separate mpv process has no equivalent of a
  second method call.
- **`setQuickList`** (`LiveZapController.quickListPayload`, pushed by `_pushQuickList` on the same
  surfaces and with the same tolerance) — the quick list's windowed rows. Linux takes it as a
  `quickList` **sibling** of `zap` on the `iptvs-state` push, for the same key-collision reason.
  Frozen key by key in "The quick list (Phase 6)" below.

### Per-surface apply (today)

| Surface | What `_zapPlay` does |
| --- | --- |
| Android (`_separateEngineOwnsPlayback`) | Sends `zapTo` (above); `HdrPlayerActivity.applyZap` owns stop+reload — see "Android native input + banner (Phase 2)" below. **Implemented.** |
| iOS (`_separateEngineOwnsPlayback`) | Sends `zapTo` and returns — the native engine, once wired, owns stop+reload. Not yet implemented. |
| Linux native mpv session | `set_property http-header-fields`, `set_property force-media-title`, `loadfile <url> replace`, then `_pushLinuxOverlayState()` — now carrying the nested `zap` banner object too (Phase 5, see "Linux" below), not just title/EPG. **Implemented.** |
| Embedded, and Windows' native HWND (same `_player`) | Re-applies mpv buffer options and header options on the existing `NativePlayer`, then `_player.open(Media(...))` on the surface already in use — exactly the reopen `_goToLive` already does. Embedded and the Windows SDR preview→fullscreen path additionally rebuild `ZapBannerState` for the shared Flutter overlay (Phase 3); a Windows route escalated to native additionally gets `setZapBanner`/`setControlState{zapEnabled}` and its own key ring (Phase 4). **Implemented.** |

### Watchdog interaction

`PlayerScreen.resolveAgain`'s Dart implementation is now `zap.resolveCurrent()`: the reconnect
watchdog and "Go to live" re-resolve the channel **on screen**, not the route's launch channel, and
single-flight against a settle through the shared `ZapResolveGate`. `_pollLiveReconnect` stands
down entirely while `zap.settling` — mirroring Kotlin's `resolveGate.inFlight` early return — because
the stream it would otherwise reconnect is one the zap deliberately stopped; reading that as a
stall would reload the channel the user has just left. A resolve superseded by a zap won't ever be
applied (`ZapResolveGate.abandon`, above): the gate keys off tokens, not identity, so there is no
window where a stale reconnect's outcome can land on top of a newer zap's.

### Preview return leg

The channel list owns the `LiveZapController` for a session, not the route (`_ChannelListScreenState`
builds it before pushing `PlayerScreen`, disposes it in the `finally` after the route pops). That
makes "which channel did this session end on" answerable after the fact —
`zap.zapped`/`zap.playing` — which the return leg needs for two things:

- **Selection restore.** The channel list re-selects the channel the session actually **ended** on,
  not the one it launched with. The visible filters are untouched **unless the quick list
  re-ranged the session** (`LiveZapController.reRanged`): then `_followZapRange` switches the list to
  the session's final category first, because the ended channel is otherwise not a row of the list
  being restored into and selection silently fell to row 0. Active-source categories only — the
  cross-source Favorites range re-ranges by owning *source*, which is not a category this list has,
  and every row of those sub-ranges is already in the view it launched from.
- **The preview must never resume onto the launch channel — it restarts on the ended one.**
  `decidePreviewReturn` (`lib/screens/channel_list_screen.dart`, pure — pinned by
  `test/fullscreen_handoff_test.dart` with no libmpv engine required) checks `zapped` **after only**
  the two cases that mean the preview player can no longer be used at all (a Windows hot-swap onto
  native; a phone-sheet handoff with no preview shown at all). Wherever the un-zapped return would
  have brought a preview back (any resume branch, including the cross-engine stop-and-resolve-fresh
  case) a zapped one answers `restartOnEndedChannel`: **stop, then `start` on `zap.playing`**
  through its owning source's repository — stop first, because whatever the preview holds owns a
  single-connection account's only slot. Where no preview would have come back, none does
  (`stop`). Resuming instead would put the channel the user explicitly navigated away from back on
  screen, captioned as though it were current; and resuming an adopted engine the zap drove isn't
  safe either, since Android may have rebuilt (un-adopted) it mid-session — hence a fresh start
  rather than a resume, at the cost of one visible reload.
  On a **seamless adopted** handoff that did zap, the preview is instead re-pointed at the channel
  the session actually ended on via `LivePreviewController.adoptFullscreenChannel` — called *before*
  `adoptedByFullscreen` is cleared, so a clean EOF landing in that window restarts the right channel
  rather than the launch one the controller would otherwise still believe in.
  **A zapped adopted handoff restarts even when the preview reports no stream.** A zap that rebuilt
  the engine (a cross-source zap's headers, another source's buffer preset) un-adopts it through
  `previewEvent: lost`, which clears the preview's `stream`; reading that as "nothing to bring
  back" left the panel empty after exactly the sessions that zapped furthest. `lost` also carries
  `unsupported`, and only an engine lost to undecodable video (the mpv fallback) marks the channel
  native-unsupported — a zap rebuild used to mark the *launch* channel, pushing its later previews
  onto media_kit for the rest of the session.

### Auto-switch countdown + random zapping

Two related zapping modes, both session-scoped and off on open.

**The auto-switch countdown** (`lib/player/auto_switch.dart`) walks the range on a per-source
period (`ChannelDwell`), advancing through `channelUp` so an automatic switch is the same
stop→resolve→play a keypress produces. `AutoSwitch` is **its own `ChangeNotifier`**, deliberately
not the zap controller's: the banner restarts its 3 s hide on every `bannerRevision` bump, so a
one-second countdown routed through that path would hold the banner up forever. The countdown rides
the deadline, not a decrement, so a late tick (a hidden window throttling timers) self-corrects. The
chip (`autoSwitchChipLabel`) is printed verbatim by every surface and holds — not pauses — while a
resolve is in flight, the quick list is open, the range has one entry (`AutoSwitchHold`), or the
window is hidden to the tray (`AutoSwitchHold.silenced`): the F12/close-to-tray hide pauses
playback and swallows every input, so the walker must stop reselecting into a window nobody can
see — a hold (freeze) rather than a stop, so restoring the window resumes the same countdown
(`LiveZapController` tracks it off the process-wide `silenceRequest`/`resumeRequest`).

**The pace can be changed from the player itself** on a touch surface: a long press on the bolt
opens a menu of the `ChannelDwell` ladder with the current value checked, and the choice comes back
as `zap:dwell:<seconds>`. `LiveZapController.setDwell` adopts it into the running timer (a new
period restarts the countdown, so a user who picks 30 s two seconds before a switch does not get
switched) and stores it on the **playing channel's owning** source through `ZapCatalog.persistDwell`
— the same per-source rule as the aspect mode and buffering preset. A value off the ladder is
refused, not clamped: the menus are drawn from the ladder Dart pushes on `setZapModes`, so anything
else is a stale sender. The default is stored by removing the key (`channelDwellSeconds`), so an
untouched source's `settings` blob stays byte-identical.

**Random zapping** (`LiveZapController.random`, toggled by **Ctrl+R** or the shuffle
button every overlay draws, persisted in
`AppSettingsStore.randomZapping`) makes `channelUp`/`channelDown` pick a random index that is never
the channel already under the cursor - which the auto-switch's `channelUp` funnel inherits, so a
running countdown also jumps randomly. The toggle reports through the banner's transient-message
slot, and the shuffle marker is a `random` field on `ZapBannerState` drawn beside the countdown chip
(the chip renders when the countdown is on **or** random is on, so the mode stays answerable with
the chrome gone). `onRandomChanged` persists it back to the store from the channel list, and the
initial value is loaded once when the screen builds its first session.

**It is a bag, not a die: one cycle visits the whole range once.** Each random pick is removed from
`_randomBag` (a Fisher–Yates shuffle of the range's indices), so with random on the viewer sees every
channel of the launch range — the current category, favourites, or All — exactly once before any
repeats; the bag refills only when it empties, still excluding the channel on screen. Picking with
replacement, the old behaviour, could show one channel three times in five presses and never reach
others. A channel that actually reaches the screen spends its index whichever path chose it (a
random draw, a quick-list row, a typed number, a restore) — `_settle` prunes `_playingIndex`, so a
manual jump is not offered again in the same cycle. The cycle is scoped to "random is on in this
player": `toggleRandom` drops the bag in both directions and a range change drops it too, so turning
random off or leaving the player means the next enable starts from a freshly shuffled full range. The
no-repeat rule is pinned by `live_zap_controller_test` ("random visits every channel of the range once
per cycle", "a manually played channel is spent for the cycle").

### Android native input + banner (Phase 2)

**Implemented.** `HdrPlayerActivity` now emits zap commands and applies `zapTo`/`setZapBanner`
itself; Dart's channel-list/`LiveZapController` machinery above is unchanged — Android is simply a
real input source and view now, exactly as the ownership section says a native surface should be.

**Key policy.** `ZapKeyPolicy` (`android/.../player/ZapKeyPolicy.kt`) is a pure, Android-free
object — raw `Int` key codes mirrored and pinned against `android.view.KeyEvent` by
`ZapKeyPolicyTest` — consulted at the same Activity boundary as `PlayerBackPolicy`/
`ReconnectPolicy`, and for the same reason: one physical press must not be read once by the
Activity and again by a focused Compose control. `HdrPlayerActivity.dispatchKeyEvent` calls
`dispatchZapKey` **before** the Back check and before `super`, so a consumed zap key never reaches
Back handling or the Compose tree. Only `ACTION_DOWN` carries a decision; the paired `ACTION_UP` is
consumed by a remembered keycode (`zapConsumedKeyCode`) rather than re-run through the policy — the
state a repeat decision reads (a half-typed number) can change between the down and the up, and a
bare key-up reaching a focused control would activate it right after the down had already been
used for something else.

- **Chrome-gated vs. always-live.** Digits (number row + numpad), `CHANNEL_UP`/`CHANNEL_DOWN`,
  `PAGE_UP`/`PAGE_DOWN` and `LAST_CHANNEL` are unambiguous dedicated keys and act whether the
  transport chrome is showing or not. The D-pad arrows are the contested keys — with the chrome up
  they belong to the control row — so `ZapKeyPolicy` only claims them when `isLive &&
  !controlsVisible`, matching the Dart/shared-overlay rule in "In-player navigation"
  (docs/tv-navigation.md) exactly: Up/Down are channel up/down, Right is "previous channel", Left
  is reserved for the quick list.
- **Repeats.** Channel up/down (both the dedicated keys and the D-pad arrows) pass every repeat
  through — holding the key is how a user scans, and Dart's 600 ms settle is what collapses that to
  one `create_link`. Digits, `LAST_CHANNEL`, `Activate`/`Back` (see below) and the quick-list open
  are **swallowed** on repeat (`ZapKeyAction.Swallow`, consumed but no command) rather than let
  through to `None` — falling through would leak a held digit into Compose's focus traversal, and
  repeating "previous channel" or "commit"/"clear" would flap or double-fire.
- **`QUICK_LIST_ENABLED = true` since Phase 6b.** It was false while Dart answered `zap:list`
  "not consumed": `dispatchKeyEvent` has to answer synchronously, so claiming Left into a decided
  no-op would have broken its present job (revealing the chrome) rather than merely doing nothing
  new. Dart now consumes the whole quick-list vocabulary and this Activity renders it, so Left
  (chrome hidden) and `KEYCODE_GUIDE` (chrome-independent, and a *toggle* — `zap:list`/`zap:close`)
  are the policy's. The constant stays as the one switch that takes the feature back out, and
  `ZapKeyPolicyTest` pins both settings. What the policy does with the list **open** is in
  "Android's quick list (Phase 6b)" below.
- **Digit-pending Back/OK.** While a channel number is half-typed, OK/Enter commits it early
  (`zap:activate`) and Back clears it (`zap:back`) instead of their ordinary meanings — Back's rung
  here sits **above** `nextPlayerBackAction`'s ladder, not inside it (see `PlayerBackPolicy.kt`'s
  doc comment): it exists only on the key-dispatch path, so a copy inside `nextPlayerBackAction`
  would peel two layers for one press. `digitsPending` is read from a **native mirror** of
  `setZapBanner`'s `digits` field (`uiState.digitBuffer.isNotEmpty() || zapDigitsPendingOptimistic`),
  not a round trip to Dart — `dispatchKeyEvent` must return synchronously, and Dart's authoritative
  answer is a frame or two away. `zapDigitsPendingOptimistic` is set the instant a digit is
  dispatched and replaced wholesale by the next `setZapBanner` push, so it can only ever be early,
  never stale; the worst a stale mirror can do is let one Back press peel a control layer instead
  of clearing the buffer (recoverable), which is why the mirror is an acceptable shortcut where
  waiting for Dart's reply is not.

**Routing.** `MainActivity` registers `iptvs/native_hdr_player` once per process (see
"MethodChannel handler ownership"), so the inbound `zapTo`/`setZapBanner` methods have to be
handled there and forwarded — `HdrPlayerActivity.instance` (a `WeakReference` companion, the same
shape `MainActivity.instance` already uses for PiP) is how `MainActivity` reaches the live player
Activity. Both are no-ops with no Activity up (`instance?.get()`): a push that arrives after the
player closed has nothing to apply, and answering rather than erroring keeps a late push off
Dart's error path. Outbound, `HdrPlayerActivity.sendZap` calls `MainActivity.requestZap`, which
invokes `nativeZap` (`{command: '<string>'}`) on the same channel — fire-and-forget, since the
native side names a command, not a channel, and holds no cursor to reconcile a reply against.

**Applying a settled zap (`HdrPlayerActivity.applyZap`).** Nothing here decides *which* channel —
Dart already did, and already resolved it. What the Activity owns is everything that would
otherwise be wrong the moment the stream underneath changes:

- **Abandons any in-flight re-resolve** (`resolveGate.abandon()`, `LiveResolve.kt`) before doing
  anything else. A re-resolve in flight describes the channel being left, and its continuation
  ends in `engine.load(url)` — letting it settle after the zap would reload the previous channel on
  top of the new one, with every health flag reading normal.
- **Rebuilds the engine only if it has to.** Both the HTTP headers and the buffer preset are
  build-time arguments (`ExoPlayerEngine`'s data-source factory, `DefaultLoadControl`), so a
  cross-source zap that changes either forces a rebuild (`rebuildEngineForZap`); otherwise it's a
  plain `engine.load(url, subtitles)` on the running engine — the cheap path, and the common one
  (same-source zapping never changes headers or preset). External subtitle sidecars are always
  cleared (`subtitles = emptyList()`) — a zapped channel's contract carries none, and keeping the
  launch channel's would attach the wrong files.
- **A rebuild un-adopts an adopted engine first**, via
  `SharedEngine.invalidateFromFullscreen(unsupported = false)` (the mpv fallback passes `true`) —
  the same shape `fallbackToMpv` already uses — rather than a bare `release()`, because the preview
  still believes it owns that engine; releasing it behind the holder's back would leave the exit's
  hand-back giving a dead object to `fullscreenDetached()`. It keeps `DebugCounters.exoEngines`/
  `sharedEngineLive` balanced: release decrements, the fresh engine's constructor increments.
  **The engine kind is preserved across a rebuild** (mpv stays mpv, ExoPlayer stays ExoPlayer) —
  falling back to mpv is a one-way, per-session decision about what this device can decode, and a
  zap is not new evidence about that.
- **Every watchdog counter resets to a clean sheet**: `frameLiveness.reset()` — deliberately
  `reset()`, never `armHandoff` — because the surface did not change and no earlier frames say
  anything about the new decoder; `playbackStats.reset()`; `handoffRebuilds`, `stalledSinceMs`,
  `lastReconnectMs`, `reconnectAttempt` and `stallKind` all cleared. A zap is a deliberate stop, not
  a drop, so the new channel gets a full stall threshold and a full backoff budget, exactly like
  the Dart spine's own re-arm.
- **A VOD step is a zap with two extra fields.** The same `zapTo` carries a film step (no channel
  fields), and `applyZap` then keeps what belongs to the *viewing session* rather than to the file:
  the viewer's **speed** (`uiState.speed` is carried into the reload; a live zap still resets catch-up
  speed to 1×) and the incoming title's **saved position** (`resumeMs`, applied with the same
  post-load `seekTo` the launch `EXTRA_RESUME_MS` uses — ExoPlayer remembers a seek issued right after
  load/prepare). Both log one line each (`zap kept vod speed=…`, `zap resumed vod positionMs=…`), so a
  "it went back to 1×" or "it started from the beginning" report is answerable from the export.
- **Presentation fields** (title, source name, channel name/number, EPG now/next, `canFavorite`/
  `isFavorite`, aspect) are applied from the payload, and `SharedEngine.noteFullscreenZap` keeps the
  shared engine's adoption key (`url`/`headers`/`preset`) in step — a no-op after a rebuild, which
  has already un-adopted.
- Logs one credential-free, exportable line: **`zap applied rebuilt=<bool> adopted=<bool>`** — the
  locator and headers are never logged, matching every other playback log line.

**Watchdog stand-down.** `setZapBanner`'s `settling` flag is mirrored into `zapSettlingSinceMs`;
while it is set, both the stall poll and the reconnect check (`zapSettlingNow`) return early, the
same shape as the existing `resolveGate.inFlight` early-return — the stream a reconnect would
target is one Dart is deliberately replacing. The stand-down is bounded by `ResolveGate.TIMEOUT_MS`
(read from `zapSettlingSinceMs`), so a `settling` push whose settled follow-up never arrives expires
back into ordinary watchdog coverage instead of wedging it for the rest of the session.

**Favorite star: two idempotent reports, not one.** Pressing the star locally toggles
`uiState.isFavorite` **and** sends it live (`nativeZap "favorite:0"`/`"favorite:1"`) so a session
that has since zapped away updates the channel actually being toggled, not the one the Activity
launched on. The close-time `RESULT_FAVORITE` reply stays — it's the only report guaranteed to
survive a kill — and Dart applies both against whichever channel is current when it hears them.
Both reports are **absolute, not a toggle**, so replaying either one twice is a no-op and the two
can never disagree with each other.

**Banner UI** (`PlayerControls.kt`). `ZapBanner` occupies the same bottom-bar slot the live EPG
strip/channel-identity row use, shown only while the transport chrome is hidden
(`state.showZapBanner && !state.controlsVisible` — the two are mutually exclusive by that gate, but
their fades overlap, so the ordinary bottom bar — which carries the same information plus the
controls — is drawn on top when both are mid-fade). It fades on its own `ZAP_BANNER_VISIBLE_MS`
(3 s) timer, restarted on every push via `zapBannerAtMs`, deliberately independent of
`controlsVisible` — the banner is the only acknowledgement a keypress gets while the chrome is
hidden, which is exactly when zapping happens. It reuses two pieces rather than drawing its own
layout: `ChannelIdentityRow` (the half-typed digit readout, `<number> · <name>`, and a trailing
transient message or launch-range position) and `LiveEpgStrip` — the same widgets the ordinary
bottom bar now also draws (`BottomBar` renders `ChannelIdentityRow` only when
`state.showsChannelIdentity` — a number, digits, or a message — so a session that never zaps
renders exactly as it did before Phase 2). One consequence worth remembering when testing: a
channel's **number only appears after the first cursor move** — `channelNumber` is null until a
`setZapBanner`/`applyZapBanner` push sets it, and none is sent at tune-in, so opening a channel
directly (no zap yet this session) shows the plain title until the first Up/Down/digit press.

### The quick list (Phase 6 — Dart side, the shared Flutter overlay, the Linux Lua OSD)

**Implemented in Dart, on the shared Flutter overlay (Phase 6a), on Android (Phase 6b, "Android's
quick list" below), on the Windows native HWND surface (Phase 6c, "The quick list on the native HWND
surface" under "Windows") and on the Linux Lua OSD (Phase 6d, under "Linux"), all against the frozen
payload below.** The quick list is the browsable list the fullscreen live player opens over the
video — Left (chrome hidden) or `GUIDE`.

#### A mode stack, not a three-column panel

One list widget showing one of three modes:

| Mode | Rows | Right | OK | Left / Back |
| --- | --- | --- | --- | --- |
| `categories` | the range's categories, led by an "everything" row (id `''`) | pick it | pick it | close |
| `channels` | the current zap range, each with a now-playing secondary line | that channel's schedule | **zap to it** and close | categories |
| `schedule` | that channel's guide for **today** | play (same as OK) | past + archive → catch-up; otherwise play the channel live | channels |

A column layout was rejected: three lists at once is not legible on a 4:3 GDI overlay or in mpv's
OSD, and it would need its own cross-pane focus rules on top of the ones docs/tv-navigation.md
already records. A stack needs one cursor and one rung-per-press rule, which is the shape the Back
ladder already uses everywhere else in the app.

**It opens on the `channels` mode, cursor on the channel actually playing.** That is the rung the
user wants nine times out of ten, and it is the only one that needs no fetch at all — the range is
already in hand, so the list draws on the same frame as the keypress.

**A long press on the Android channel-list button opens `categories` instead** (`zap:categories`),
preselected on the current range's category. It is the same list, one rung up: the touch surface's
substitute for the Left key that would have taken a remote there.

**On Android a tap outside the panel dismisses it.** Dart owns the list, so the panel reports the
tap as `zap:close` (the same command the header's close button sends) rather than hiding itself —
one list, one owner, and a closed list is still pushed so no frame can be left drawing one. The
panel swallows taps that land on it, so only a tap on the picture outside closes it.

#### Re-ranging

Picking a category **replaces the list Up/Down walks**, not just the list on screen. The quick list
is the only way to change the range without leaving the player, and a cursor that can move
somewhere Up/Down then refuses to follow would be two cursors over two different lists — exactly
the "which list am I in" confusion a single selection model exists to avoid. Consequences, all
deliberate:

- **An empty category is refused, not applied** (a banner message instead). A session with no
  entries has no channel to be on, and `LiveZapController` asserts a non-empty range.
- The playing channel is tracked as a **value** (`_playingEntry`), not an index, because a re-range
  renumbers everything. `playingIndex` becomes `-1` when the new range doesn't contain it; playback
  is untouched either way.
- **The tab follows the range back.** `ZapRecall` already carried the range; on return the channel
  list reads it (`LiveZapController.reRanged` + `rangeCategoryId`) and, when the session's list
  left the group it launched from, switches its own filter to that group before restoring the row
  (`liveTabCategoryForZapRange` maps the quick list's vocabulary back: `''` → "All channels",
  `zapsrc:<id>` → the cross-source view, `multi:<ids>` → the live multi-select filter). Without it,
  Back landed in the group the tab had *before* the player opened and, since the watched channel is
  not drawn there, on the first row of that old group.
- **A union filter is a range with an id of its own.** When the live tab is showing several
  categories, the session's range carries `multi:<sorted ids>` (not `''`), so the quick list's
  categories rung opens on a **row for that union** — titled with the same `Sports + News` /
  `Sports + 2 more` label the zap banner uses — instead of highlighting "All channels" with no row
  for what the session was walking. Picking it re-ranges to exactly those categories (hidden ones
  excluded, catalog order), and Back on the tab restores the union rather than clearing it.
- "Last channel" is likewise a channel — **plus the range it was played from**
  (`_previousRange`, rotated with `_playingRange` on every settle). Recalling a previous channel
  that has fallen outside the current range **restores that range with it** (never a widened one),
  so Up/Down afterwards walk the list the user was in when they last watched it. It used to be a
  no-op there, which made the key dead after any cross-category or cross-source pick — exactly
  the pick it exists to undo.
- **"Last channel" outlives the session.** A controller lives exactly as long as its route, so
  the key used to be dead in every session that hadn't zapped yet — fullscreen A, Back to the list,
  fullscreen B, and Right did nothing. The ending controller's `recall` (a `ZapRecall`: the channel
  it ended on and the one before, each with its range) is kept by `channel_list_screen`
  (`_zapRecall`, recorded only once the route was actually pushed, dropped when the repository
  changes) and seeded into the next controller: its previous channel is the one the last session
  ended on — or, when relaunching that same channel, the one it watched before it.
- **The player never reaches back into the channel list mid-session**; the range lives entirely in
  the session. Only on return does the list follow a re-range (see "Selection restore" above).

**The cross-source Favorites range has no provider categories**, so its top mode lists the
**owning sources** instead (`Favorites · All sources`, then one row per contributing source). That
grouping is derived from rows already in hand (no query, no provider round trip), it is the only
grouping the view itself draws (the per-row source chip), and narrowing to one provider's
favorites is a range a user can plausibly want. Offering the *active* source's categories there
would be incoherent — most rows in the range don't belong to it.

#### Catch-up leaves the session; it does not play in place

OK on a **past** programme of a channel with `hasArchive` sets `LiveZapController.pendingCatchup`,
closes the list and calls `onExitRequested` (wired to `PlayerScreen._back`). The channel list reads
`zap.pendingCatchup` after its `navigator.push` returns — after the preview return leg, before
`zap.dispose()` — and opens it through the shipped `_playCatchup`, now taking the **owning**
repository/config so a cross-source row resolves through its own provider.

Playing catch-up in place was rejected. Catch-up is VOD-shaped — a seek bar, no live reconnect
watchdog, its own iOS engine key (`catchup:<id>`), no zap range — so switching to it on a live
route would mean reconfiguring the watchdog, the overlay, the one-shot HDR escalation and the
native surface mid-session, which is "the surface never changes on a zap" stood on its head.
Ending the session costs one route transition and reuses a path that already works on every
platform.

#### While the list is open, it owns navigation

Nothing changes channel except an explicit OK on a row. `handleCommand` routes the whole vocabulary
through `_handleQuickListCommand` while open:

- `channelUp`/`channelDown` (the **dedicated** keys, `CHANNEL_UP`/`PAGE_UP`/…) move the cursor by
  one row *in list order* — "the next channel" is the next row down, exactly as it is for playback.
  The **D-pad arrows** instead send `zap:move:∓1`, because Up on a list on screen must move the
  highlight up. Both rules live in Dart; the surfaces send the key they were pressed.
- `previousChannel` is consumed and inert — recall is a channel change, and the list is open
  precisely because the user is choosing one deliberately.
- **Digits move the cursor instead of zapping** (channels mode only; dropped in the other two). The
  list is on screen, so the pick is confirmed by OK rather than applied behind it. A miss still
  reports "No channel N".
- `favorite:0|1` still acts on the **playing** channel — the star on the chrome behind the list,
  not the row under the cursor.
- The **cursor clamps at both ends; it never wraps.** Deliberately unlike the player's Up/Down
  (which wrap, because a bare video has nothing to escape to): a list has visible ends, and
  `zap:move` carries an arbitrary signed delta, so wrapping a 250k-row list on a page key would be
  a jump the opposite key cannot undo.
- The **zap banner yields to the list** (`_zapBannerVisible` returns false while it is open). Both
  live in the lower-left, and drawn together they would print the cursor's channel twice, from two
  different cursors.

#### Fetches are generation-guarded

`_listGeneration` is bumped by every mode change, open and close; a fetch that returns against a
stale generation is dropped (CLAUDE.md, "Async publishes are generation-guarded"). A **failed**
fetch degrades to an empty list with an `emptyLabel`, never a throw — a quick list that can crash
the player is worse than one that says "No guide for today".

#### The frozen native contract

**Outbound: `setQuickList`** — a method call on `iptvs/native_hdr_player` (Android/iOS and the
Windows native HWND, alongside `setZapBanner`), and on Linux a **`quickList` sibling object** on
the existing `iptvs-state` push (a sibling of `zap`, not a field inside it: the two describe
different things and carry colliding key names). Pushed on every controller notification, through
the same fire-and-forget, `MissingPluginException`-tolerant path the banner uses. Built by
`LiveZapController.quickListPayload()` (`ZapQuickListState.toPayload`, `lib/player/zap_quick_list.dart`).

| Key | Type | Meaning |
| --- | --- | --- |
| `open` | bool | Draw the list. **`false` is a tear-down instruction, not an absence** — a closed list is still pushed. |
| `mode` | string | `categories` \| `channels` \| `schedule`. |
| `heading` | string | Panel title: the source (categories), the category (channels), the channel (schedule). |
| `rows` | list | The window — at most `kZapWindowRows` (40) rows, see below. |
| `selectedIndex` | int | Cursor position, **absolute** (an index into the full list). |
| `windowStart` | int | Absolute index of `rows[0]`. `windowStart ≤ selectedIndex < windowStart + rows.length` whenever `total > 0`. |
| `total` | int | Size of the full list. Up to 250k — never shipped, only counted. |
| `loading` | bool | A fetch is in flight. |
| `emptyLabel` | string, **optional** | What to draw instead of rows when `total == 0` and nothing is loading. Absent while loading or non-empty. |
| `revision` | int | Bumped on every change (`LiveZapController.bannerRevision`), so a renderer can restart an animation on a real update rather than an identical re-push. |

Each row:

| Key | Type | Meaning |
| --- | --- | --- |
| `index` | int | **Absolute** index in the full list — so a renderer can draw a position readout or scrollbar without windowing maths. |
| `id` | string | Stable identity within the mode: a category id (`''` = the "everything" row), a channel id, or a programme's start in epoch ms as a decimal string. Opaque; it exists so a pointer/touch tap can name a row rather than an index that may have moved. |
| `label` | string | The main line — already formatted (`12 · BBC One`). |
| `kind` | string | `category` \| `channel` \| `programme`. |
| `secondary` | string, **optional** | The dimmer line: the channel's now-playing title (falling back to its **source name**, which on a cross-source range is what tells two identically named rows apart), or a programme's `HH:mm – HH:mm`. |
| `badge` | string, **optional** | `ON NOW` \| `CATCH-UP`. |
| `selected` | bool | The cursor is here. |
| `playing` | bool | Channels: the channel actually playing. Categories: the category the range currently reflects. |
| `archive` | bool | Schedule: activating this row starts catch-up. |
| `past` | bool | Schedule: already ended. |
| `live` | bool | Schedule: on air now. |

**Every string is final copy.** Times are preformatted (`zapTimeLabel`/`zapTimeRangeLabel`, the same
`HH:mm` and en dash the live EPG strip uses) and every state a renderer might re-derive from
timestamps is a flag, so the four renderers cannot disagree the way badge labels and the "Go to
live" chip once did. A renderer prints; it never formats, never re-derives, never paginates.

**Why a window rather than the whole list:** a launch range is routinely the whole catalog, and
shipping 250k rows to Kotlin/C++/Lua once per open is not something a set-top box can afford. 40
is comfortably more than any surface draws at once, so the cursor can be walked — and paged —
without a round trip in the common case, while the payload stays a few kilobytes at any range
size. `zapWindowStart` centres the cursor and clamps at both ends; it is pure and pinned at every
edge by `test/zap_quick_list_test.dart`, because a window that misses the cursor draws a list with
no visible selection, which on a remote is indistinguishable from a frozen screen.

**Inbound**, through the existing `parseZapCommand` vocabulary (one new string):

| Command | Closed | Open |
| --- | --- | --- |
| `zap:list` | open the list (channels mode, on the playing channel) | consumed, no-op |
| `zap:close` | consumed, no-op | close |
| `zap:move:±n` | **not consumed** (the surface keeps its own key) | move the cursor by n, clamped |
| `zap:activate` | commits a pending digit buffer, else not consumed | OK on the selected row (see the mode table) |
| `zap:descend` (**new**) | **not consumed** | one rung down the stack |
| `zap:back` | clears a pending digit buffer, else not consumed | one rung up; at the top, close |
| `zap:up` / `zap:down` | channel up/down | cursor ∓1 **in list order** |
| `zap:prev` | last-channel recall | consumed, inert |
| `zap:digit:N` | number entry → zap | number entry → move the cursor (channels mode only) |
| `favorite:0\|1` | the playing channel | the playing channel (unchanged) |

`zap:descend` is separate from `zap:activate` because the two diverge on exactly one rung — in the
channels mode OK *plays* while Right opens the schedule — and giving Right its own string keeps
every surface mode-blind.

#### The opener in the control row — one slot on every surface

Keys are not the only way in. Every surface draws a **quick-list button** in the player's control
row, in the same slot: **immediately left of the "Go to live" chip**, which itself sits left of the
favorite star (Kotlin's `RightCluster`, the Windows GDI `BottomLayout::quick_list`, the shared
Flutter `cluster`, the Lua OSD's right-to-left cluster). Shown only when the stream is **live and
the route has a zap session**; ordinary control-row button geometry (44x40 r12 / 44 dp, the same as
every other button in the row); a focus stop like the star wherever the surface has a focus ring.
The accent tints **nothing** here: it opens a panel rather than carrying state, which is what the
star's accent means.

**One picture per icon set, one meaning** — the channel list: Material `format_list_bulleted` on
the shared Flutter overlay, Compose `Icons.AutoMirrored.Filled.List`, U+E2B8 in the Lua OSD's
vendored `MaterialIcons-Regular.otf` cmap (verified as `format_list_bulleted_baseline`), and MDL2
`\xE8FD` in the GDI overlay. The **bolt** belongs to the zapping *modes* instead — not to the
button that opens the list.

**All four surfaces now carry the two mode toggles**, Android first: a shuffle (random zapping,
`zap:random`) and a bolt (auto-switch, `zap:auto`), each **filled with the accent colour while its
mode is on** (white glyph on the accent — the "pressed" look, not the dim open-panel tint). On
Android's Compose overlay focus is a white 2 dp ring on **every** button/chip (the focused chip lifts
to neutral `PanelHi`), while an enabled random/auto-switch toggle is filled with `accentFill` and a
white glyph regardless of focus — focus and on/off therefore stay independent and readable while the
remote rests on the button. The
shared Flutter overlay draws them from `onZapRandom`/`onZapAuto` and reads the state back from
`ZapBannerState` (it used to only *report* the modes — a shuffle marker and the countdown chip — so
on Windows SDR and on Linux neither could be turned on with a pointer); the Windows GDI overlay
mirrors them from `setZapModes` and puts both on its focus ring, so a keyboard-only user is not
forced to know Ctrl+R/Ctrl+Z. The bolt's **long press** opens the pace menu on Android only; on the
desktop overlays the pace stays in Settings.

**Three of the four only open; Windows toggles.** Android, Linux and the shared Flutter overlay
send `zap:list` and stand the chrome down as the list opens, so the button is off screen while
the list is up and can never be pressed twice (the Flutter one is wired to the same
`_toggleQuickList` handler as `G`, which is why it is described as an opener in practice rather
than in principle). The Windows GDI button sends `QuickListToggleCommand()` — `zap:list` or
`zap:close` — because that surface deliberately leaves its chrome up, so the button stays under
the pointer and is the only mouse-only way to close a panel that is not a hit target. Either way
the command goes through the one shared vocabulary, so there is one path and one set of rules
whether it came from a key, a remote or a click.

It exists because the list was otherwise unreachable without a keyboard or a remote — a mouse or a
finger had no opener at all. Desktop tooltips read **"Channel list (G)"**, naming the key the same
surfaces bind (see "Live zapping"); touch drops the key hint.

How each surface knows whether to draw it — all four fail closed, so a build that is never told
simply offers no button: the Flutter overlay takes `zapEnabled` from `PlayerScreen`
(`_zap != null && _isLive`); **Android** reads `EXTRA_ZAP_ENABLED` on the open Intent, from a new
`zapEnabled` key on the `open` payload (`widget.zap != null`), applied on the fresh *and* adopted
state paths; **Windows** reads a `zapEnabled` key on `setControlState` (it has no `open` payload)
into `NativeControlState::zap_enabled`, and `ZapActive()` is `is_live && zap_enabled`; the **Lua
OSD** reads the **presence** of the `quickList` block on the `iptvs-state` push (Dart pushes
`{open: false, …}` throughout a zapping session and nothing at all off one), so the Linux half of
the frozen contract gained no field. Pinned by
`test/player_overlay_test.dart` (slot order, absence on VOD/no-zap, the tap) and
`linux/mpv/overlay_layout_test.lua` (the same three).

#### The shared Flutter overlay's view

`EmbeddedPlayerControls._quickListPanel` draws it from `ZapQuickListState` and nothing else — no
controller, no repository, no `SourceConfig` — the same arrangement `ZapBannerState` uses, and what
keeps `player_overlay.dart` and `test/player_overlay_test.dart` libmpv-free. A left-anchored panel
banded between the top and bottom insets, `AppColors.panel` at 0.96, the info-panel radius.

**Opening it stands the chrome down**, one-shot on the closed→open edge in `didUpdateWidget` —
the same rule and the same edge-triggering as Android's `applyQuickList` and the Lua OSD's
`iptvs-state` handler, and for the same reason: the list draws over the bars and claims the
arrows and Back whatever the chrome is doing, so a control row left up behind it strands the
D-pad on a button no arrow can walk away from.

It is a **selection model and a readout, never a focus target** (docs/tv-navigation.md): rows are
not focusable, the cursor is one index, and the keys belong to the route's own `CallbackShortcuts`
— exactly as the zap banner does, and the only arrangement that works over rows windowed out of a
250k-row range. The row extent is explicit (`kQuickListRowExtent`, 56, scaled with the text scale
up to 1.6x) so the reveal is exact `index * extent` arithmetic, and the row's text sits in
`ClipRect` → `OverflowBox` so a `RenderFlex` overflow is structurally impossible whatever the font
metrics do — the same split the live tab's fixed-extent rows use, swept with the real Inter font in
`test/layout_overflow_test.dart`. The selection ring is a `foregroundDecoration`, never a laid-out
border. On a pointer platform the panel is a **dismiss target**: its fill (`BoxDecoration` with a
colour) absorbs hits across the whole rect, so a press the rows do not claim — the heading, the
padding, the empty/loading body — closes the list (`zap:close`), and so does a press on the exposed
video behind it (the background tap, which otherwise reveals chrome). Its **rows** are the pointer
targets that select: `zapQuickListRowMoveDelta` then `zap:activate` for a click (the keys' OK
verbatim), `zapQuickListWheelDelta` (`kZapWheelRows`, 3) for a notch, which moves the cursor and
never plays — and the notch is **claimed** through `PointerSignalResolver.register`, because a
`Listener.onPointerSignal` is a `void` callback and the enclosing `ListView` would otherwise scroll
on the same notch, so the wheel re-centred the cursor while the page scrolled underneath (the "list
jumps on every notch" report). Rows only build that handler when `onQuickListCommand` is wired, and
the whole thing is skipped in `touch` mode (rows inert, outside-tap left to the touch Back ladder).
The `zap:move` is dropped by the controller when it is 0, so a click on the row already under the
cursor sends the activation alone rather than needing a special case.

#### Android's quick list (Phase 6b)

**Implemented; on-device validation pending.** The Activity is the second renderer of the frozen
payload above, and it holds no list logic of its own: it parses one push, draws the window, and
sends keys back.

**Routing and parsing.** `setQuickList` arrives on `iptvs/native_hdr_player`, which
`MainActivity` owns once per process, so it forwards to `HdrPlayerActivity.instance` exactly as
`setZapBanner` and `zapTo` already do — including the **closing** push, since `open:false` is a
tear-down instruction rather than an absence. `HdrPlayerActivity.applyQuickList` parses it with
`QuickListState.fromPayload` (`player/QuickListState.kt`), a pure, Android-free parser pinned by
`QuickListStateTest`. It **never throws** — it runs on a platform-channel payload, and a quick
list that can crash the player is worse than one that draws nothing — and it maps rows
**positionally, never dropping one**, because the highlight is drawn at
`selectedIndex - windowStart` and a dropped row would silently move it onto a different channel.
A window that doesn't contain the cursor draws **no** highlight (`selectedInWindow == -1`) rather
than one in the wrong place.

**Opening it takes the screen from the chrome.** `applyQuickList` sets `controlsVisible = false`
on the open transition (which also closes any menu and the info panel, through the overlay's
existing `controlsVisible` effect). That is not cosmetic: the list claims the D-pad at the
Activity boundary whatever the chrome is doing, so leaving the control row up would leave a
focused Compose button on screen that no arrow key can walk away from — the stranding "Go to
live" once caused. For the same reason the root overlay's reveal-on-any-key `onPreviewKeyEvent`
and the touch-to-reveal tap layer both stand down while the list is open. The **banner yields to
the list** in two places, not one: Dart stops pushing it, and `PlayerUiState.showZapBanner` also
reads `!quickList.open`, so the two can't disagree across a frame of wire latency.

**The control-row opener.** `RightCluster` draws it immediately left of "Go to live"
(`Icons.AutoMirrored.Filled.List`, content description "Channel list"), gated on
`PlayerUiState.showQuickListButton` — `isLive && canZap && !inPip`. `canZap` is seeded from
`EXTRA_ZAP_ENABLED` on the open Intent, which `MainActivity` fills from Dart's new `zapEnabled`
key on the `open` payload (`widget.zap != null`), and it is applied on **both** the fresh-state
and the adopted-state paths — an adopted preview state was born faceless and carries the
previous session's value. It fails closed: an older Dart build that doesn't send the key simply
offers no button, never one that does nothing. That last point is the reason for the gate at all
— a live route opened *without* a controller (the EPG grid's own play path) has Dart decline
every zap command.

It sends plain **`zap:list`, never `zap:close`** (through the same `PlayerCallbacks.onZapCommand`
path the pointer-driven quick-list rows use), because `applyQuickList` stands the chrome down on
the open edge: the button is off screen for as long as the list is up, so a second press is
impossible and Back is what closes it. Only the Windows GDI button toggles, and only because that
surface keeps its chrome up — see "The quick list on the native HWND surface (Phase 6c)".

**The key policy** (`ZapKeyPolicy.decide`, now taking `quickListOpen`). With the list open the
arrows are claimed **regardless of `controlsVisible`** — the chrome gate exists to leave the
control row its keys, and the list has already taken the screen from the control row:

| Key | With the list open | Repeat |
| --- | --- | --- |
| D-pad Up / Down | `zap:move:-1` / `zap:move:1` (the *highlight*, so the opposite sign to the channel keys) | Passes through |
| D-pad Left | `zap:back` | Swallowed |
| D-pad Right | `zap:descend` | Swallowed |
| OK / Enter / numpad Enter | `zap:activate` | Swallowed |
| Back | `zap:back`, ahead of the player's own ladder | Swallowed |
| `GUIDE` | `zap:close` (it is the one **toggle**, chrome-independent) | Swallowed |
| `CHANNEL_UP/DOWN`, `PAGE_UP/DOWN`, `LAST_CHANNEL`, digits | unchanged — Dart re-reads them with the list open | unchanged |
| anything else | not claimed: the list is a readout over a running player, not a modal | — |

`quickListOpen` is read from the parsed state **plus an optimistic mirror**
(`zapQuickListOpenOptimistic`), the same shape and for the same synchronous reason as the digit
mirror: the authoritative answer is a frame or two behind the key that asked for it, and the next
key's meaning turns on it (Left opens the list, then Left ascends its mode stack). Only the two
unambiguous commands move the mirror — open and close. `zap:back` and `zap:activate` deliberately
do not, because whether either of them closes the list is a question about a mode stack only Dart
holds.

**Back is on the ladder here, unlike the digit rung.** `nextPlayerBackAction` gained a
`quickListOpen` top rung returning `PlayerBackAction.QuickListBack`, which the Activity answers by
sending `zap:back`. The digit rung stayed out of the ladder because a *gesture* Back has no digit
buffer behind it; a gesture Back with the list open has something visible to close, so leaving the
list out would make it uncloseable on a phone using gesture navigation. There is still no double
peel: `ZapKeyPolicy` claims a key Back outright while the list is open, so `handleSystemBack` never
runs for that press. Pinned by `PlayerBackPolicyTest`.

**The view** is a second mode of the existing `ListMenu.kt` panel primitive — the same surface
colour, corner radius, header type and row rhythm — and the difference from the track menus beside
it is the one that matters: `ListMenu`'s rows are **focus targets**, `QuickListPanel`'s are not.
A track menu has five rows; this one draws a window of at most 40 cut from a range that is
routinely the whole catalog, so a row outside the window does not exist to focus and the cursor
cannot be a focused node (docs/tv-navigation.md, "The in-player quick list"). A left-anchored
panel (`PlayerDimens.QuickListWidth`) banded between the safe-drawing insets, a `LazyColumn` of
fixed-height rows (`QuickListRowHeight`, 56 dp — the Flutter overlay's `kQuickListRowExtent`), the
highlight at `selectedInWindow`, and a scroll that only animates when the cursor has actually left
the visible range (scrolling on every push would fight a user paging with a held key). **The first
layout is already at the cursor**: the `LazyListState` is created with
`initialFirstVisibleItemIndex = cursor - 2`, and the follow-up effect jumps (`scrollToItem`) rather
than animates whenever nothing is laid out yet or the panel switched rung (channels → schedule),
because an animation from the top made every open read as "channel 1, then a long scroll to the
channel that is playing". Rows carry
the payload's label and second line, the `ON NOW`/`CATCH-UP` badge chip, a play glyph on the
playing row, a history glyph on an archive row, and a dimmed label on a past one — all printed,
never derived; with no `emptyLabel` there is nothing this side is entitled to say. The one
computed thing is the `n/total` position readout, which the contract sets `index` aside for.
A **pointer tap** on a row sends `zap:move:<delta>` then `zap:activate` (`PlayerCallbacks.
onZapCommand`) rather than activating directly — one path, one set of rules, and the cursor stays
Dart's to move.

**On a touch surface the panel is the whole list, and it closes with a button.** `kZapWindowRows`
(40) exists because a *cursor walk* never needs more than a screenful, but a finger scrolls the
`LazyColumn` itself — so a window cut around the cursor stopped dead at its edge with hundreds of
channels still below it, reported as "the channel list hits a wall, practically unusable". The
window size is therefore a controller field (`LiveZapController.windowRows`), set by
`channel_list_screen` to the whole range (capped at 4000) when the device is a handset
(`Platform.isAndroid && !isTelevision`, or iOS) and left at 40 for TV/desktop, where the cursor
walks and the payload stays a few kilobytes. Free scrolling then works with no drag-to-cursor
mapping at all. The header also carries a **close (X) button** off TV: Back works
(`PlayerBackAction.QuickListBack` → `zap:back`), but on a phone that means summoning the system
gesture bar over a fullscreen picture first, which is not a control.

### Shared Flutter overlay banner (Phase 3)

**Implemented.** The embedded surface (and, since it's the same media_kit `_player`, the Windows SDR
preview→fullscreen path) now draws its own zap banner, in `player_overlay.dart`.

**`ZapBannerState`** is a pure `@immutable` value object — no `LiveZapController`, no
`SourceConfig` — built fresh by `PlayerScreen._zapBannerState()` from the controller's cursor
snapshot (`current`, `cursorEpg`, `bannerRevision`, `digitBuffer`, `message`, `index`/`entries`)
every time the controller notifies. Keeping it pure and dependency-free is what lets this file and
`test/player_overlay_test.dart` stay libmpv-free, exactly like `EmbeddedControls` does for ordinary
playback state. `identityLabel` (`12 · BBC One`, or just the name, or null) and `showsIdentity`
mirror Kotlin's `channelIdentityLabel()`/`showsChannelIdentity` field for field.

**`LiveZapController` grew two members purely for this:** `bannerRevision` (an int bumped in
`_notify()` on every notification — the Dart mirror of Kotlin's `zapBannerAtMs`) and `cursorEpg`
(`catalog.epgFor(current)`, the **cursor's** now/next, as opposed to the existing `epg` getter which
stays on `playing` until the settle catches up). The banner reads `cursorEpg`, never `epg` — that is
the whole reason a held key's banner can show where it's got to before anything actually resolves.

**Placement and lifecycle**, in `EmbeddedPlayerControlsState`:

- The banner sits in the bottom-bar slot as a small floating card (`AppColors.panel`, r14, the
  info-panel radius), built from exactly two existing pieces rather than a layout of its own — the
  shared `_zapIdentityRow` (also drawn in the ordinary bottom bar, gated on `showsIdentity` there
  too, so a session that never zaps renders unchanged) and `_liveEpgStripFor` (the same body
  `_liveEpgStrip` calls, now parameterised on a programme pair so it can take the **cursor's**
  guide instead of `widget.epgNow`/`epgNext`).
- **Visible** requires all of: a live route with a non-null `zap`, chrome hidden
  (`_zapBannerVisible`, mutually exclusive with the ordinary bars the same way Kotlin's are), and
  either the plain 3 s dwell timer still running or a mid-interaction state that outlives it
  (`ZapBannerState.outlivesTimer` — a half-typed digit buffer or a transient message, matching
  Kotlin's extra clause on `showZapBanner`).
- **The dwell timer is keyed on `revision`, not widget identity**: `didUpdateWidget` restarts it
  (`_armZapBanner`) whenever `zap!.revision` changes, so a held key produces a fresh revision on
  every repeat and the banner never has a chance to time out mid-hold — the Dart mirror of Kotlin's
  `LaunchedEffect(state.zapBannerAtMs)`.
- **The dwell timer deliberately does not go through `appMotion`.** `appMotion` returns
  `Duration.zero` under the OS "remove animations" accessibility flag, which would make the banner
  vanish the instant it appeared — a dwell time is not a transition and must survive that setting
  intact. Only the fade (`AnimatedOpacity`'s `duration`, 180 ms) goes through `appMotion`.
  `EmbeddedPlayerControlsState.kZapBannerVisible` (3 s) is the Dart mirror of Kotlin's
  `ZAP_BANNER_VISIBLE_MS` and the Lua OSD's `ZAP_BANNER_VISIBLE_S`.
- **The banner widget is always a `Positioned` child, even when there is nothing to draw** — a
  `Positioned(child: SizedBox.shrink())`, never a bare `SizedBox.shrink()` conditionally omitted
  from the tree. This `Stack`'s other children (the top/bottom bars) are all `Positioned`, and a
  `RenderStack` with *no* non-positioned children sizes itself to fill its incoming constraints; the
  moment one non-positioned child appears — even a zero-size one — it switches to sizing itself from
  its non-positioned children instead, collapsing the whole `Stack`, bars included, toward zero.
  It's also `IgnorePointer`, so it never steals a tap meant for the background reveal layer while
  faded out.
- The channel logo reuses the same `CachedNetworkImage` + `logImageFailure` + fallback pattern every
  other logo call site in the app follows, and the same test seam: `debugDisableNetworkChannelLogos`
  moved from `live_tab_view.dart` to `widgets/image_utils.dart` (re-exported from its old home so
  existing importers keep compiling) precisely because the banner needed it too.

Zero behaviour change for a session that never zaps: `zap` is null off any route without a zap
controller (VOD, catch-up), the identity row in the ordinary bottom bar only ever rendered when
`showsIdentity` — which needs a cursor move, a digit, or a message, none of which happen without
zapping — and the banner itself never builds real content when `zap` is null.

## PiP note

When `HdrPlayerActivity` enters picture-in-picture it is reparented into its own **pinned task**,
so `moveTaskToBack()` from the player would hide the PiP window itself (black screen). To show the
launcher behind the PiP window it instead calls `MainActivity.instance` (a `WeakReference`
companion) to move the *main* task back.

The PiP window's transport is the system menu plus `PictureInPictureParams.setActions`: play/pause,
previous, next and mute, built in `pipParams()` as `RemoteAction`s whose `PendingIntent`s target
the non-exported `PipActionReceiver` (a `getActivity` intent would foreground the app). Previous
and next send the shared `zap:down`/`zap:up` vocabulary, so the route decides between live zapping
and VOD stepping exactly as the Windows mini bar does; mute refreshes the params so its icon
follows `PlayerUiState.muted`. Expand and close are the system's own affordances.

## Live auto-reconnect

A live stream that stalls (buffering) or drops (error/EOF) is reconnected by **reloading the
source** with capped backoff (≈8s stall threshold, ≤30s between attempts), surfacing a
"Reconnecting…" indicator until playback resumes — VOD is untouched (it keeps the manual
error/Retry overlay). On the Dart watchdogs a reload **re-resolves the stream first** when the
caller wired `PlayerScreen.resolveAgain` (Stalker `create_link` tokens are single-use, so a
portal-side kill leaves the original URL permanently dead; falls back to the original URL when
unwired or the resolve fails). **On a zapping session, `resolveAgain` is `zap.resolveCurrent()` and
re-resolves the channel currently on screen, not the route's launch channel** — see "Live zapping"
above, including why the watchdog stands down entirely while a zap is settling. **A clean EOF is a
*level*, not an edge.** The `completed` listener and [reconnectMinGapMs] were mismatched: the event
is edge-triggered while the gap is not, so an EOF arriving inside the rate-limit window (a provider
cutting the link on a timer) was dropped and never reconsidered, and the buffering-gated poll only
read `buffering`, which is **false** at EOF — the stream stayed dead with no indicator and no
further attempt. Dart now keeps `_endedPending`, cleared only when a reload actually fires or the
stream is replaced, and the poll treats `buffering || endedPending` as stalled, with the ended case
at threshold 0 (`shouldReloadStalledLive`, pinned in `reconnect_policy_test.dart`). The reconnect
line carries `kind=ended|buffering|error` and `ahead=<ms>` (durations only, no URL), so an export
can tell a cushion that was never built from one built and drained. **Four independent watchdogs**
because the platforms play through different stacks:

- **Android** in `HdrPlayerActivity` (its 500ms progress ticker watches `PlayerUiState`;
  ExoPlayer network errors that leave it idle trigger an immediate reconnect). **It watches three
  stall shapes, not two**: buffering, ended, and — since the Android TV handoff reports —
  **playing-but-not-rendering**. `isBuffering || ended` are *claims*, and the failure the handoff
  produces is precisely the one where the claim and the screen disagree: a decoder released and
  re-instantiated across the output-surface swap and still waiting for an IDR, or one holding a
  surface that no longer exists, sits in `STATE_READY` reporting `isPlaying` with the position
  advancing and nothing drawn. Every flag reads healthy, so nothing ever reconnected and nothing
  was ever logged — a permanent freeze. `FrameLivenessWatch` (`ReconnectPolicy.kt`, pure, pinned
  by `FrameLivenessWatchTest`) samples `PlaybackEngine.renderedFrameCount` on the same progress
  ticker (`PROGRESS_TICK_MS`, 500 ms outside a handoff window)
  and calls it stalled after `NO_FRAME_STALL_MS` (6 s) of a frozen counter while the engine claims
  health. It **fails inert three ways**: `renderedFrameCount` is -1 for any engine that can't count
  (mpv, and an audio-only channel, which has no video renderer at all); any not-healthy state
  resets the window rather than accumulating toward one; and **it only ever fires on a counter it
  has watched advance — or been given proof about** (`armHandoff`, below). That last one is the
  important one. A counter that has never moved is
  indistinguishable from a decode path that doesn't report one, and reconnect-looping a healthy
  stream every few seconds would be a far worse bug than the freeze this fixes — while nothing is
  lost by demanding proof, because a stream that renders *nothing* never leaves `STATE_BUFFERING`,
  which the buffering watchdog already owns. The shape this catches is the other one: a stream that
  *was* rendering (the preview) and stopped (the handoff) while still claiming to play. It also
  skips the stall threshold on firing — it has already waited out its own window while everything
  read healthy, so applying `STALL_RECONNECT_MS` on top would double it. Its reload
  **re-resolves first** through `withFreshLiveLocator`/`ResolveGate`
  (`android/.../player/LiveResolve.kt`) — a Stalker `play_token` the portal already killed can
  never work a second time — single-flight with "Go to live" (see "Android" above) and falling
  back to the held locator if the round trip times out or fails. **The first reconnect attempt is
  a reload on the current engine; from the second consecutive attempt it builds a fresh engine**
  (`ReconnectPolicy.shouldRebuildEngine`, `attempt >= 2`). On HLS streams a reload of an ExoPlayer
  that had stalled — or that never rendered after a zap — could stay in buffering indefinitely
  while leaving and re-entering the player started at once; rebuilding reproduces that fresh open
  without asking the viewer to back out. An adopted shared preview engine is replaced in place
  inside `SharedEngine` (`beginAdoptedRebuild` → `adoptRebuiltEngine`) so the preview keeps its
  stream and surface across the fullscreen return; the reloaded engine keeps the live audio level,
  aspect, headers, preset and proxy.

  **A decoder that is dropping frames is behind, not wedged, and must never be rebuilt.**
  `FrameLivenessWatch` originally judged liveness on `renderedOutputBufferCount` alone, which reads
  as *frozen* for a renderer that is decoding every frame and throwing some away to catch up. An
  Amlogic box on a 4K50 HDR10 HEVC channel produced exactly that, and the exported log makes the
  cost unambiguous: across three consecutive opens of one channel, the **only** one that did not
  fire a rebuild held `fps=49.3 dropped=+3`, while the session after a rebuild fell to
  `fps=28.8 dropped=+50` — and because the rebuilt codec belongs to the **shared preview engine**,
  the damage outlived fullscreen: between two rebuilds 14.8 s apart the engine rendered 174 frames
  and dropped 127 (11.7 fps against a 50 fps stream) through a window that was mostly the preview
  panel. That is one mechanism behind both Android TV reports — "the stream runs in slow motion"
  and "backing out leaves the preview crawling". So `sample` also takes `droppedFrames`, and
  **inside the handoff window** movement in *either* counter is progress.

  **That scope is load-bearing.** The handoff window asks "did the surface swap wedge the
  decoder?", and frames being dropped answers *no* — so the local rebuild, which cannot make a
  decoder faster, must not fire. Outside it the question is the older, broader one, "is anything
  reaching the screen?", and there a renderer discarding every output buffer as late while the
  audio clock runs on is a picture frozen indefinitely — the "sound fine, picture stuck" shape this
  class was written for — which a reload *does* fix by restarting at the live edge. Letting the
  dropped counter hold that longer clock open would have made the watchdog inert for its own
  founding case. Pinned both ways in `ReconnectPolicyTest`.

  The failure the class exists for is untouched: a renderer wedged by a surface swap decodes
  nothing, so neither counter moves. `-1` (an engine that can't report drops) leaves the old
  rendered-only judgement exactly as it was.

  **The proof rule had a hole, and it was in the exact case the class was written for.** When the
  handoff freezes the renderer *before it draws a single frame on the new surface* — three of the
  five frozen handoffs in the export above, one of them 11.2 s of black ending in the user pressing
  Back — the counter never moves under this watch's own observation, so it stays inert and the
  freeze is permanent. Yet the proof it was waiting for already existed: the preview had been
  rendering that same counter, on that same renderer, seconds earlier. So `HdrPlayerActivity` calls
  `FrameLivenessWatch.armHandoff(now, engine.renderedFrameCount)` when it adopts, handing it that
  count as the proof (a zero/-1 count is refused and reported as `armed=false` — inert rule 3 is
  unchanged for a cold open, an mpv engine, or an audio-only channel). Arming is also what
  justifies a shorter clock: for `HANDOFF_WINDOW_MS` (5 s) after the claim a frozen renderer stalls
  at `HANDOFF_NO_FRAME_STALL_MS` (3 s) instead of 6 s,
  because the ambiguity the long window is generous about doesn't exist here — the preview was
  demonstrably rendering, and the only thing that changed is which surface the decoder writes to.

  **Inside that window there are two clocks, not one, because the handoff fails in two shapes.**
  The longer one is the patience for a picture that hasn't arrived yet; once the *new* surface has
  drawn a frame of its own that latency has already been paid, and the only question left is
  whether a live stream which drew a frame a second ago and claims to be playing, unbuffered, has
  drawn another — at any broadcast frame rate it has drawn twenty-five. So `FrameLivenessWatch`
  switches to `HANDOFF_POST_FRAME_STALL_MS` (1 s) once the claimed surface has drawn
  (`markHandoffFirstFrame(now)`/`drewSinceArm()`). The post-frame shape is one hardware actually
  produced: armed at `ms=6`, one frame at `sinceClaimMs=251`, and the counter frozen at 64 from
  there on, with the old reload not firing until `ms=2014`. Because 1 s cannot be told from a
  single scheduling gap at the base 500 ms cadence, the Activity's progress ticker drops to
  `HANDOFF_POLL_MS` (125 ms) while `inHandoffWindow` — bounded by the 5 s window, so it costs five
  seconds per handoff and nothing for the rest of the session. Which clock decided a recovery is
  reported as `phase=noFirstFrame` / `phase=afterFirstFrame` alongside `sinceArmMs=`, because a
  single rendered frame is invisible in a preview's running counter total and the two shapes want
  to be told apart in a report.

  **Both clocks were originally too tight, and the watchdog became the bug.** They were 1.5 s and
  500 ms, sized from one healthy claim that reached its first frame in 251 ms. An exported log from
  an Amlogic set-top box (`c2.amlogic.avc.decoder`, 1080p H.264 SDR) then showed the *same channel*
  on two consecutive opens firing a rebuild on **both**, and both spuriously:

  - `phase=noFirstFrame` at 1576 ms after the claim — and the first frame landed at
    `sinceClaimMs=1830`, i.e. 148 ms later, far too soon to have come from the codec the rebuild
    had just released. The picture was already on its way; first-frame latency after an
    output-surface switch is a wait for the next IDR, and on broadcast MPEG-TS that is a whole GOP.
  - `phase=afterFirstFrame` at 502 ms after a first frame that arrived in 346 ms — against
    `dropped=0 toKeyframe=0 skipped=0 inits=1`, a decoder reporting no distress of any kind.

  Each spurious rebuild costs a second codec release, a second IDR wait (~1.3 s of black, visible
  in the following window's `fps=36.0` against a 50 fps stream) and then a dropped-frame catch-up
  against an audio clock that never stopped (`dropped=+58`). That is precisely the user report —
  *"black screen from preview to fullscreen, and after the transition the picture stays behind the
  sound"* — produced by the watchdog meant to prevent it. Both steady states recovered to ~50 fps
  with zero drops, so neither the stream nor the device was ever at fault.

  The fix is three-part, and the reasoning behind the new numbers is the **asymmetry**, not a
  retune. A false positive is guaranteed, visible damage on *every* handoff; a false negative costs
  only latency, because `armHandoff` leaves `sawProgress` set and the ordinary 6 s
  `NO_FRAME_STALL_MS` clock still catches the freeze once the window closes. Nothing goes
  undetected — it is only decided later. So:

  1. **The counter is now read with a memory barrier.** `ExoPlayerEngine.videoCounters()` calls
     `DecoderCounters.ensureUpdated()`, the volatile read media3 documents for exactly this
     ("any other thread should call this method before reading the counters"). The fields are plain
     `int`s written on the playback thread, and the whole stall decision is "this number did not
     change between polls" — so without the barrier a *stale read* is indistinguishable from a
     wedged decoder. It is the likeliest explanation for the `afterFirstFrame` misfire above.
  2. **`HANDOFF_NO_FRAME_STALL_MS` 1.5 s → 3 s**, which clears the measured 1830 ms healthy
     first frame with margin while still deciding the 11.2 s black-screen case at 3 s.
  3. **`HANDOFF_POST_FRAME_STALL_MS` 500 ms → 1 s**, belt to (1)'s braces.

  `HANDOFF_WINDOW_MS` must stay clear of both clocks summed, or the window would close before its
  own recovery could run and every handoff failure would fall through to the reload watchdog;
  `ReconnectPolicyTest` asserts it, along with the measured-1830 ms case and the post-frame clock
  starting *at the frame* rather than at the last counter movement.

  **That "has drawn" signal must come from the renderer, never from the frame counter.**
  `renderedFrameCount` is `renderedOutputBufferCount`, which is surface-agnostic, and `armHandoff`
  fires at adoption while `claimViewSurface` is still *deferred* waiting on `surfaceCreated`
  (117 ms in the export above). Every frame drawn in that gap goes to the preview texture, so
  inferring the first frame from counter movement drops a **healthy** handoff onto the 500 ms clock
  before the new surface has drawn anything — and a codec release/re-init plus the wait for the
  next IDR on a live MPEG-TS stream routinely outlasts 500 ms while `isPlaying && !isBuffering &&
  !ended` all stay true. That would rebuild a working decoder and, because a frame stall skips the
  reload threshold entirely (`threshold = 0L`), reload the stream right behind it. So
  `ExoPlayerEngine.onClaimedSurfaceFirstFrame` — fired from `onRenderedFirstFrame` only when
  `claimedAtMs > 0`, which media3 re-notifies only when the output surface actually changed — is
  bound by `adoptForFullscreen` *before* the claim and calls `markHandoffFirstFrame(now)`.

  `markHandoffFirstFrame` also **restarts the progress clock at that frame**, because the clock it
  switches onto means "drew, then stopped" and so has to be measured from the frame. It used to
  keep measuring from whenever the counter last happened to move — which during a deferred claim is
  preview frames on the old texture — so a handoff could inherit a clock already part-spent and be
  judged frozen having barely drawn.

  One asymmetry falls out of the arm: a not-healthy tick (buffering) normally revokes the proof and
  restarts the window, but **inside the handoff window it doesn't**, because the proof is the
  preview's frames rather than an observation of this watch's own — and the claim is precisely when
  a buffering tick is most likely, so revoking there would put the freeze back out of reach. A
  buffering tick likewise doesn't un-draw a frame the new surface already got, so the short
  post-frame clock survives it; only a `reset()` forgets both. A
  `renderedFrameCount` of -1 (the mpv fallback arriving) still disarms completely: there is nothing
  left to be armed against.

  **Inside that window the first recovery is not a reload — it rebuilds the decoder in place**
  (`HdrPlayerActivity.tryHandoffDecoderRebuild` → `PlaybackEngine.rebuildVideoDecoder`, one attempt
  per handoff). A reload spends a provider round trip, the whole buffer, and a *new connection* on a
  single-connection account, to replace the one thing that was actually broken; the rebuild sends a
  custom `PlayerMessage` (`HdrMediaCodecVideoRenderer.MSG_REBUILD_CODEC`, numbered from media3's
  reserved `Renderer.MSG_CUSTOM_BASE`) to this player's own video renderer, which does
  `releaseCodec()` + `maybeInitCodecOrBypass()` — **verbatim what `MediaCodecVideoRenderer.setOutput`
  does for itself on a device it knows mishandles `setOutputSurface`**, just decided by evidence
  rather than by a device list this chipset isn't on. Demuxer, buffer, audio pipeline and HTTP
  connection all keep running; the cost is one wait for the next IDR. If the fresh decoder still
  draws nothing, the re-arm starts it on the first-frame clock again (a rebuilt decoder has drawn
  nothing yet), so the next stall lands ~3 s later and escalates to the ordinary
  reload. The rebuild is only ever reachable through an armed handoff: `reset()` (a
  reload, an engine swap) drops the window, so a decoder built against the surface it will keep is
  never rebuilt on this path.

  **The return leg is instrumented but deliberately has no recovery.** Going back from fullscreen
  runs the same output-surface transition in reverse — `SharedEngine.fullscreenDetached()` →
  `ExoPlayerEngine.attachPreviewTexture` → `setVideoTextureView` — on hardware that re-instantiates
  the codec for one, after which the next frame waits for an IDR. Until a report of *"going back
  from a live stream can leave the preview flickering on one frame"*, that leg reported nothing at
  all: `reportedFirstFrame` was reset only by `load` and `claimViewSurface`, so no first-frame
  latency was measured, and the preview has no `FrameLivenessWatch` of its own (the watchdog lives
  in `HdrPlayerActivity`, which by then has finished). A preview that came back frozen and one that
  came back perfectly were identical in an exported log. Now `attachPreviewTexture` stamps
  `reattachedAtMs`, clears `claimedAtMs` and re-arms the first-frame report — so the next frame
  lands as `preview first frame sinceReattachMs=…` — and `fullscreenDetached` logs
  `preview fullscreen detached texture=…` plus one delayed
  `preview reattach sample renderedDelta=… over 3000ms` (`REATTACH_SAMPLE_MS`), abandoned if a new
  adoption, channel change or engine release has moved the output on since. ~150 frames means the
  decoder came back; a handful or zero means it re-initialised under the swap and is emitting a
  frame at a time — the two candidates the report can't distinguish by eye.

  It stops at measuring **on purpose**. The forward leg's history is that a recovery added on a
  plausible-sounding theory *was* the bug: it fired against healthy decoders and spent a codec
  re-init, an IDR wait and a dropped-frame catch-up every single handoff. `load` also now clears
  both stamps, fixing an older reporting bug in passing — a reload after an adopted handoff was
  reporting `sinceClaimMs` measured from a claim several surfaces earlier.
- **iOS**, Swift-side and Kotlin-shaped: `IptvsPlayerViewController` runs its own progress
  watchdog (`LiveReconnectWatchdog`,
  `packages/iptvs_ios_player/ios/Core/Sources/IptvsPlayerCore/LiveReconnectWatchdog.swift`) —
  same constants, same `minGapMs` shape as Android's Kotlin `ReconnectPolicy` and Dart's
  `reconnectMinGapMs`, so backoff timing is identical regardless of engine. Its reload
  **re-resolves first**, through the same `resolveAgain` round trip live opens use (a
  `FreshLocator` parsed from Dart's reply, falling back to the held locator on timeout/failure —
  see docs/ios.md). Two iOS-specific traits: the watchdog is **inert before the stream's first
  frame** (`hasEverStarted`) — that pre-start window belongs entirely to
  `PlaybackStartBackstop` — and a live stream that never starts within 10s hands off to the mpv
  fallback (`engineFailed`, `reason: "no-first-start"`) rather than reconnecting on the usual
  8s/16s/24s/30s backoff cadence, because a stream that has never once played is indistinguishable
  from an unplayable container. Once a stream *has* played, a later drop reconnects exactly like
  every other platform's watchdog — switching engines at that point would permanently downgrade a
  working HDR channel to tone-mapped SDR over what is really just a network blip.
**A clean server-side EOF is absorbed inside ffmpeg on every mpv surface when the stream is not
HLS.** A raw TS provider that closes the response at a chunk boundary otherwise surfaces as
`eof-reached` and costs a full reopen (demuxer, buffer and decoder). `kLiveMpvOptions` itself must
still omit `reconnect_at_eof` — on an HLS manifest it makes ffmpeg reconnect at the finite
manifest's EOF forever and the probe never completes — so the flag is resolved per URL:
`liveMpvOptionsForUrl`/`liveStreamLavfOForUrl` in Dart and `MpvLiveOptions.streamLavfO` on Android.
Every reopen path re-applies that value (`_configureNativePlayer`, `_reopenOnCurrentSurface`, the
embedded reconnect and "Go to live", the iOS fallback, the preview's `_start`, the Linux native
`loadfile`, and Android `MpvController.load`, where the URL only arrives after `create`), because a
zap can move between the two shapes on one player. The split is pinned by
`test/live_mpv_options_test.dart` and `MpvLiveOptionsTest.kt`. **Android's default ExoPlayer path
gets no equivalent:** `ProgressiveMediaSource` has no EOF-reconnect option, so a clean EOF there
still goes through `reconnectLive` and a full engine reload; the Android DV/mpv fallback does get
the flag (gated on `uiState.isLive`, so a VOD EOF is still a legitimate end).

- **Windows/embedded** in `player_screen.dart` (a 1s `Timer` watching media_kit's buffering/error
  streams — the Dart `_player` only plays on these paths). A **clean server-side EOF that ffmpeg
  did not absorb** — an HLS playlist, or any engine where the flag was absent — still needs its own
  trigger here: mpv maps it to `eof-reached`, which media_kit surfaces as `completed=true`
  *and* `buffering=false` — invisible to the buffering-gated stall poll. So a
  `stream.completed` listener treats a *live* `completed` as a drop (pure decision:
  `shouldReconnectOnCompleted`, pinned in `test/reconnect_policy_test.dart`) — VOD completing is
  a legitimate end of playback and is left alone, and app-initiated `stop()` resets
  `completed` to false so teardown/handoffs never trip it. The listener's `nativeSessionActive`
  suppression is deliberately derived as `_linuxNativeSession != null || ((Platform.isAndroid ||
  Platform.isIOS) && _nativePlaybackLaunched)` — i.e. it fires **only** when a *separate* engine
  owns playback and this `_player` sits idle (Linux native mpv, Android native Activity, and now
  iOS's presented `IptvsPlayerViewController` for the same reason: AVPlayer owns playback out of
  process, so this `_player`'s own `completed` describes a stopped/idle engine, not the stream).
  The **Windows native HDR path is not a native session for this purpose**: it renders through
  this *same* `_player` (a `vo` swap onto the HWND, no separate engine), so its `completed` is a
  genuine live EOF and must reconnect — `_reconnectLive` reopens `_player` on the HWND surface,
  the same reopen `_goToLive` already does. (Earlier this counted plain `_nativePlaybackLaunched`, which is true on Windows
  native and wrongly froze HDR-live on the last frame.)
- **Linux native** in `player_screen.dart` too, but the mpv process is a *separate OS process*
  whose media_kit `_player` is idle, so the watchdog is driven off mpv's JSON-IPC signals
  (`LinuxNativeSession.playbackEvents`, a `LinuxNativePlaybackSignal` stream). `end-file` with
  reason `error`/`eof` is a **drop** (a user quit / Dart dispose reports reason `quit`/`stop` and
  is deliberately *not* surfaced, so exiting never triggers a reconnect); an observed
  `paused-for-cache=yes` is a **stall** (mpv reports the cache-induced pause here, never a user
  pause — unlike `core-idle` — so it's a clean stall signal); `file-loaded`/`playback-restart`
  is a **resume** (deliberately *not* `paused-for-cache=no`, which mpv briefly reports at
  `end-file` and would race a drop). A drop/stall sets the same `_buffering` flag the embedded
  watchdog uses (so `_pollLiveReconnect`'s 8s threshold, attempt-scaled backoff, counter reset
  and chip-clearing all apply unchanged) and a drop additionally forces an immediate first retry.
  This matters because with `--keep-open=yes --idle=yes` a dropped stream would otherwise freeze
  on the last frame indefinitely, and mpv's own network-timeout before an `end-file error` can be
  ~60s — the `paused-for-cache` stall path lets the watchdog reconnect at the 8s threshold
  instead of waiting for that. The reload is a `loadfile <url> replace` on the native session
  (same URL the embedded watchdog reopens, same call "Go to live" uses), and every such reopen
  re-applies the URL-derived `stream-lavf-o` first — the initial session sets it with
  `liveMpvOptionsForUrl`, and a zap/reconnect/go-live sets it again because the next URL can be the
  other shape.

The **live preview** gets the same clean-EOF resilience in miniature: `LivePreviewController`
listens to its player's `completed` stream and auto-restarts the *same* channel (a fresh
`start()`, i.e. a fresh resolve — tokens are single-use), rate-limited by the shared
`reconnectMinGapMs` policy and capped at 3 consecutive immediate EOFs before surfacing "Stream
ended". It only ever restarts the channel the user already chose (the "preview is deliberate and
locked" rule), and an app-initiated stop/pause (`_activeChannel` cleared / `_pausedByApp`) never
triggers it. For a non-HLS stream `reconnect_at_eof` usually means no restart happens at all: the
flag is re-applied from the resolved URL before every `open`, so a provider-closed TS chunk never
surfaces as `completed`.

**It also stands down while fullscreen has adopted its player.** On the embedded seamless handoff
(`decision.adoptsEmbeddedPreview` — Windows SDR, Linux SDR/X11, iOS mpv) the route is built with
`existingPlayer: _preview.player`, so one engine carries *two* live-EOF watchdogs. A single clean
server-side EOF ran both: `PlayerScreen._reconnectLive` re-resolved and reopened the player, and
the preview's `_handleCompleted` re-resolved and reopened it again — finishing, as every
`start()` does, with `setVolume(muted ? 0 : 100)` against the *preview's* remembered mute. Any
hover-started (muted) preview therefore came back from a reconnect **silent, with the mute button
lit**, and a single-connection provider saw two overlapping `create_link` calls where one
reconnect was intended. `LivePreviewController.adoptedByFullscreen` is set by
`_openLivePlayer` around the push (and cleared on the pop, including the failure path); the
ownership decision itself is the pure `previewOwnsEofRecovery`, pinned in
`test/fullscreen_handoff_test.dart` — the guard has to be testable without a libmpv engine,
which a Windows dev box doesn't have. Fullscreen owns recovery for exactly as long as it owns the
player; the preview takes it back the moment the route pops.

The reconnect **timing policy** — stall threshold, attempt-scaled capped backoff — is shared
Dart (`reconnectMinGapMs` in `player_screen.dart`, used by the embedded and Linux paths and the
preview's EOF restart), mirroring the Android pure `ReconnectPolicy` object
(`android/.../player/ReconnectPolicy.kt`);
pinned by `test/reconnect_policy_test.dart` (Dart) and the plain-JUnit `ReconnectPolicyTest`
(Kotlin). The same **reload** is how "Go to live" works, since live IPTV is typically
non-seekable. The Linux reconnect reuses the already-counted `_reconnectTimer`
(`ResourceCounters.reconnectTimers`, created for any live playback) — no extra timer — so
open/close cycles stay balanced.

**Native VOD terminal behavior**: the Linux native path has no error/Retry overlay (mpv owns the
surface). A VOD stream that errors/ends does *not* auto-reconnect (contract); mpv's
`--keep-open=yes` holds the last frame and Back (ESC / overlay back → `quit`) exits cleanly. A
terminal VOD error therefore looks like a frozen last frame from which Back returns to the list.

**iOS is the opposite of Linux native here: it does have a native terminal error/Retry overlay.**
`IptvsPlayerViewController.surfaceTerminalError` puts up the same three things
`PlayerErrorOverlay` (`player_overlay.dart`) does — scrim, message, Back + Retry — deliberately a
mirror rather than a new design, reached only where nothing else can act: a VOD hard failure (live
reconnects instead), a VOD reload that never comes back, and an `engineFailed` that has no plugin
channel left to hand off through (see docs/ios.md "New contracts"). Retry goes through the same
`resolveAgain` round trip a live reload uses rather than replaying the original request URL —
Dart leaves `resolveAgain` unwired for VOD (only live channels pass it,
`channel_list_screen.dart`), so `_freshLiveStream` answers with the original stream, which is
exactly what a VOD retry wants, at the cost of one extra method call and no VOD-specific branch on
the Swift side.

**A channel the panel refuses is skipped in a zapping mode.** Some panels answer an unavailable
channel with HTTP 200 and an HLS manifest whose URI is `…?serve_not_available&id=<id>`. mpv accepts
that as a live stream, so no error/EOF event fires and the watchdog would retry the dead URL forever
(observed as a `serve_not_available` fetch every ~15 s). Before reopening, `_reconnectLive` probes
the manifest (`_liveManifestUnavailable`: HLS only, bounded read, the stream's headers) and, when it
carries `kUnavailableManifestMarker` **and** a zapping mode is on (`autoSwitch.enabled ||
random`) and a zap session exists, it calls `channelUp()` — stopping the dead channel early and
moving on — instead of reconnecting. The skip is rate-limited like a reconnect (`_lastReconnectMs`),
and the probe **fails soft**: a transport/parse failure reads as "available", so a probe can never
on its own skip a channel. Outside a zapping mode the ordinary reconnect behaviour is unchanged.

## Headers and logging

Playback headers (e.g. a MAG `User-Agent` / `Referer` for Stalker) are passed both to
`Media(httpHeaders:)` and set as mpv `user-agent`/`referrer` properties. mpv's
`http-header-fields` is a comma-separated *string* list, so a header value containing a literal
comma (the default MAG user-agent's `(KHTML, like Gecko)`) must never be naively joined: the
Linux native session sends the headers as a **native JSON array** over IPC
(`buildHeaderFieldsCommand`), and Android's `MpvController.applyHeaders` encodes each item with
mpv's `%n%` **raw-length quoting** (UTF-8 byte counts; `MpvOptionEncoding`, pinned by
`MpvOptionEncodingTest`) since the libmpv AAR only exposes string setters. All playback logs go
through `_logPlayback`, which redacts URLs via `_redactPlayback`.

### mpv's own log, and why FFmpeg's is filtered out of it

`_logPlayback` is the app's record. mpv's terminal output is a **separate** stream that reaches
the console of whatever terminal launched the app (a release build has no console of its own, so
this is a developer-window concern, never an end-user one), and it is *not* part of the exportable
diagnostics.

At init media_kit calls `mpv_request_log_messages(ctx, 'warn')` (`media_kit/lib/src/player/
native/player/real.dart`) — a **bare** level, which mpv reads as "warn and above for every
module". That includes FFmpeg's own diagnostics, routed under the `ffmpeg` module, so an IPTV
stream's provider-side problems print in bulk: `mime type is not rfc8216 compliant` (a panel
serving `.m3u8` under a non-HLS `Content-Type`), `non-existing SPS 0 referenced in buffering
period` (MPEG-TS carrying parameter sets out of band), `PES packet size mismatch` /
`Packet corrupt` (a damaged transport stream), `Missing reference picture`, `Increasing reorder
buffer to 2`. None of it is actionable from the client and none of it stops playback.

`kMpvLogFilter` (`lib/player/mpv_options.dart`) pins `msg-level=all=warn,ffmpeg=error`, applied
where the other mpv options are — `_configureNativePlayer` (`player_screen.dart`) and
`LivePreviewController._createPlayer`. Two things about it are deliberate:

- **`all=warn` is restated**, because setting `msg-level` after init *replaces* media_kit's
  request rather than adding to it. Without it the filter would raise mpv's own verbosity while
  lowering FFmpeg's.
- **`ffmpeg=error` and not lower** is load-bearing: media_kit consumes error-level messages
  internally to populate its `errorController`, which is what surfaces a playback failure to the
  error/reconnect path. `fatal`/`no` would silence the messages recovery depends on. It is one
  notch deliberately *higher* than the Android native fallback's `ffmpeg=fatal`
  (`player/MpvController.kt`), because a genuine decode failure prints at error —
  `Failed setup for format d3d11: hwaccel initialisation returned error` / `no frame!` — and is the
  one FFmpeg line worth seeing. Pinned by `test/mpv_log_filter_test.dart`, which also asserts the
  filter collides with no other map merged into the same `applyMpvOptions` call.

Note this is *logging* only: it changes what reaches the console, never what mpv decodes. The
`hwdec` decision (`auto-safe` on the native surface, see Windows above) is separate, and a
`hwdec_override.txt` beside the executable still overrides it — so a stale override left over from
a decode experiment is the first thing to check when the d3d11 error appears and `auto-safe`
seems not to be in effect.

## MethodChannel handler ownership

The two inbound native→Dart channels — `iptvs/native_hdr_player` (Android `nativeClosed` with
position/duration/favorite; Windows `nativeControl`/`nativeInput` from the GDI overlay; iOS
reuses the same channel name and adds `nativeClosed` (position/duration, same as Android),
`nativePlayback` — carrying **two** distinct events (`PlaybackEventPayload`,
`packages/iptvs_ios_player`) — `engineFailed` when AVPlayer can't play the container, and
`hostVisibility`, a **fire-and-forget** report of `appActive`/`pipActive` sent on every real UIKit
foreground/background/PiP transition (unconditionally, not gated on whether a fallback happens to
be pending — the plugin has no way to know that), which is the wake signal for a deferred
`engineFailed` fallback that bypasses Flutter's lifecycle plumbing entirely, and
`resolveAgain` — unlike either of those, a call-and-response: the presented controller's own watchdog
calls *into* Dart to request a fresh locator (single-use Stalker `play_token`s die with the
failed/stale URL the native side is holding), and `_freshLiveStream`'s return value flows back to
Swift as the method call's result) and
`iptvs/native_preview` (`previewEvent`: unsupported/lost/error) — also carry live zapping's wire
contract on the same two rails: inbound `nativeZap` (`{command: '<string>'}`, Android/Windows —
"Live zapping" above) reuses `iptvs/native_hdr_player`, and outbound `zapTo`/`setZapBanner` are
ordinary calls on it, not new channels — are **process-static**, so two
widget/controller instances can race over the single handler slot during route transitions
(Flutter runs a replacement route's `initState` *before* the old route's `dispose`). Ownership is
guarded by `ChannelHandlerOwner` (`lib/player/channel_owner.dart`), a monotonic owner-token
registry (the repo's generation-guard idiom):

- `claim(handler)` bumps the token and installs a wrapper that **ignores calls to superseded
  tokens**; `release(token)` clears the platform handler **only if that token is still current**
  — so an old route's dispose can never null a newer route's handler, and repeated route cycles
  leave exactly one active owner (or zero after the sole owner releases).
- The real handlers keep a second gate for calls already dispatched into the wrapper before a
  clear: `_handleNativeHdrMethodCall` bails on `!mounted`, `LivePreviewController._handleNativeCall`
  on `_disposed` — a popped player ignores late position/favorite/error callbacks.
- Cleanup is **identical on Android, Windows, and iOS** by construction: all three platforms run
  the same ungated `release(token)` in `dispose` (previously Windows-only cleared, Android never
  did).
- The native sides register their channel handlers once per process and are **owner-agnostic**
  (no per-Dart-owner state in Kotlin or C++) — handler ownership is purely Dart-side.

Pinned by `test/channel_owner_test.dart` (claim/release/supersede semantics via
`TestDefaultBinaryMessengerBinding`); the `mounted`/`_disposed` gates inside the real handlers are
verified by inspection (instantiating `PlayerScreen` needs a live media_kit engine).

## Debug resource counters + lifecycle soak

Debug-only counters track every player-lifecycle resource, in the layer that owns it, and must
**return to zero after a full open/close cycle** — a nonzero settled count means a leak:

- **Dart** (`lib/player/resource_counters.dart`, `kDebugMode`-gated): `mediaKitPlayers`
  (constructed at `LivePreviewController._createPlayer` and PlayerScreen's fresh-`Player` branch —
  an *adopted* player is counted once by its creator and decremented by whoever actually calls
  `dispose()`: `discardPlayer` after a Windows hot-swap, or the controller's own `dispose`),
  `reconnectTimers` (the 1s live watchdog), `channelOwners` (`ChannelHandlerOwner.claim`/`release`
  — release decrements unconditionally since every claimant releases exactly once, even
  superseded), `linuxNativeSessions` (`LinuxNativeSession` — incremented when `_open` assigns a
  successfully started session; each of the three teardown routes — `_finishLinuxNativePlayback`
  (process exited on its own), `_exitAndPop` (user-initiated Back), and `dispose()` (last-resort)
  — decrements only if it's the one that actually finds the session non-null and nulls it, so
  whichever teardown path runs first is the sole decrementer. The latter two share one
  implementation, `_teardownLinuxNative`, which claims the session synchronously before its first
  `await` so overlapping teardowns can't double-decrement; a fourth, pre-adoption abort — the
  route popped while `LinuxNativeSession.start` was still connecting — disposes the session
  without ever incrementing). Two player-owned `Timer`s are deliberately *outside* this set
  because a counted owner already bounds them: `PlayerScreen`'s 30s VOD position-persist timer
  (bounded by the route) and `LinuxNativeSession`'s 1 Hz VOD position poll (bounded by the
  session, itself counted as `linuxNativeSessions`). The `Player`'s `VideoController` is likewise
  uncounted — it has no independent teardown (disposing the `Player` releases it) — and on Android
  is now built lazily, only if the embedded fallback actually renders.
- **Kotlin** (`android/.../player/DebugCounters.kt`, `BuildConfig.DEBUG`-gated `AtomicInteger`s):
  `exoEngines`/`mpvEngines` (constructor ↔ now-idempotent `release()`), `previewViews`
  (`PreviewPlatformView` init/dispose), `progressTickers` (launch ↔ `invokeOnCompletion`),
  `sharedEngineLive` (the `SharedEngine.engine` setter — a single choke point, so the adoption
  handoff stays balanced).
- **C++** (`windows/runner/flutter_window.cpp`, `#ifndef NDEBUG`): `windowsSurfaces` /
  `windowsOverlays` — incremented only when `CreateWindowEx` actually creates (the reuse path
  doesn't count), decremented on real destroys; `windowsOverlayDibs` — the cached overlay
  back-buffer DIB (0/1), created lazily on first paint and freed in `DestroyNativeControls`.
  Platform-thread-confined plain ints.
- **Swift** (`IosDebugCounters.swift`, `packages/iptvs_ios_player/`, landed, `#if DEBUG` only):
  `iosAvPlayers` (`AvPlayerEngine` init ↔ idempotent `release()`), `iosPlayerControllers`
  (`IptvsPlayerViewController` init ↔ deinit — stays at 1 for the whole of a PiP session, since
  the plugin holds a deliberate strong reference so the layer keeps feeding the PiP window),
  `iosPipControllers` (`IosPipController` init ↔ deinit), `iosTimeObservers`, `iosAudioClients`
  (a *set size* — `IosDebugCounters.set`, mirroring `AudioSessionClients.count` directly rather
  than an increment/decrement pair, so a claim that's never released is visible as a nonzero
  settled count instead of silently drifting). `iosTimeObservers` earns its own counter rather
  than folding into `iosAvPlayers` because an un-removed periodic time observer
  (`AVPlayer.addPeriodicTimeObserver`) **retains the `AVPlayer` itself for the lifetime of the
  observer** — the classic AVFoundation leak, and one that would otherwise show up only as "the
  player never deallocates," not as an obviously-linked counter mismatch. A plain `NSLock`
  guards the map rather than main-thread confinement, because `AvPlayerEngine.deinit`/
  `IosPipController.deinit` are not guaranteed to run on the main queue.

`ResourceCounters.snapshot()` merges the Dart counts with the natives' reply to a `debugCounters`
method on `iptvs/native_hdr_player`, called on **Android, Windows, and iOS**
(`Platform.isAndroid || Platform.isWindows || Platform.isIOS`, `resource_counters.dart`) —
deliberately *not* a new inbound channel — no new handler ownership surface; a missing method,
platform exception, or wrong reply shape just omits the native keys rather than throwing, and
release builds reply with an empty map. The snapshot renders in a `kDebugMode`-only section of
the diagnostics screen.

**A zap that rebuilds the engine is a new create/dispose path the same counters must balance.**
`HdrPlayerActivity.rebuildEngineForZap` releases (or un-adopts) the old engine and constructs a
fresh one within one call, so `exoEngines`/`mpvEngines` and `sharedEngineLive` must return to their
pre-zap values immediately, not just at session end — a leak here would otherwise hide behind the
ordinary open/close balance the soak already checks. **Not yet done:** the 100-cycle soak below
does not yet include a zap (rebuild-triggering and load-only) in its cycle; it currently only
verifies the plain open/close and preview start/stop paths.

The **100-cycle soak** (`integration_test/player_soak_test.dart`, never run by CI or plain
`flutter test`) cycles `PlayerScreen` push/pop and preview start/stop on real hardware —
`flutter test integration_test/player_soak_test.dart -d windows|<android>` — then asserts every
counter is zero. It never asserts playback state (the soak device's network may not reach the
demo streams). On Android, `PlayerScreen.debugSoakAutoCloseMs` (debug-only, passed as
`soakAutoCloseMs` on the native `open` call → `EXTRA_SOAK_AUTOCLOSE_MS`) makes
`HdrPlayerActivity` finish itself each cycle so the soak runs unattended; the extra is inert in
release builds.
